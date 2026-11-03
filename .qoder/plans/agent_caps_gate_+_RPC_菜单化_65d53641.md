# agent 能力协商 gate 面板 + RPC 白名单菜单化

## 目标
1. 细粒度 caps：`agent.sh` 广播「功能族（sync/task/rpc）+ 每条 RPC 命令（rpc.<name>）」支持集；客户端 `agent_has_cap()` 据此 gate 面板可见性与 RPC 菜单项。
2. RPC 面板从「行输入命令」改为「命令选择菜单」：↑↓ 选、⏎ 执行；需参命令进 input 收集参数；`file_delete` 额外走 confirm 二次确认。
3. 向后兼容：老 agent（未广播功能 caps）→ legacy fallback，三面板全可见、RPC 全命令可选，功能不退化。
4. 测试三套件 + 文档同步；行为铁律（纯文本渲染、三态长度==内容区行）不变。

## 已确认决策
- caps 粒度：细粒度（功能族 `sync`/`task`/`rpc` + 每命令 `rpc.sys_info` 等 6 个）。
- `file_delete`：input 输入路径 → confirm 二次确认 → 执行。
- `disk_usage`：input 可选路径（回车留空=全盘 `df -P`）。
- RPC：完全菜单化，移除 `i` 自由文本输入。

## Part A — 协议侧 caps（agent.sh + agent_proto + agent_client）

### A1 `agent.sh` `send_agent_hello()` 增广播功能 caps
在现有 `base64`/`sha256` 之后，用既有 `sub_add_str "$TAG_NAME" "<token>"` 追加静态 token：
- 功能族：`sync` `task` `rpc`（agent.sh 恒支持三族）
- RPC 命令：`rpc.sys_info` `rpc.disk_usage` `rpc.mem_usage` `rpc.net_listen` `rpc.process_top` `rpc.file_delete`

### A2 版本戳 bump（触发远端重部署，§3.5）
`agent.sh` 的 `AGENT_VERSION="0.6.1-m6"` 与 `agent_proto.tb` 的 `AGENT_VERSION = \`0.6.1-m6\`` **同步改为 `0.6.2-m6`**（两处必须一致，否则版本比对不触发重传，老 agent.sh 不会广播新 caps）。

### A3 `agent_client.tb` 暴露 caps 访问
- 新增 `agent_has_cap(name)`：遍历 `SESSION.caps`（结构为 `proto_decode_fields` 输出的 `[{tag,value}]`），`tag==proto.TAG_NAME` 且 `proto.proto_val_str(value)==name` → 返回 1，否则 0。
- 新增 `agent_caps_list()` → `list[string]`（全部 cap 名，便于测试与菜单过滤）。
- `agent_state()` 保持精简，不加字段；view 侧直接调 `ac.agent_has_cap(...)`。

## Part B — 面板可见性 gate（agent_ui + view_agent）

### B1 `agent_ui.tb` 新增 legacy-aware gate 助手
- `va_family_ok(name)`：`ac.agent_has_cap(name)==1` **或** legacy（`sync`/`task`/`rpc` 三个族 cap 全不存在 → 视为老 agent 全支持）。
- `va_visible_panels()` → 有序 `list[string]`，含 `va_family_ok` 通过的 `sync`/`task`/`rpc`。
- `va_rpc_supported(cmdname)`：`ac.agent_has_cap(\`rpc.\`+cmdname)==1` 或 legacy（无任何 `rpc.*` cap → 全支持）。

### B2 `va_panel_tabs(active, visible)` 改签名
只渲染 `visible` 中的面板标签（不可见的省略），保持紧凑；调用点传入 `va_visible_panels()`。

### B3 `view_agent.tb` 面板切换/渲染/hint gate
- `va_key_browse`：`1`/`2`/`3` 仅当对应面板在 `visible` 中才 `va_switch_panel`，否则 no-op；`tab` 在 `visible` 列表内循环（`va_cycle_panel` 改为基于 visible 顺序）。
- 进入/切换后若当前 `panel` 不在 `visible` → 落到 `visible[0]`（在 `render`/`va_switch_panel` 处校正）。
- 边界：`visible` 为空（理论不发生）→ body 显示「agent 未提供可用功能」占位，长度仍 == bodyrows。
- `hint()`：面板切换前缀按可见数量动态生成（如仅 2 个可见则不提示 `3`）；`render()` 用 `visible` 决定分派与 tabs。

## Part C — RPC 菜单化（agent_panel_rpc + agent_ui + view_agent）

### C1 RPC 命令元数据表（`agent_panel_rpc.tb`）
新增 `rpc_menu()` → `list[dict{name,id,label,argmode}]`，按 `va.va_rpc_supported(name)` 过滤，展示顺序：
- `sys_info`(id1,argmode=none) / `disk_usage`(id2,optional) / `mem_usage`(id3,none) / `net_listen`(id4,none) / `process_top`(id5,none) / `file_delete`(id6,required)
- label 用中文短名（如「系统概览 / 磁盘占用 / 内存 / 监听端口 / 进程 Top / 删除文件」）。

### C2 `render_body` 重构为「菜单 + 日志」
- 顶部：命令菜单行（每行 `▸`/` ` marker + label + 参数提示，如 `disk_usage  [路径可选]`、`file_delete  [需路径]`），cursor 高亮当前项。
- 底部：`rpc_log` 响应尾随（沿用现有环形日志渲染，行数 = bodyrows − 菜单行数 − 分隔）。
- 纯文本无 SGR；总行数由协调器 `va_emit_body` 补齐。

### C3 `agent_ui.va_move_cursor` 增 `rpc` 分支
当前 rpc 面板 `total=0` 为 no-op；改为 `panel==\`rpc\`` 时 `total = 菜单长度`（经 `prpc` 无法反向依赖 → 在 agent_ui 内联一份「支持命令计数」或让 va_move_cursor 接收 total 参数）。**决定**：agent_ui 新增 `va_rpc_menu_count()`（复用 C1 过滤逻辑的计数版，避免 agent_ui↔panel 循环依赖：把命令元数据表下沉到 `agent_ui`，panel 只读取），`va_move_cursor` 的 rpc 分支用它。
- 即：命令元数据表 `va_rpc_menu()` 定义在 **agent_ui**（基座），`agent_panel_rpc` 与 `va_move_cursor` 共用，保持无环依赖。

### C4 `agent_panel_rpc.key(kn)` 重写
- `↑`/`↓`/`home`/`end`/`pgup`/`pgdn` → 菜单导航（`va.va_move_cursor`）。
- `enter`（或 `x`）→ 执行选中命令，按 argmode：
  - `none` → 立即 `do_rpc_id(id, [])`（新增：直接按 cmd_id 执行，不经文本解析）。
  - `optional`（disk）→ 置 `view=input`、`pending_action=rpc_disk`、`inputprompt=磁盘路径（回车=全盘）`、`inputbuf=``。
  - `required`（file_delete）→ 置 `view=input`、`pending_action=rpc_del`、`inputprompt=删除远端文件路径`、`inputbuf=``。
- `p` → `do_ping()`（不变）。
- 移除 `i`。保留 `do_rpc(line)` 兼容？→ 移除文本解析入口，改 `do_rpc_id(id, argv)` + `do_disk(path)` + `do_file_delete(path)`；`va_rpc_parse`/`va_rpc_lookup` 仍保留（agent_ui 纯函数，测试与其他用途），但面板不再调用 parse。

### C5 `agent_panel_rpc.hint()` 改为 ` ⏎执行 p延迟 ↑↓选`（去掉 `i/⏎命令`）。

### C6 `view_agent.tb` input/confirm 分派扩展
- `va_input_submit`：现有「空 buf → 空输入已取消」改为 **action-aware**：
  - `rpc_disk`：空 buf 合法（=全盘）→ `prpc.do_disk(\`\`)`；非空 → `prpc.do_disk(buf)`。
  - `rpc_del`：空 buf → 报错「路径不能为空」留在/退回 browse；非空 → 置 `view=confirm`、`pending_action=rpc_del_confirm`、`pending_arg=buf`、`confirm_text=删除远端文件 <buf>？`。
  - 其余（dir/task/rpc 旧路径按新动作调整）不变。
- `va_key_confirm`：`y` 分派增 `rpc_del_confirm` → `prpc.do_file_delete(va_get(\`pending_arg\`))`。
- 新增 ST 键 `pending_arg`（input→confirm 间暂存路径）；`va_ensure` 初始化默认 ``。

## Part D — 测试

### D1 `test_agent_client.tb`
- `agent_has_cap` / `agent_caps_list`：注入带功能 caps 的 HELLO（`sync`/`rpc`/`rpc.disk_usage` 等）→ 断言命中/未命中。

### D2 `test_agent_sh.tb`
- 断言 `send_agent_hello` 输出的 caps 含 `sync`/`task`/`rpc` 与 6 个 `rpc.*` token（现有 `HELLO 带 caps` 断言扩展）。

### D3 `test_view_agent.tb`
- **重写 section 16（RPC 面板）**为菜单流：菜单渲染含各命令 label；↑↓ 移动 cursor；⏎ 无参命令（sys_info）直接执行 → mock RPC 响应尾随（`[code 0]`/stdout）；disk → input（空=全盘 / 带路径）→ 执行；file_delete → input 路径 → confirm → `y` 执行（mock）；`p` PING。
- **section 18 hint**：rpc hint 断言改为含 `⏎执行`/`p延迟`，去掉 `i命令`。
- **新增 section（caps gate）**：注入仅 `sync`+`task` caps → RPC 面板 tab 不渲染、`3` 键 no-op、`tab` 循环跳过 rpc；注入 legacy caps（仅 `base64`/`sha256`）→ 三面板全可见（fallback）。
- `go_ready`/`inject_agent_hello` 增「可注入自定义 caps 列表」的变体（默认仍 `[base64,sha256]` 走 legacy，最小化既有 churn）。

### D4 回归：`test_agent_client` / `test_agent_sh` / `test_view_agent` 三套件全绿；`main.tb` 冒烟编译。

## Part E — 文档
- `docs/03`：§7.1 HELLO caps 语义（功能族 + `rpc.<name>` token 命名约定 + legacy fallback）；§10.2 RPC 控制台由「行输入」改述为「白名单命令选择菜单（需参命令 input 收集、file_delete confirm）」；§3.5/§10.1 版本 bump 说明；§11.4 记录 file_delete 新增确认框（相对现状的安全性增强）。
- `docs/02` §6.5：RPC 面板键位表改 `↑↓选 ⏎执行 p延迟`；实现现状/偏离记录追加「细粒度 caps gate 面板可见性 + RPC 菜单化」。
- `docs/00` §7：版本号 `0.6.1-m6 → 0.6.2-m6`（若该处有版本记录）。

## 验证
- 三套件全绿（期望 test_view_agent 由 179 增长，新增 caps gate + RPC 菜单用例）。
- `main.tb` 冒烟编译通过（`view_agent.hint()`/`agent_has_cap` 引用可解析）。
- `Grep` 确认无其他文件引用被移除的 RPC 文本输入符号。

## 假设 / 风险
- 细粒度 caps **当前无行为差异**（agent.sh 恒全支持三族与 6 命令），价值在版本漂移防护 + 未来精简 agent；legacy fallback 保证老 agent.sh 不退化。
- 版本戳必须两侧同步 bump，否则已部署的老 agent.sh 不重传 → 走 legacy fallback（功能不损，但 gate 不生效）。
- 命令元数据表下沉到 `agent_ui` 以避免 `agent_ui ↔ agent_panel_rpc` 循环依赖（`va_move_cursor` 需菜单计数）。
- file_delete confirm 为新增交互态，复用现有 `view=confirm` 机制，不新增视图态种类。