# Shell 文件系统后端（dropbear 无 SFTP 时的传文件方案）

## 目标与结论
dropbear 不带 sftp-server，`view_files` 现有的 SFTP 浏览/传输全部失效。方案：新增 `shfs.tb`，经 **exec 通道**用 `ls -l -a` 做目录浏览、`cat` 做二进制传输（无 pty、字节透传，二进制安全），Files 页在 SFTP 连接失败时**自动回退**到该后端。不依赖远端 `scp` 二进制（安卓 toybox/busybox 通常无）。

架构已核实可无缝套用现有模型：
- 主循环单读者 `conn_drain_events()` 每帧把 CHANNEL_DATA 经 `chan_dispatch` 填进各 channel 的 `rxq`；异步传输只需在 `tick_timers` 里加一个 `shfs_poll()` 排空自己 channel 的 rxq（与 `sftp_poll()` 同构，不自己读 socket、不冻结 TUI）。
- 同步 op（ls/mkdir/rm/mv/realpath）用 `chan_open_session + chan_request_exec + chan_send_eof + chan_collect` 短暂阻塞收集，与 sftp 同步 op 时序一致（协作式单线程，互斥读取）。
- `chan_build_eof` 已存在，仅缺公开 `chan_send_eof`。

## ssh_channel.tb — 补 EOF 发送
新增 `chan_send_eof(id)`：取 `remote`，已发过（`eof_sent==1`）则直接返回 0；否则 `transport_send_packet(chan_build_eof(remote))`，成功置 `eof_sent=1`。在 `chan_alloc` 初始化 `eof_sent=0`（与其它字段同处）。上传收尾与同步 op 都需要它。

## 新模块 shfs.tb（别名沿用 scp.tb：`use ssh_channel as ch` / `use ssh_transport as t` / `use tasks`）
纯函数（离线可测）：
- `shfs_quote(p)`：POSIX 单引号转义（`'` → `'\''`），用于所有远端路径。
- `shfs_parse_ls_line(line)`：**容错解析 `ls -l` 长格式**，返回 `dict{ok,is_dir,is_link,size,perms,date,name}`。锚点：`field[0]` 为权限串（首字符判类型 d/l/-）、`field[4]` 为 size；日期兼容两种：GNU/OpenSSH 三 token（`Mon DD HH:MM`，name 从 field[8]）与 toybox 两 token（`YYYY-MM-DD HH:MM`，name 从 field[7]，判据 field[5] 含 `-`）；name 取剩余 token 拼接（保留空格），并剥去符号链接尾部 ` -> target`；字段不足或首 token 非权限样式 → `ok=0`。
  - 说明：不复用 `sftp_parse_longname`，因其硬编码 3-token 日期、遇 toybox 2-token 会 `ok=0` 丢 size。
- `shfs_parse_ls(output)`：按行切分，跳过 `total ...` 首行、空行、`ok=0` 行回退为「仅名字」项，产出 `list[dict{name,size,is_dir,perms,date}]`（视图直接消费的形状）。
- 命令构造：`ls -l -a '<q>'`、`cat '<q>'`（下载）、`cat > '<q>'`（上传，经远端 shell 重定向）、`mkdir '<q>'`、`rm '<q>'`、`rmdir '<q>'`、`mv '<a>' '<b>'`、`cd '<q>' 2>/dev/null && pwd`（realpath）。

状态与 op：
- `shfs_reset()` / `shfs_last_error()`（`LAST_ERROR`）。
- `shfs_run(cmd, timeout)`：open session → exec → `chan_send_eof` → `chan_collect` → 返回 `dict{stdout,stderr,exit}`；open/exec 失败或超时记 `LAST_ERROR`。
- `shfs_ls(dir, timeout)`：`shfs_run('ls -l -a ...')`；`exit!=0` → nf（错误取 stderr）；否则 `shfs_parse_ls(stdout)`。
- `shfs_realpath(dir, timeout)`：`shfs_run('cd ... && pwd')`，取 stdout 首行去尾换行；失败回退原 dir。
- `shfs_mkdir/shfs_rm/shfs_rmdir/shfs_mv`：`shfs_run` + 判 `exit==0`，否则 nf。
- 异步传输（登记进 `SHFS_XFER[task_id]`，`{dir,chan,local,remote,off,total,eof_sent,exit,first}`）：
  - `shfs_start_download(remote, local, size, timeout)`：`tasks_register('download', local)`+set_state active+set_total(size)；open session、exec `cat '<remote>'`；置 xfer 状态。返回 task id。
  - `shfs_start_upload(local, remote, timeout)`：`file_size` 定 total；exec `cat > '<remote>'`；`fh=file_open(local,'rb')`，off=0。返回 task id。
  - `shfs_poll()`：遍历活动 xfer。
    - down：排空该 chan `rxq`（`data` → 首块 `file_write_stream(local,..)` 截断、后续 `file_append_stream`，并 `chan_consumed` + `tasks_add_bytes`；`exit_status` 记 exit；`close`/EOF 收尾）；结束按 exit==0 置 done，否则 error + `file_delete` 半成品。
    - up：预检 `win_out` 后按 `SCP_CHUNK` 分块 `chan_send_data`（镜像 `scp_send_data` 防半包）+ `tasks_add_bytes`；文件发完 → `chan_send_eof`；收到 `exit_status`/`close` 收尾（done/error，error 删远端半成品 `rm`）。
  - `shfs_cancel(task_id)`：`chan_close` + 下载删本地半成品 + task 置 cancelled。
  - `shfs_get_transfer(task_id)`：返回 `{paused:0,dir,local,remote}`（视图取用）。
  - `shfs_set_paused`：返回 -1（cat 单流不可暂停，视图给提示）。
- `SHFS_MOCK` 模式（仿 scp.tb）：`shfs_mock_enable/feed/take`，令 `shfs_poll` 从注入的 rxq 事件推进、上传字节进 mock out，用于离线测试传输状态机。

## view_files.tb — 后端抽象与回退
- 顶部加 `use shfs as hf`；`vf_ensure` 增 `backend`（`''`/`sftp`/`shell`）。
- `vf_ensure_backend()`：`backend==''` 时试 `s.sftp_connect(VF_TIMEOUT)`；成功→`sftp`；失败→`shell` 并置 msg「SFTP 不可用，已回退 shell(ls/cat) 传输」。所有 op 前先调用它。
- `vf_load_dir`：shell 分支用 `hf.shfs_realpath` + `hf.shfs_ls`，直接得到已构建的 entries（跳过 `vf_build_entry`）。
- `vf_do_download`：shell → 逐目标 `hf.shfs_start_download(remote, local, size, VF_TIMEOUT)`（size 取 entry，未知传 -1；目录仍跳过）。
- `vf_do_upload`：shell → `hf.shfs_start_upload(local, remote, VF_TIMEOUT)`。
- `vf_do_rename/mkdir/delete`：shell → `hf.shfs_mv/mkdir/rm/rmdir`。
- `vf_do_pause`：shell → msg「shell 传输不支持暂停」。`vf_do_cancel`：shell → `hf.shfs_cancel`。`vf_do_rehash`：shell → msg「shell 后端不支持校验」。
- `vf_xfer_line`：`s.sftp_get_transfer` 仅在 `backend=='sftp'` 时调用（shell 任务不显示暂停标记）。
- 更新文件头「偏离记录」注明 shell 回退后端。

## main.tb / main.manifest
- `main.tb`：加 `use shfs`；`tick_timers` 在 `sftp.sftp_poll()` 之后加 `shfs.shfs_poll()`。
- `main.manifest`：`mod=sftp` 后新增 `mod=shfs`。

## 测试
- 新增 `testcase/test_shfs.tb`（离线）：`shfs_parse_ls_line`/`shfs_parse_ls` 覆盖 GNU 三 token 日期、toybox 两 token 日期、符号链接 `-> target`、含空格文件名、`total` 行跳过、点文件与 `..`、非法行回退；`shfs_quote` 转义；命令构造；`SHFS_MOCK` 下下载落盘 / 上传分块+EOF / cancel 删半成品。接入现有离线全量回归循环。

## 文档
- `docs/00`：非目标处（scp 一行旁）与数据流（§ 下载流水线）补 shell 回退路径；模块布局加 `shfs.tb`（模块数 24→25）与 `mod=shfs`；§6.3 兼容性补「无 SFTP 的 dropbear 经 shell 后端可浏览/传输」。
- `docs/01 §13`：在 scp 小节后补 `shfs.tb`（exec `ls`/`cat` 后端）协议时序与「不依赖远端 scp 二进制」的说明。
- `docs/02 §6.2`：Files 页新增「后端选择：SFTP 优先，失败自动回退 shell(ls/cat)」语义与 §11.2 事件表旁注。

## 验证
1. `build.bat` 三段式 cl→mk 打包成功。
2. 离线全量回归：新 `test_shfs` 全绿，且 wire/crypto/transport/keys/config/auth/channel/sftp/tasks/fwd/scp 等既有套件不回归；`main.tb` 无参数全图冒烟编译。
3. 端到端（现场）：经跳板机端口转发连安卓 dropbear，验证 Files 页回退到 shell 后端后可列目录、下载/上传文件字节一致。**注意：当前跳板机到安卓 192.168.17.226:2222 连接超时（设备不可达），此步待设备恢复后补做**；届时临时 askpass/转发脚本用完即删、不落盘密码、不写入记忆。

## 假设
- 远端为 POSIX-ish shell（安卓 `/system/bin/sh`=mksh）支持 `ls -l -a`、`cat`、重定向、`mkdir/rm/rmdir/mv`、`cd&&pwd`——dropbear shell 已验证可用。
- v1 shell 后端不递归目录、不支持暂停/校验、上传 mode 由远端 umask 决定；单文件传输，与 sftp/scp 一致的 tasks 进度呈现。
