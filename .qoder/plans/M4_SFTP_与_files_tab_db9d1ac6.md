# M4 SFTP 与 files tab 实现计划

## 概述
按 docs/00 §7 里程碑 M4 与 docs/01 §12/§13、docs/02 §6.2 的设计，落地 SFTPv3 文件传输与 files tab。范围（已确认）：**全键位 + scp.tb**；验收（已确认）：**测试服务器 119.96.111.210 跑满 100MB**，两端哈希一致、进度速度正确。纯 `.tb`、零 extern、零新插件。

## 现有可复用基础（已探明，不重造）
- `ssh_channel.tb`：`chan_open_session(449)` / `chan_request_subsystem(id,name,timeout)(505)` / `chan_send_data(id,data)(538)` / `chan_consumed(id,nbytes)(564)` 背压 / `chan_dispatch(283)` 按 local id 路由 DATA 到各 channel rxq / `chan_close(623)` / `chan_get(id)`。
- `ssh_wire.tb`：`wire_put_u64(48)` / `wire_take_u64(158)`（SFTP offset/SIZE）、`wire_put_u32/string/bool` 及对应 take。
- `tasks.tb`：`tasks_register(type,title)(37)` / `tasks_add_bytes(id,n)(108)` / `tasks_set_total(85)` / `tasks_set_state(74)` / `tasks_set_error(96)` / `tasks_request_stop(120)` / `tasks_tick(id)(220)` 速度快照 / `tasks_snapshot(132)` / `format_speed(263)` / `format_eta(289)` / `tasks_format_secs(278)`。
- `main.tb`：tab==2 已接线 `view_files.render/on_key/on_focus/on_blur`（line 40/57/74/91）；`tick_timers()(186)` 每帧调用 = `sftp_poll` 接入点；`render_frame(226)` 对 tab!=1 走 `view_render`+`tui_frame`+`tui_commit`。
- `filesystem` 内置：`file_open(path,'rb')`→只读句柄(1起) / `file_read_chunk(h,count)`→stream / `file_write_stream(path,s)` 覆盖写 / `file_append_stream(path,s)` 追加 / `file_size(path)` / `file_exists` / `file_delete` / `dir_list(path)` 逗号分隔名 / `dir_current()`。
- `ssh_conn` **无需改动**：`chan_dispatch` 已把 SFTP channel 的 DATA 派发到其 rxq；sftp 独立持有 channel id 并自消费 rxq，`transport_poll_msg` 仍是唯一 socket 读者（单读者铁律不破）。

## 工具链缺口与现实调整（决策，偏离 docs 处已标注）
1. **无 `file_rename`** → 下载直接写目标文件名：首块 `file_write_stream(target, chunk0)`（覆盖/截断），后续 `file_append_stream(target, chunkN)`。取消/失败时 `file_delete(target)` 删半成品（docs/02 §9 line 560「保留 .part」调整为「v1 直接删」，`config.part_suffix` 保留字段但 M4 不用）。
2. **无本地权限 stat API** → 上传 ATTRS **省略 PERMISSIONS 位**（docs/01 §12.2「PERMISSIONS 从本地 stat 取」调整为「服务器默认 umask」）。
3. **无增量 sha256 句柄** → 传输完成后 `file_read_stream(target)` 整读 + `sha256_bytes` 一次性校验（100MB stream 内存可接受，属验收/收尾非热路径）。

## 架构与数据流
- **SFTP channel 独立**：`sftp.connect()` 懒建立（首次进入 files tab 且 `conn_is_connected()==1` 时）——`chan_open_session` → `chan_request_subsystem(id,'sftp',timeout)` → 发 INIT(type=1,version=3) → 收 VERSION(type=2)。sftp 全局持 `SFTP_CHAN`（-1 哨兵判空，遵循 M3 shell_id==0 教训）。
- **轮询接入**：`main.tick_timers()` 增 `sftp.sftp_poll()`。数据流：`conn_drain_events`→`transport_poll_msg`→`chan_dispatch`（SFTP DATA 入 SFTP_CHAN.rxq）→ `sftp_poll` 取 rxq → SFTP 分帧 → 按 request_id 匹配 PENDING → 处理响应（写盘/推进流水线/补发）。
- **SFTP 分帧器**：`RXBUF`（stream）累加 channel data，按 `u32 length`（type 起到包尾）切出完整包（处理 CHANNEL_DATA 边界：一包跨多 DATA / 一 DATA 含多包）。
- **下载流水线**（READ，64 outstanding × 32KB = 2MB in-flight）：`PENDING[req_id]={kind,offset}`、`RCVPOOL[offset]=data`、`FLUSHED` 指针；DATA 乱序到达入 RCVPOOL → `flush_ordered`（从 FLUSHED 起连续块依次 append）→ `refill_reads`（维持 64）→ `chan_consumed` 背压；STATUS code=1(EOF) → `finish`（尾 flush + CLOSE + sha256）。
- **上传流水线**（WRITE）：`file_open(local,'rb')` + `file_read_chunk(32768)` 顺序读 → WRITE 请求流水线（≤64 在飞）→ STATUS 确认推进确认游标 → 本地 EOF → CLOSE。任一 WRITE 失败 → 任务失败（v1 不单块重传）。
- **句柄预算**：本地句柄池 64 → 同时活跃传输任务 ≤32，超出排队。

## 分模块改动
### sftp.tb（新，L1；依赖 ssh_wire/ssh_channel/ssh_conn）
- 编解码（纯函数，可离线单测）：`sftp_put_packet(buf,type,id,...)`、`sftp_parse_packet(stream)`→dict{type,id,fields}、`sftp_put_attrs/take_attrs`、`sftp_parse_status/handle/data/name`、`sftp_parse_longname(str)`（ATTRS 缺字段回退，文件名含空格按「末 N 列是 size/date」逆取）。
- 连接与分帧：`sftp_connect()`、`sftp_poll()`、`sftp_next_id()`、`sftp_send(type,id,fields)`。
- 同步 op（请求→等响应，用于浏览）：`sftp_realpath/sftp_opendir/sftp_readdir/sftp_stat/sftp_lstat/sftp_remove/sftp_mkdir/sftp_rmdir/sftp_rename`。
- 流水线传输：`sftp_start_download(remote,local,task_id)`、`sftp_start_upload(local,remote,task_id)`、`sftp_flush_ordered`、`sftp_refill_reads`、`sftp_finish`、`sftp_cancel(task_id)`。
- 常量：op 码（INIT=1/OPEN=3/CLOSE=4/READ=5/WRITE=6/LSTAT=7/FSETSTAT=10/OPENDIR=11/READDIR=12/REMOVE=13/MKDIR=14/RMDIR=15/REALPATH=16/STAT=17/RENAME=18；STATUS=101/HANDLE=102/DATA=103/NAME=104/ATTRS=105）、pflags（READ=0x01/WRITE=0x02/CREAT=0x08/TRUNC=0x10）、ATTRS flags、STATUS code 映射（docs/01 §12.2 表）。

### scp.tb（新，L1；依赖 ssh_channel）—— docs/01 §13（原 v1 不排期，按用户要求纳入 M4）
- `scp_upload(local,remote)`：exec `scp -t <remote>` → 收 `\0` → 发 `C0644 <size> <name>\n` → 收 `\0` → 流式发数据 → 发 `\0` → 收 `\0`。
- `scp_download(remote,local)`：exec `scp -f <remote>` → 发 `\0` → 收 `C...` 头解析 size/name → 发 `\0` → 收 size 字节 → 发 `\0`。
- 作 SFTP 不可用时的兜底；基础单测覆盖 C 头解析与确认时序。

### view_files.tb（重写，L2；依赖 tui/sftp/tasks/scp）—— docs/02 §6.2 全键位
- 状态 dict：`cwd/entries[{name,size,mtime,perms,is_dir}]/cursor/selected(name→1)/view(browse|confirm|input)/transfers(来自 tasks_snapshot)/inputbuf/inputprompt/pending_action`。
- `on_focus`：懒建 `sftp_connect` → `sftp_realpath(".")` → `sftp_opendir/readdir` 载入 cwd → 渲染。
- `render`：远程目录列表（名称/大小/修改时间/权限，光标行 `▸`）+ 传输队列（进度条 `[###---]` 用 bytes/total 自拼 + `format_speed` + `format_eta`）；行输入渲染在提示栏；确认对话框覆盖层。
- 键位（全）：`up/down`（移动）、`pgup/pgdn/home/end`（翻页/跳首尾）、`enter`（目录进入/文件选择）、`space`（多选切换）、`a/n`（全选/清空）、`d`（下载所选→行输入本地路径）、`u`（上传→行输入本地路径/通配）、`r/F5`（刷新）、`delete`（删除→确认框）、`m/x`（重命名/新建目录→行输入）、`p`（暂停/恢复首个活动传输）、`c`（取消首个活动传输）、`g`（对已完成项重新哈希校验）。
- 行输入组件：受控行编辑（`left/right/home/end/backspace/enter/esc` + 粘贴透传），enter 提交触发对应 sftp op。
- 确认对话框：`view=confirm`，`y` 执行 / `n`/`esc` 取消。

### main.tb（小改）
- `tick_timers()`（line 186）增 `sftp.sftp_poll()`（在 tasks tick 前，先推进传输再刷新速度）。
- `dispatch_event`（165）不改（SFTP 事件 L1 内部消化，不上抛）。
- 顶部注释与 `tab_hint()` 补 files tab 键位提示。

### main.manifest
- 追加 `mod=sftp`、`mod=scp`（在 ssh_conn 之后、ansi 之前的 L1 段）。

### tasks.tb
- 评估后**预计不改**（transfer 字段/速度/快照已具备）；若进度条需要通用助手再补 `tasks_format_bar(bytes,total,width)`（否则 view_files 内联拼）。

## 实现阶段
1. **sftp 协议层 + 离线单测**：编解码纯函数（所有 op 包往返）、`sftp_connect`/分帧器、同步 op。产出 `testcase/test_sftp.tb`（编解码往返 + 分帧边界 + longname 解析 + 流水线状态机用 mock 响应）。
2. **sftp 流水线传输**：下载 READ 流水线（PENDING/RCVPOOL/flush_ordered/refill/finish）、上传 WRITE 流水线、tasks 集成、cancel、sha256 校验。扩展 `test_sftp.tb`（乱序匹配/重组/按序 flush/背压/句柄预算，全 mock 离线）。
3. **view_files 全键位**：状态机 + 浏览 + 行输入 + 多选 + 确认框 + 传输队列渲染。产出 `testcase/test_view_files.tb`（纯函数部分：进度条拼接、entries 排序/翻页、选择集合、longname 列解析）。
4. **scp.tb + main 集成**：scp 上传/下载 + 单测；main `tick_timers` 接 `sftp_poll`、懒连接、manifest 追加。
5. **真机验收 + 收尾**：`testcase/test_sftp_live.tb`（连 119.96.111.210：上传 100MB→远端 `sha256sum` 比对；下载 100MB→本地 `file_read_stream`+`sha256_bytes` 比对；进度/速度回调非零；浏览/删除/重命名/新建目录冒烟）；docs/01 §12/§13、docs/02 §6.2 加实现现状标注、docs/00 §7 交付状态更新到 M4；全量离线回归（M0-M3 既有 + 新增）不破。

## 测试计划
- **离线**（`vm testcase/test_sftp.tb` 等，全 exit 0）：SFTP 包编解码往返（INIT/OPEN/READ/WRITE/CLOSE/OPENDIR/READDIR/STAT/ATTRS/STATUS/NAME）、分帧器（半包/粘包）、longname 回退解析、流水线状态机（乱序 DATA→按 offset 重组→顺序 flush、refill 维持 64、EOF finish、cancel）、scp C 头解析。
- **真机**（`test_sftp_live.tb`，凭据经命令行参数传入、不硬编码/不入库，遵循 ~80s 限流间隔）：100MB 上传 + 100MB 下载各一次，两端 sha256 一致；`tasks_add_bytes`/`format_speed` 进度速度非零且单调；浏览/进入/删除/重命名/新建目录各一次冒烟。
- **回归**：`test_wire/crypto/transport/channel/keys/tui/tasks/config` 全绿不破（auth/conn 相关 live 脚本需参数，非离线项）。

## 假设与风险
- 假设 `crypto.md` 提供 `sha256_bytes(stream)`（docs/00 §6.2 已确认内置）；若仅一次性 API 则按缺口 3 整读校验。
- 100MB 远程传输受测试服务器带宽 + ~80s 连接限流影响，验收耗时较长；单进程单连接（规避 M3 已知的同进程二次连接缺陷，docs/01 §11.3）。
- SFTP channel 与 shell channel 并存，各自 window/背压独立（`chan_consumed` 按 id）。
- `dir_list` 仅给名字（无 size/mtime/perms），本地上传列表如需元数据用 `file_size` 逐项补；远程浏览元数据来自 SFTP ATTRS（完整）。
- view_files 全键位 + 行输入 + 确认框工作量较大，按阶段 3 集中实现，纯函数尽量分离以便离线单测。