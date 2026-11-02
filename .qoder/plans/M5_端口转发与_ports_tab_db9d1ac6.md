# M5 端口转发与 ports tab 实现计划

## 摘要

按 docs/01 §14 + docs/02 §6.4 实现 M5：新增 `fwd.tb`（-L direct-tcpip / -R tcpip-forward+forwarded-tcpip / -D SOCKS5 + 合并读泵），重写 `view_ports.tb`（ports tab 全键位），扩展 `ssh_channel.tb`（direct-tcpip 构造 + 入站 OPEN 派发）、`ssh_conn.tb`（全局请求 81/82 关联）、`main.tb`（fwd_poll 接入 + cfg.forwards 消费）。纯 `.tb`、零 extern。

**两项已确认决策**：
1. 合并读泵用**主线程内联 `io_wait(watch,0)`**（非常驻 emit）——所有 channel 与本地 socket 操作在主线程，规避 `ssh_channel.tb` 头声明的「CHAN 仅由应用线程访问、无互斥」不变量被 emit 的 `chan_send_data`（读 win_out→发送释放 GIL→写 win_out）与主线程 WINDOW_ADJUST 派发竞态破坏。此为对 docs §14.4 的**记录在案偏离**。
2. **完整 live 验收**复用 119.96.111.210（凭据/目标经 CLI 传入，单进程单连接规避 §11.3 二次连接缺陷）。

验收：离线全量回归不破现有 740 项 + 新增全绿；live -L curl HTTP / -D SOCKS5 / -R roundtrip / ≥10 并发全通过；版本 0.4.0-m4 → 0.5.0-m5。

## 架构与数据流（核心决策）

- **线程模型**：main-thread-only。`fwd_poll()` 在 `main.tick_timers` 内每帧调用，`io_wait(WATCH,0)` 非阻塞探测本地 socket 就绪子集。无 `fwd_loop` emit。转发延迟受主循环 ~20ms 节拍约束（curl/浏览器无感）。
- **local→channel**：就绪的已连接 socket → `tcp_recv_bytes(id,0)` → fwd 自管窗口分片发送（读 `ch.chan_get(chan).win_out`，取 `min(win,maxpkt,32KB,avail)` 切片 `chan_send_data`，规避其 `blocked` 半发不报进度的问题）；满窗余量存 `bridge.pending_out`，且**停读该 socket**（TCP 自然背压），下帧先 flush pending_out。
- **channel→local**：`conn_drain_events` 的 `chan_dispatch` 把 fwd channel DATA 入其 rxq → `fwd_poll` 排空 rxq（仿 `sftp_pump_once`）→ `tcp_send_bytes(local_sock)` + `chan_consumed` + `tasks_add_bytes`。
- **异步开 channel**：每条转发连接开 direct-tcpip 不阻塞——`chan_alloc` + 发 OPEN，`bridge.state=opening`；每帧查 `ch.chan_get(chan).state`：`open`→established+flush，`closed`(OPEN_FAILURE)→teardown。（区别于 sftp 的一次性阻塞 `chan_open_session`。）
- **v1 已知限制**：channel→local 的 `tcp_send_bytes` 阻塞（保证写完），本地读者卡住会阻塞主循环；转发规模上限 64（docs/05 §2）；IPv4 only（SOCKS5 ATYP 04 回 unsupported）。

## A. ssh_channel.tb 扩展（协议层）

- `chan_build_open_direct_tcpip(local, window, maxpkt, dest_host, dest_port, orig_ip, orig_port)`：通用 OPEN 头（复用 `chan_build_open` 的 type=`direct-tcpip`）后追加 4 专有字段（string dest_host, u32 dest_port, string orig_ip, u32 orig_port）。
- `chan_open_direct_tcpip_async(dest_host, dest_port, orig_ip, orig_port)` → local id（`chan_alloc` + `transport_send_packet`，state=opening，不等 CONFIRMATION）。
- `chan_dispatch` 新增入站 `CHANNEL_OPEN(90)`：解析通用头（type string / sender_chan u32 / window u32 / maxpkt u32），`chan_alloc` 本地 id（state=`open_inbound`、remote=sender_chan、win_out=window、win_out_max=maxpkt），type 专有剩余字节存 `meta.open_payload`（opaque stream），本地 id 追加模块级 `CHAN_INBOUND_OPEN`。非 `forwarded-tcpip` 类型同样入队，由 fwd 决定 confirm/fail。
- `chan_take_inbound_opens()` → 取出并清空 `CHAN_INBOUND_OPEN`（list[{local_id, type, payload}]）。
- `chan_open_confirm(local_id)` / `chan_open_fail(local_id, reason, desc)`：fwd 决定后发 OPEN_CONFIRMATION（复用 `chan_build_open_confirmation`，window=CHAN_WINDOW/maxpkt=CHAN_MAXPKT）/ OPEN_FAILURE，并置 state。

## B. ssh_conn.tb 扩展（全局请求关联）

- `conn_drain_events` 新增 msg 80/81/82：REQUEST_SUCCESS(81)/FAILURE(82) → 解析可选 u32 port（tcpip-forward port=0 时携带实际端口）→ 组装 `{type:global_reply, success, port?}` 推 out；对端主动 GLOBAL_REQUEST(80) want_reply=TRUE → 回 REQUEST_FAILURE(82)（RFC 4253 §11.4），FALSE → 静默忽略。
- `conn_send_global_request(kind, payload_stream)` → 发 GLOBAL_REQUEST(80) want_reply=TRUE（fwd 用于 tcpip-forward / cancel-tcpip-forward）。
- 关联：v1 fwd 同时只挂一个 want_reply 全局请求，global_reply 按到达即配对（docs §11.2 发出序匹配的简化）。

## C. fwd.tb 新建（转发引擎，核心）

依赖 ssh_wire / ssh_channel / ssh_transport / tasks。模块态：`FWD`（id→rule）、`BRIDGE`（bridge_id→bridge）、`WATCH`（io_wait 监视的本地 socket id list）、`FWD_RUNNING`、`FWD_MOCK` + mock socket 层（仿 `SFTP_MOCK`）。

- **纯函数（离线单测）**：
  - `fwd_parse_spec(ftype, spec)` → {bind, port, host, hostport}：-L/-R 取 3 段(bind=127.0.0.1)或 4 段；-D 取 1 段或 2 段；OpenSSH 语法；非法→nf。
  - `fwd_socks5_greeting(stream)` → {ok, consumed} | need_more（`05 NMETHODS METHODS`，判含 00 NO AUTH）。
  - `fwd_socks5_request(stream)` → {ok, cmd, host, port, consumed} | need_more（CMD=01 CONNECT；ATYP 01 IPv4 / 03 域名 / 04 IPv6→unsupported）。
  - `fwd_socks5_reply(code)` → stream（`05 code 00 01 00000000 0000`）。
  - `fwd_format_rule` / `fwd_format_traffic`（显示辅助，流量走 tasks 1024 进制口径）。
- **规则生命周期**：`fwd_add_rule(ftype, spec)`（解析 + -L/-D `tcp_listen(bind,port)` / -R `conn_send_global_request(tcpip-forward)` + `tasks_register(fwd,title)` + 加 WATCH + FWD 表；端口占用/解析失败→nf）、`fwd_del_rule(id)`（关监听 / cancel-tcpip-forward；活动 bridge 排空后移除）、`fwd_toggle_rule(id)`（启停）、`fwd_edit_rule(id, spec)`（删重建）。
- **bridge dict**：{id, rule_id, kind(L/R/D), local_sock, chan, state(socks5_s1/socks5_s2/opening/established/closing), pending_out, pending_in(握手缓冲), dest_host, dest_port, bytes_up, bytes_down}。
- **`fwd_poll()`**（每帧）：① `chan_take_inbound_opens()` → forwarded-tcpip：解析 open_payload(host_connected/port/originator) → `tcp_connect(host,port,timeout)`（客户端本地连接）→ 成功 `chan_open_confirm` + 建 bridge(R,established)，失败 `chan_open_fail`；② `io_wait(WATCH,0)` 就绪子集：监听 socket→`tcp_accept(srv,0)`（-L 建 bridge + `chan_open_direct_tcpip_async`；-D 建 bridge socks5_s1，加 WATCH）；已连接 socket→`tcp_recv_bytes(id,0)`（notfound→teardown；size>0→socks5 态喂握手状态机 / established 且未满窗→local→channel 分片发送）；③ 每个 established bridge：先 flush pending_out（窗口恢复），再排空 channel rxq→`tcp_send_bytes`+`chan_consumed`+`tasks_add_bytes`（channel→local），close/eof→teardown；④ teardown：`chan_close` + `tcp_close_with_linger(local)` + 移出 WATCH + 删 bridge。
- **FWD_MOCK 层**：`fwd_net_listen/accept/connect/recv/send/wait/close` wrapper，mock 模式查测试注入的假 socket 表（注入 local 收包、捕获 local 发包、模拟 accept/connect 结果），channel 侧走真实 chan_* 但 transport 发送捕获——对齐 test_sftp 的 mock 风格。
- **快照导出**：`fwd_rules_snapshot()` → list[rule 显示 dict]、`fwd_stats(id)` → {conns, bytes}、`fwd_on_global_reply(ev)`（-R tcpip-forward 结果回写实际端口/失败）、`fwd_shutdown()`（关全部监听 + cancel 全部 -R + teardown 全部 bridge）。

## D. main.tb 集成

- `use fwd`；`tick_timers` 内 `sftp_poll` 后加 `fwd_poll()`。
- `dispatch_event` 新增 `global_reply` → `fwd.fwd_on_global_reply(ev)`。
- `run()` 连接成功分支消费 `CFG.forwards`：遍历 `fwd_add_rule(type, spec)`；失败规则状态栏标注（不致命）。
- `main_cleanup` 前调 `fwd_shutdown()`；`tab_hint` 加 ports tab 键位提示；`MYSSH_VERSION` → `0.5.0-m5`。

## E. view_ports.tb 重写（ports tab）

依赖 tui / tasks / fwd / ssh_conn。仿 view_files 的 `ST` dict + `view(browse|input|confirm)` + `vp_get/vp_set`。
- `render()`：规则表（类型 / 本地-远端 / 目标 / 连接数 / 累计流量，来自 `fwd_rules_snapshot`），底部行输入/确认框（仿 view_files 渲染在内容区底部），无规则提示 `a 添加`；渲染铁律纯文本无 SGR、光标 `▸`。
- `on_key` 按 view 路由：browse（up/down 选、`a` 添加→行输入 spec、`e` 编辑、`d` 删除→确认框、`enter` 启停、`r` 刷新）；input（行编辑 + enter 提交→`fwd_add_rule`/`fwd_edit_rule`、esc 取消）；confirm（y→`fwd_del_rule` / n、esc）。
- `on_focus`（force_full + 拉快照）、`on_event`（fwd 统计刷新）。

## F. tasks 集成 + manifest

- fwd 规则注册为 tasks（type=`fwd`，title=`-L 127.0.0.1:8080 -> localhost:80`），bridge 流量经 `tasks_add_bytes` 累计（tasks tab 显示转发行，docs/02 §6.3 已含示例）；规则存在=active、删除=done。
- `main.manifest` 追加 `mod=fwd`（在 `mod=scp` 后）。

## G. 文档与版本

- docs/00 §7 加 M5 交付状态段落（仿 M4）；docs/01 §14 加实现现状标注（§14.1-14.4 落地 + 主线程内联 io_wait 偏离说明 + 计数）；docs/02 §6.4 加 view_ports 实现现状标注（仿 §6.2）。
- 版本 0.5.0-m5（仅 main.tb）。不改 docs 设计正文、不编辑 M4 plan 文件。

## 实现顺序（分阶段，每阶段编译+离线测试后再进下一阶段）

1. A（ssh_channel 扩展）+ test_channel 扩展
2. B（ssh_conn 全局请求）
3. C 纯函数（spec/SOCKS5）+ FWD_MOCK 层 + test_fwd 纯函数段
4. C 的 -L（accept/异步 open/背压/teardown）+ test_fwd -L
5. C 的 -D SOCKS5 + test_fwd -D
6. C 的 -R（tcpip-forward + 入站 forwarded-tcpip）+ test_fwd -R
7. D（main 集成 + cfg.forwards + manifest）
8. E（view_ports）+ test_view_ports
9. F（tasks 集成，随 4-8 织入）+ G（文档/版本）
10. 全量离线回归 + main.tb --selftest
11. live：test_fwd_live.tb + 真机验收

## 测试计划

- **离线**：`test_channel.tb` 扩展（direct-tcpip 构造回解、入站 OPEN 派发→alloc+队列、confirm/fail 报文）；`test_fwd.tb` 新建（spec 解析 L/R/D 各段数+非法、SOCKS5 greeting/request 解析 IPv4/域名/IPv6-unsupported/CMD 非 CONNECT + reply 构造、FWD_MOCK 下 -L accept→open→双向桥接、窗口背压 pending_out、-D 完整握手→桥接、-R 入站→tcp_connect→桥接、teardown）；`test_view_ports.tb` 新建（render 纯函数格式化/空态、on_key browse/input/confirm 状态迁移，mock fwd）。全量回归不破现有 740。
- **live**（`test_fwd_live.tb`，复用 119.96.111.210，凭据+目标经 CLI 传入，无参 SKIP exit 2）：-L 本地监听→经服务器转发到从其可达的 HTTP 目标→本地 HTTP GET 校验响应；-D SOCKS5 CONNECT 同目标校验（等价 curl --socks5）；-R 服务器监听→连入→客户端本地起回显 listener→校验往返；≥10 并发 -L 连接同时转发全部稳定完成。

## 假设

- 119.96.111.210 允许 AllowTcpForwarding（OpenSSH 默认 yes）且有从其可达的 HTTP 目标（实现时确认；无则用服务器本机端口或公共端点）。
- v1 IPv4 only、转发上限 64、channel→local 阻塞写为已知限制。