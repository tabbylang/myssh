# M3 TUI 框架与 shell tab

按 docs/02（终端交互层）与 docs/01 §10-§11 实现。验收（docs/00 §7 M3）：vim/htop 冒烟、resize 生效、切 tab 逃逸键可用。用户选择「完整基建 + 单测与真机脚本透传」。

## 关键设计决策（决策完整，实现时无需再抉择）
- 单一事件抽取点：新增 `ssh_conn.drain_events()` 作主循环唯一 rxq 消费方（docs/02 §11.2），CHANNEL_* 交 `ssh_channel.chan_dispatch`，其余组装为 conn 级事件。避免多读者。
- 非阻塞 drain：`transport_recv_msg(0)`/`chan_next_event(id,0)` 因 `while(waited<0)` 不检查队列，无法用于主循环。给 ssh_transport 新增 `transport_poll_msg()`（检查 rxq 一次、不 sleep、alive==0 或空 → nf）。
- 纯函数可测化：把副作用与逻辑分离，使 §14 单测离线可跑——
  - `tui_diff(lines, prev, rows)` → `{dirty, out}`（纯），`tui_commit` 调它 + `io_write`；
  - `tui_route_key(raw, mode, esc_state)` → `{actions:list, state}`（纯状态机，§7.2 三态），main 应用 actions（切 tab/退出/上发/交视图）。
- 布局（§5.6）：行0 状态栏、行1..ROWS-3 内容区、行ROWS-2 tab 栏、行ROWS-1 提示栏；内容区高度 = pty rows = `ROWS-3`（docs/02 §6.0 的「ROWS-4」按 §10.3「ROWS-3」口径统一）。最小 80x24，低于则占位页。
- 逃逸键默认 ctrl+space（单字节 0x00），config `escape_key` 可配（候选 0x1E/0x1D/0x1C）；透传模式直接比对 raw 0x00 不解码。
- 重连（§11.3）M3 不做（已知同进程二次连接缺陷）：连接失败进离线页（q 退出 / r 尽力重试，标注受该缺陷限制）；正常退出走 ctrl+space+q。
- 四桩视图（files/tasks/ports/agent）：`render()` 返回「M4/M5/M6 待实现」占位内容区、`on_key` 空实现，仅为切 tab 演示；不含真实逻辑。

## L1 小改动（先行，保回归绿）
- `ssh_transport.tb`：新增 `transport_poll_msg()`；`transport_connect` 复位 `error_code`（消除残留 peer_closed 噪声）。
- `ssh_channel.tb`：新增 `chan_request_window_change(id, cols, rows, )` fire-and-forget（`transport_send_packet(chan_build_request_window_change(remote,cols,rows))`，want_reply=FALSE 不等回复）。

## 新建模块
- `ansi.tb`（§3）：ESC_CSI/CLEAR_SCREEN/CLEAR_LINE/CURSOR_HOME/CURSOR_HIDE/CURSOR_SHOW/ALT_ON/ALT_OFF/MOUSE_OFF/RESET_SGR + `sgr/fg/bg/cursor_to/osc_title`。反引号 `\xHH` 构造，仅 8 色+bright。零依赖。
- `tui.tb`（§2/§4/§5）：`io_*` 薄封装（term_raw/term_read_key/term_size/term_write_bytes/term_is_tty）；按键解码表（§4.2 全表，按序列长度降序匹配、backspace 双值 0x7f/0x08、多字节 UTF-8 原样、ESC 最长匹配）+ `io_key_decode`；帧缓冲 CURR/PREV/DIRTY + `tui_init/tui_diff/tui_commit` + 节流(FRAME_MS=33, timestamp_ms) + `tui_resize`；布局常量 + 状态/tab/提示栏渲染助手；`tui_route_key` 三态逃逸状态机。依赖 ansi。
- `tasks.tb`（§9）：任务注册表 dict + 环形日志（`log_append/tail`，上限截断、单行截断）+ 速度快照（`tasks_tick` 用 timestamp_ms，≥200ms 窗口，elapsed≤0 回拨跳过；`format_speed/format_eta/progress_bar`，1024 进制一位小数）。零依赖。
- `config.tb`（§10）：顶层 `plugin_load(\`json\`)`；CLI 解析（`[user@]host`/别名、`-p`、`-i`、`-L/-R/-D` 收集、`--config`、`-v`）；`~/.myssh/config.json` 载入/合并/校验（未知字段忽略并警告、escape_key 非法回退默认、servers 缺 host 报错、首次运行写示例）；`~` 展开（env_get HOME/USERPROFILE，get_os 平台）；优先级 CLI>别名>defaults。口令不经 CLI。
- `ssh_conn.tb`（§11）：`conn_connect(cfg)`（crypto_probe→transport_connect→auth_run（publickey 若 -i 存在→password 回退，口令经 auth_prompt 事件）→chan_open_session→chan_request_pty(内容区尺寸)→chan_request_shell）；`conn_drain_events()`（transport_poll_msg 循环→CHANNEL_* 交 chan_dispatch 并从 shell channel 收事件→组装 chan_data/chan_ext/chan_close/chan_eof/exit_status/conn_state/disconnect 事件 list）；`conn_window_change(cols,rows)`；`conn_send_data`；`conn_keepalive_tick`（ssh_keepalive_sec 全局请求）；`conn_close`（关 channel+disconnect+清表）。依赖 transport/auth/channel/keys/crypto。
- `view_shell.tb`（§6.1）：透传视图。`on_focus`（CLEAR_SCREEN+设 DECSTBM 内容区+回放 pending 尾屏+恢复直写）、`on_blur`（停直写，后续入 pending 有界缓冲 4MB+环形日志）、`on_event`（chan_data→`io_write`+`tasks.log_append`）、`on_key`（raw→逃逸前缀检测→非逃逸整段 `ssh_conn.conn_send_data`）、`render`（透传不用帧缓冲，返回空/占位）。依赖 tui/ansi/tasks/ssh_conn。
- `view_files.tb`/`view_tasks.tb`/`view_ports.tb`/`view_agent.tb`：桩视图（§6.0 协议五函数，占位内容）。

## main.tb 重写（§11）
保留 `--version/--help/--selftest`。`run(argv)`：config.load→tui.io_enable_raw（false→报「需要交互式终端」退出）→ansi 初始化(CLEAR+HOME+ALT_ON+MOUSE_OFF)→tui.init(io_size)（<80x24 占位页）→tasks.init→conn_connect（失败→离线页）→view_shell.on_focus→主循环（io_key_poll(20)→tui_route_key→drain_events→dispatch_event→tick_timers→check_resize→render_frame）。退出：ctrl+space+q / 状态栏 q→conn_close+io_restore+清屏回主屏。

## main.manifest
追加 `mod=` ansi/tui/tasks/config/ssh_conn/view_shell/view_files/view_tasks/view_ports/view_agent。

## 测试计划
离线纯函数单测（vm 跑绿）：
- `testcase/test_tui.tb`：ansi 常量/sgr/cursor_to/osc_title 字节精确；§4.2 按键解码全表（单字节控制字符、CSI/SS3 变体、ESC+字符 alt、多字节 UTF-8、空串、backspace 双值、最长匹配回归、未知→nf）；行 diff（空→全量、无变化→零输出、单行变化→单行重写含 cursor_to 前缀、resize→PREV 重建全量）；逃逸状态机（§14 全用例，透传/框架两模式各一套）。
- `testcase/test_tasks.tb`：环形日志容量边界(199/200/201)、单行截断、tail(n) 顺序；速度快照(≥200ms 窗口、首窗口 --、speed0 ETA、timestamp_ms 回拨不产负速)。
- `testcase/test_config.tb`：CLI 解析(user@host/-p/-i/别名/--config/-v/-L-R-D)、config.json 载入合并校验(未知字段警告/非法 escape_key 回退/缺 host 报错)、~ 展开。
真机脚本（用户凭据经参数传入，单进程单连接，规避重连缺陷）：
- `testcase/test_conn_live.tb`：连 119.96.111.210→pty+shell→发 `echo myssh-shell-ok\r` drain 验证 DATA 回显→发 `stty size\r` 验证 pty 尺寸=内容区→`conn_window_change` 改尺寸→再发 `stty size\r` 验证新尺寸生效（window-change 打通）。
最终 vim/htop 全屏、resize 自适应、五 tab 循环切换无残影、小屏占位页、离线页：由用户本地交互冒烟确认。

## 收尾
- 全量离线回归（wire/crypto/transport/auth/channel/keys + 新 tui/tasks/config）跑绿。
- docs/02 各节加「实现现状(M3)」标注、docs/00 模块表状态同步；记忆记录 M3 完成与关键经验（transport_poll_msg 非阻塞 drain、纯函数分离便于 TUI 单测）。
- 清理测试临时产物。

## 假设与风险
- 假设 Windows/Linux 下 ctrl+space 经 `term_read_key` 交付单字节 0x00（docs/4.2）；若真机不符，改用候选逃逸键（config 可配）——在交互冒烟时确认。
- 桩视图仅满足切 tab 演示，files/tasks/ports/agent 真实逻辑属 M4/M5/M6。
- 重连（§11.3 第2条）M3 不实现，沿用上一里程碑记录的已知缺陷与规避（独立进程各建一连接）。