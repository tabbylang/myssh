# 拆分 view_agent 为多文件 + 提示栏跟随子功能

## 目标
1. 把 `view_agent.tb`（1361 行）拆成便于扩展的多文件：以后新增一个子面板 = 新增一个文件 + 在协调器注册一行。
2. 底部按键说明（`main.tab_hint`）不再一次性列出所有键，而是跟随当前子面板与视图态（browse/input/confirm/缺席）。
3. 行为零变化（纯结构搬移 + 新增 hint），`test_view_agent.tb` 164 项保持全绿。

## 模块依赖（无环）
```
main.tb ─ use ─► view_agent ─ use ─► agent_ui (基座: 状态ST + 纯助手)
                        │                ▲   ▲   ▲
                        └─ use ─► agent_panel_sync / _task / _rpc ─┘(各 use agent_ui)
```
`agent_ui` 只依赖 `tui / tasks / agent_client`，不依赖 view_agent 或任何 panel，故无循环 `use`。共享状态 `ST` 归 `agent_ui` 所有（panels 与 view_agent 经 `agent_ui.va_get/va_set` 读写同一份）。

## 新增文件 1：agent_ui.tb（基座：状态 + 纯助手 + 共享导航/数据访问）
从 view_agent.tb 原样搬入（保持 `va_` 命名，逻辑不改）：
- 状态：`ST`、`__VA_NF_SRC`、`VA_SYNC_DEPTH`、`VA_RPC_LOG_CAP`；`va_get/va_set/va_nf/va_ensure`
- 纯助手：`va_pad va_window va_all_digits va_is_named_key va_split_first_space va_split_spaces va_diff_mark va_size_disp va_diff_line va_diff_counts va_diff_summary va_state_disp va_task_line va_rpc_lookup va_rpc_parse va_mode_disp va_panel_tabs va_title va_emit_body va_page_rows`
- 共享导航/数据：`va_move_cursor`（sync/task 共用）、`va_remote_tasks va_diff_list va_profile va_load_last va_append_rpc`
- 顶部 `use tui / use agent_client as ac / use tasks`

## 新增文件 2：agent_panel_sync.tb（use agent_ui as va, agent_client as ac, tasks）
- `render_body(body, bodyrows)` ← 原 `va_render_sync`
- `key(kn)` ← 原 `va_key_sync`
- 动作：`open_select_dir / apply_dirs / do_diff / open_apply / do_apply / cycle_mode`（← 对应 `va_*`）
- `hint()` → ` s选目录 d预览 m模式 ⏎应用 ↑↓选`

## 新增文件 3：agent_panel_task.tb
- `render_body` ← `va_render_task`；`key` ← `va_key_task`
- 动作：`open_new_task / do_task_start / open_stop / do_stop / refresh_task_list`
- `hint()` → ` n新建 k终止 l认领 ↑↓选`

## 新增文件 4：agent_panel_rpc.tb
- `render_body` ← `va_render_rpc`；`key` ← `va_key_rpc`
- 动作：`do_ping / do_rpc / open_rpc_input`
- `hint()` → ` i/⏎命令 p延迟`

## 改造 view_agent.tb（协调器；use tui, agent_ui as va, agent_panel_sync as psync, _task as ptask, _rpc as prpc, agent_client as ac）
保留/改写：
- `va_ensure_connect / va_force_connect`（缺席页 b/r；用 `va.va_set/va.va_state_disp`）
- `va_switch_panel / va_cycle_panel`
- `va_key_browse`：非就绪→b/r；`1/2/3/tab`→切面板；否则按 panel 分派 `psync.key/ptask.key/prpc.key`
- `va_input_submit`：按 `pending_action` 分派 → `dir`:`psync.apply_dirs` / `task`:`ptask.do_task_start` / `rpc`:`prpc.do_rpc`
- `va_key_input`（行编辑，原样保留）、`va_key_confirm`：`apply`→`psync.do_apply` / `stop`→`ptask.do_stop`
- `va_render_notready`（缺席/连接中整页，原样，改用 `va.*` 助手）
- `render/on_key/on_focus/on_blur/on_event`：内部改调 `va.va_ensure`、`psync/ptask/prpc.render_body`
- 新增 `hint()`：
  - 非就绪：absent→` b 一键部署 r 重试`，deploying/starting→``（空）
  - `view==input`→` ⏎提交 esc取消 ←→/home/end 移动`；`view==confirm`→` y确认 n/esc取消`
  - browse→` 1/2/3·tab 切面板` + 当前面板的 `hint()`
- 更新文件头注释（键位段 + 偏离记录）说明新结构与动态 hint

## 改 main.tb
- `tab_hint()` 中 `ACTIVE_TAB == 5` 分支改为 `return view_agent.hint()`（其余 tab 静态串不动）。

## 改 main.manifest
- 在 `mod=view_agent` 附近新增 4 行：`mod=agent_ui`、`mod=agent_panel_sync`、`mod=agent_panel_task`、`mod=agent_panel_rpc`。

## 改 testcase/test_view_agent.tb
- 新增 `use agent_ui as vaui`（`use view_agent as va` 保留）。
- 机械替换：把所有 `va.va_` 前缀改为 `vaui.va_`（内部助手/状态存取全部带 `va_` 前缀；协议函数 `va.render()`/`va.on_key()`/`va.on_focus()` 不含 `va_`，保持 `va.`）。
- 断言逻辑与用例编号不变；可选新增 1 段校验 `view_agent.hint()` 随 panel 变化（sync/task/rpc 各含其关键键、input/confirm 态覆盖）。

## 改文档（轻量，保持文档-代码一致纪律）
- `docs/00-总览与架构.md` §5.1/§5.2：模块清单补 4 个新模块（agent_ui + 三 panel）及依赖。
- `docs/02-终端交互层设计.md` §6.0：视图协议补一句「可选 `hint()`——焦点视图返回随内部子态变化的提示栏文本，main.tab_hint 委托」；§6.5 标注 agent 提示栏已改为按子面板动态生成。

## 验证
- 运行：`$env:TABBY_PATH="D:\GitHub\Tabby-Projects\Shell"; D:\GitHub\Tabby\bin\vm.exe testcase\test_view_agent.tb` → 期望 `pass=164 fail=0`（该测试会 use 到全部新模块，等于顺带验证 `use` 解析与无环）。
- `Grep` 确认无其他文件引用 `view_agent` 内部符号（预期仅 main.tb use view_agent）。
- 不重建 `.t`（无 cl/mk 工具链命令依据）；如需分发产物再另行构建。

## 假设
- Tabby 的 `use` 按根目录同名 `.tb` + TABBY_PATH 解析，新增模块只需建文件并登记 manifest（与现有 22 模块一致）。
- 仅 agent tab 引入动态 `hint()`；其余 tab 提示栏保持静态（未来可按同模式推广，不在本次范围）。
- 拆分是纯结构搬移，不改任何交互/渲染/协议行为（除新增动态 hint）。