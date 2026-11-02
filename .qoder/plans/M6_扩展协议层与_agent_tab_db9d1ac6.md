# M6 扩展协议层与 agent tab

## 摘要

实现 docs/03（L3）全量：`agent_proto.tb`（TLV 帧 §5 + b64lines 信封 §6）、`agent.sh`（POSIX sh 哑执行器 §3/§7-10，约 800 行，live-only）、`agent_client.tb`（会话状态机 §4 + tasks/RPC/sync 三族 §8-10）、`view_agent.tb` 重写（§6.5 三子面板 + 缺席降级 §12）；`main.tb`/`main.manifest` 集成；三处 docs 标注。交付节奏仿 M5：**离线模块全绿认证 + live E2E 脚本交付**，agent.sh 真机验证由用户在测试服务器实跑。版本 `0.5.1-m5` → **`0.6.0-m6`**（里程碑边界，minor 跳版）。

## 关键架构决策（已核实）

- **agent channel 独立读泵**：`conn_collect_channel_events` 仅抽 `shell_id` channel（[ssh_conn.tb](file:///d:/GitHub/Tabby-Projects/Shell/ssh_conn.tb) L140 硬编码 `channel=sid`），故 agent channel 数据**不经** `dispatch_event`。`agent_client` 用 `chan_next_event(chan_id, 0)` 在 `agent_poll()` 内非阻塞抽干自有 channel rxq（`data` 为 stream），完全镜像 `fwd_poll` 合并读泵模式；`tick_timers` 于 `fwd_poll` 后接入 `agent_poll`。
- **远端任务终止零改动打通**：tasks tab `k` 已置 `stop_flag`（本轮交付）；`agent_poll` 扫描 tasks 注册表中 `type=remote` 且 `stop_flag=1` 且有 `pid` 的任务 → 发 `TASK_STOP` → 清标志。**view_tasks 不改**，兑现「机制已就位、随 M6 点亮」。
- **非阻塞连接状态机**：`agent_connect()` 仅启动（state=DEPLOYING，发起 sftp 上传打包的 `agent.sh`）即返回；`agent_poll()` 每帧推进 DEPLOYING（等上传 task done）→ STARTING（`chan_open_session`+`chan_request_exec('sh ~/.myssh-agent/agent.sh')`+等 HELLO，10s 超时）→ READY，保持 UI 响应（view_agent.on_focus 惰性触发，仿 view_files）。
- **base64 内置已核实**：`base64_encode(bytes)`→string（接 string/stream/byte list，NUL 安全，`A-Za-z0-9+/=`）、`base64_decode(s)`→string（二进制安全），信封 §6 可行。
- **同步字节面走 SFTP**：`sftp_start_download(remote,local)` / `sftp_start_upload(local,remote)`（[sftp.tb](file:///d:/GitHub/Tabby-Projects/Shell/sftp.tb) L851/L1063）承担文件字节 + agent.sh 部署；SYNC_* 只走元数据/决策（§9.5）。
- **本地 mtime 缺口**：本地仅 `file_size`/`dir_list`（无 mtime/perms stat），故 client 侧 diff（§9.3）降级为 **size + 抽样 hash**，完成后全文件 hash 校验兜底；docs/03 标注为 v1 工具链缺口。
- **config**：`agent_heartbeat_sec=15` 已存在于 `config_defaults`（[config.tb](file:///d:/GitHub/Tabby-Projects/Shell/config.tb) L100），NOOP 心跳直接读用；v1 无需新增 CLI/config 键（agent tab 聚焦自动部署）。

## 阶段计划（每阶段编译 + 离线测试绿后再进下一阶段）

### 阶段 1：agent_proto.tb — canonical TLV 帧（§5）
- 常量：`AGENT_VERSION`、`PROTO_VERSION=1`、msg_type 枚举（HELLO=0x01 … NTF=0x13，§7 总表）、tag 语义枚举。
- `proto_build_frame(msg_type, msg_id, fields)`→stream：`msg_type(1B)‖msg_id(4B BE)‖field_count(2B BE)‖fields`；field=`tag(1B)‖len(4B BE)‖value`；复用 `ssh_wire` 的 `wire_put_u32`/`wire_put_string` + `list_to_stream`。
- `proto_parse_frame(stream)`→dict{type,msg_id,fields:list[tag/value]} | nf（长度异常/截断）。
- 字段助手：`proto_field(tag,value)`、value 解释器（u32/u64/str/bytes/子 TLV 列表）；嵌套 TLV 编解码。
- **测试** `testcase/test_agent_proto.tb` §1：全 msg_type 往返、msg_id 回带、嵌套 TLV、缺失/多余/超长字段、损坏帧→nf。

### 阶段 2：agent_proto.tb — b64lines 信封（§6）
- `proto_encode_envelope(frame_id, frame_stream)`→list[`F <fid> <part> <total> <b64>\n`]：`base64_encode` 后按 1024 b64 字符分片（`str_byte_len`/`str_sub`）。
- `proto_feed(data_stream)`：跨帧行缓冲（channel 数据任意分块到达）+ 按 `\n` 切行 + 按 frame_id 分桶重组（part 覆盖幂等）+ 收满 total→`base64_decode`→`proto_parse_frame`→交付；返回 list[帧 dict]。
- 防滥用上限（§6.4）：单帧 ≤4MB / ≤4096 片、未完成桶 ≤8、单行 ≤1100 字符 → 超限置协议错误标志（agent_client 断会话）；非 F 行首字母容错跳过。
- `proto_reassembly_reset()`。
- **测试** `test_agent_proto.tb` §2：≤768B 单片、多片重组、乱序片覆盖幂等、重复片、4096 片上限触发、非 F 行容错、跨 feed 调用的半行缓冲。

### 阶段 3：agent.sh — POSIX sh 哑执行器（§3/§7-10）【live-only】
- 仓库根新建 `agent.sh`（约 800 行，纯 POSIX sh，无 bashism）：工具探测矩阵（§3.4：base64/sha256/stat GNU|BSD/find/nohup/tail/dd/od）→ 帧读循环（`IFS= read -r`）→ 分片重组（`eval` 动态变量名，frame_id 经 `[0-9]+` 过滤）→ od/printf 二进制桥（§6.5，二进制永不进 shell 变量）→ `case $msg_type` 分发。
- 消息实现：HELLO（启动即主动发 caps）/NOOP（静默）/PING→PONG/STAT/HASH（sha256 或 size+mtime 降级）/LIST/READ_CHUNK（dd）/WRITE_CHUNK（base64 -d 落盘）/TASK_START（nohup+pidfile）/TASK_LIST（认领孤儿）/TASK_STATUS+TASK_LOG（2s 轮询、`wait $pid;ec=$?` 收割、NTF 500ms 节流）/TASK_STOP（仅 pidfile 登记 PID，graceful=SIGTERM/-9）/RPC（白名单 1-6：sys_info/disk/mem/net/top/file_delete）/SYNC_MANIFEST/SYNC_APPLY。
- 输入校验（§11.2）：路径非 NUL/换行/空、≤4096；offset/len 界；file_delete 拒目录。
- 退出：stdin EOF 仅清自身状态，不杀 nohup 任务。
- **不在本环境验证**（无 sshd/凭据）；随阶段 9 live 脚本交付用户实跑。

### 阶段 4：agent_client.tb — 会话状态机 + agent_poll（§4）
- 模块态：`SESSION`（state/chan_id/agent_ver/proto_ver/caps/frame_seq/rxbuf）、`REPLY_WAIT`（msg_id→{type,ts,timeout}）、`MX` mutex；`AGENT_MOCK` seam（`agent_mock_enable`/`inject_data`/`take_sent`，镜像 fwd_mock，离线可测）。
- `agent_connect()`：ABSENT→DEPLOYING（`sftp_start_upload('agent.sh','~/.myssh-agent/agent.sh')`，非阻塞启动）即返回。
- `agent_poll()`（tick_timers 调用）：①推进状态机（DEPLOYING 等上传 task done→STARTING：`chan_open_session`+`chan_request_exec`+等 HELLO 10s→READY）；②`chan_next_event(chan_id,0)` 抽干 rxq→`proto_feed`→路由（响应按 msg_id 命中 REPLY_WAIT；NTF msg_id=0→订阅者/共享 dict 事件）；③NOOP 心跳（`agent_heartbeat_sec`，连续 2 次无响应→ABSENT）；④扫描 remote 任务 stop_flag+pid→TASK_STOP（见架构决策）。
- `agent_request(msg_type,payload,timeout)`→响应 dict | nf（§13 超时矩阵：STAT/LIST/HASH 10s、TASK_START 30s、PING 5s；不自动重发）。
- `agent_state()`→SESSION 只读快照（view_agent 渲染）、`agent_notify_sub(task_id)`、`agent_on_disconnect()`（→ABSENT）、`agent_shutdown()`（chan_close）。
- **测试** `testcase/test_agent_client.tb` §1：mock channel 下状态机迁移（ABSENT→DEPLOYING→STARTING→READY）、HELLO 交换、请求/响应 msg_id 关联、NTF 路由、心跳超时→ABSENT、agent_request 超时→nf。

### 阶段 5：agent_client.tb — tasks/RPC/sync 高层 op（§8-10）
- 任务族：`agent_task_start(cmd,args)`→`tasks_register('remote',cmd)`+`tasks_set_pid`（tasks.tb 新增 pid 字段 setter）+发 TASK_START 回填 pid；`agent_task_list()`（重连认领，重建 tasks 条目）；`agent_task_log(pid,since)`→解码追加本地环形日志（`tasks_log_append`）；`agent_task_stop(pid,graceful)`。
- RPC 族：`agent_rpc(cmd_id,argv)`→{code,stdout}；`agent_ping()`→往返延迟 ms（PING/PONG，timestamp_ms 差分）。
- 同步族：`agent_sync_manifest(path,depth)`；`agent_hash(path)`；client 侧 diff 计算（§9.3，本地 `dir_list`+`file_size` 递归遍历，size+抽样 hash 降级）；`agent_sync_apply(op,path)`（删除等）；字节搬运调 `sftp_start_upload/download`；断点续传状态持久化本地 `~/.myssh/sync/<profile>.state.json`（§9.4，file_write/file_read）。
- tasks.tb：新增 `tasks_set_pid(id,pid)` + snapshot 携带 pid（remote 任务用）。
- **测试** `test_agent_client.tb` §2：三族 op 的帧编码正确性 + mock 响应解码 + diff 规则表（§9.3 五种组合）+ tasks 注册表回写（pid/state/log）。

### 阶段 6：view_agent.tb 重写（§6.5 / docs/02）
- ST dict + 惰性 va_get/va_set；子面板态（`sync`|`task`|`rpc`）+ `absent` 降级页 + 行输入/确认态；`on_focus` 惰性 `agent_connect`（state=ABSENT 且已连接时）。
- 面板切换 `1`/`2`/`3`/`tab`；同步面板：`s` 选本地目录（行输入）、`d` diff 预览（SYNC_MANIFEST+本地遍历→`+新增/~修改/-删除/!冲突` 逐文件）、`enter` 应用（冲突跳过并列出，删除类确认框）；任务面板：远端任务列表（同源 tasks 快照）、`n` 新建（行输入→TASK_START）、`k` 终止（→stop_flag，agent_poll 发 TASK_STOP）、日志尾随；RPC 面板：行输入 `cmd 参数`→RPC 响应尾随、`p` PING 延迟。
- 缺席页（§12.2）：失败原因 + 「shell/files/tasks 本地/ports 全部可用」指引 + `b` 一键部署 + `r` 重试。
- 纯函数分离（pad/window/diff 格式化/行解析/面板渲染）；渲染铁律纯文本无 SGR、光标 `▸`、三态渲染长度 == 内容区行数。
- **测试** `testcase/test_view_agent.tb`：子面板切换、缺席降级页、行输入、diff 预览渲染、任务/RPC 面板（mock agent_client 快照）、render 长度 == 内容区行。

### 阶段 7：main.tb + manifest 集成
- [main.tb](file:///d:/GitHub/Tabby-Projects/Shell/main.tb)：`use agent_proto`/`use agent_client`；`tick_timers` 于 `fwd_poll` 后加 `agent_client.agent_poll()`；`dispatch_event` 的 `disconnect`/`conn_state=closed` 分支加 `agent_client.agent_on_disconnect()`；`tab_hint` 加 `ACTIVE_TAB==5`（agent 键位：`1/2/3 面板 s选目录 d预览 ⏎应用 n新建 k终止 p延迟 b部署 r重试`）；`main_cleanup` 于 `conn_close` 前加 `agent_shutdown`；`MYSSH_VERSION` `0.5.1-m5`→`0.6.0-m6`。
- [main.manifest](file:///d:/GitHub/Tabby-Projects/Shell/main.manifest)：追加 `mod=agent_proto`、`mod=agent_client`（view_agent 已在）。
- **验证**：`main.tb --version`（0.6.0-m6）+ `--selftest` 全模块编译通过。

### 阶段 8：docs 标注（仿 M4/M5 风格）
- [docs/00 §7](file:///d:/GitHub/Tabby-Projects/Shell/docs/00-总览与架构.md)：新增「交付状态（截至 M6，2026-11）」blockquote（模块清单、agent channel 独立读泵偏离、远端任务 stop_flag 打通、本地 mtime 缺口降级、版本 0.5.1→0.6.0-m6、离线回归新基线、live 脚本交付说明）。
- [docs/02 §6.5](file:///d:/GitHub/Tabby-Projects/Shell/docs/02-终端交互层设计.md)：view_agent 实现现状 blockquote（三子面板键位、纯函数、渲染铁律、偏离记录）。
- [docs/03](file:///d:/GitHub/Tabby-Projects/Shell/docs/03-扩展协议层设计.md)：§5/§6/§4/§9 实现现状标注（proto/信封/状态机落地 + 本地 mtime 缺口 + agent.sh live-only）。

### 阶段 9：test_agent_live.tb — E2E 真机验收脚本（§14）【交付用户实跑】
- `testcase/test_agent_live.tb`：args=host/port/user/password（无参→SKIP `process_exit(2)`）；单进程单连接（规避 §11.3 二次连接缺陷）；四阶段：①部署 agent.sh→HELLO 握手→PING 往返延迟；②任务全链路 `sh -c 'sleep 2; echo done'`（START→STATUS NTF→LOG 增量→STOP→exit_code）；③同步 `./testdata` 目录（manifest→diff→上传/下载→两端 hash 一致）；④RPC 白名单（sys_info/disk_usage）+ agent 缺席降级（错误路径）。
- **验证**：编译通过 + 无参 SKIP EXIT=2；真机实跑由用户在测试服务器执行并回报。

### 阶段 10：全量离线回归 + 认证
- 全量离线回归：既有 15 套 + `test_agent_proto` + `test_agent_client` + `test_view_agent`（`*live*` 除外），全绿 0 失败，记录新基线总数。
- `main --version`（0.6.0-m6）+ `--selftest` 通过。

## 测试计划

- **离线（本环境认证）**：test_agent_proto（TLV 全 msg_type 往返 + 信封分片/重组/上限）、test_agent_client（mock channel 状态机 + 三族 op 编码/解码 + diff 规则表）、test_view_agent（三子面板 + 缺席页 + render 长度）；全量回归不破既有 1336 项。
- **live（用户实跑）**：test_agent_live.tb 四阶段 E2E + agent.sh 的 sh 兼容矩阵（dash/bash --posix/busybox ash/mksh，用户在 Linux 容器逐个跑）+ 工具回退路径（隐藏 sha256sum 强制 shasum/openssl）。

## 假设与风险

- agent.sh（约 800 行 POSIX sh）本环境无 sshd/凭据，**只能交付后由用户真机验证**（仿 M5 test_fwd_live）；离线仅能验证 .tb 侧 proto/client(mock)/view。
- 部署源路径：`agent.sh` 置于仓库根，dev 下 CWD 相对解析；打包安装路径解析属 M7（mk 打包），v1 用 CWD 相对 + 可选 config `agent_source` 覆盖。
- 本地无 mtime/perms → sync diff 降级 size+hash（v1 约束，docs/03 标注）。
- `chan_open_session` 为一次性有界阻塞调用（STARTING 阶段），steady-state 全非阻塞；若实测阻塞过久则改异步开道（仿 M5 `chan_open_direct_tcpip_async`）。
- 若 `str_byte_len`/`stream_to_str`/`dir_list` 等内置实测缺失或语义不符 → 按 M4「工具链缺口调整」模式记录并绕行。