# 05 · Tabby 需求说明（残余缺口清单）

> **导读**：本文档汇总 myssh 设计过程中识别出的 Tabby 语言 / 内置库 / 工具链 / extern 与内存桥残余缺口，
> 共 20 条（第 20 条为 2026-11-03 实现期新增），每条按四段式组织：**现状与证据 → 对 myssh 的影响 → 建议 API → 短期绕行**。
>
> - 「现状与证据」段的每条论断都给出可核验出处（`.claude/skills/tabby/` 文档路径、常量名、
>   Tabby 源码文件或项目群实证），不含猜想性论断；
> - 「建议 API」面向 Tabby 官方工具链（长期方向），**不构成本项目 v1 的实现范围**；
> - 「短期绕行」是 v1 设计已采用的方案，均已在 [00](00-总览与架构.md)–[04](04-插件规格.md) 落地，
>   并标注对应章节；P0 / P1 条目另附**「绕行验收」**段——给出该绕行在 M0–M7 里程碑中的
>   可判定验收手段（绕行不等于免检）。
>
> **⚠ 状态更新（2026-10 skill 复核）**：对照更新后的 `.claude/skills/tabby/`（CHANGELOG 至 2026-10-23）与
> Tabby 源码逐条复核，19 条中 **5 条已由官方内置能力解决**（第 2 / 3 / 9 / 10 / 14 条）、**3 条部分解决**
> （第 4 / 5 / 15 条），其余 11 条现状未变。已解决 / 部分解决条目的绕行方案在
> [00](00-总览与架构.md)–[04](04-插件规格.md) 已相应修订：`term_io.tb` 适配层**退役**改用内置 `term_*`
> （第 9 条）、合并读泵改 `io_wait`（第 2 条）、速度显示改 `timestamp_ms()`（第 3 条）、`tcp_connect` 直接带
> `timeout_ms`（第 14 条）、emit 线程预算按 1024 上限放宽（第 10 条）、crypto_shim 的 CSPRNG / ECDH-P256 / ECDSA-P256
> 改走内置（第 5 / 15 条，函数面 17→12）。按 §21 维护纪律，已解决条目**保留原文与四段式**，仅在条目顶部
> 标注「已解决 @ 日期」并说明替代能力，以下方汇总表的「状态」列为准。
>
> **⚠ 状态更新（2026-10-30 Tabby 侧源码复核）**：Tabby 维护方对照源码逐条复核本清单，结论：第 4 条残余面**关闭**
> （emit 参数语义已完整定义，深拷贝不采纳）；第 8 条**前提修正**（内置 `zlib_*` 已有，但 SSH 压缩是跨包流式上下文，
> 一次性 API 覆盖不了）；第 11 / 17 条**语义已文档化**（且 `mem_read_string` 读侧同样在首个 NUL 截止，比原文描述更严）；
> 第 16 条佐证（`extern` 的 `list` 参数类型曾是永远传 NULL 的死分支，现为编译错误）；第 12 条缺口收窄（非 Windows 路径
> 即 libffi、源码已有 `__APPLE__` 分支，缺的是构建脚本与实测）；第 7 条影响面上调（`hmac_sha1` 对 known_hosts 哈希行是
> 主流客户端默认配置，非「老服务器」专属）。各条目顶部横幅已更新。
>
> **状态更新（2026-10-31）**：Tabby 侧三批落地后，19 条中 **15 条已解决**（1 / 2 / 3 / 5 / 8 / 9 / 10 / 11 / 14 / 15 / 16 / 17 / 18 / 19 与第 4 条关闭），
> **第 7 条部分解决**（RSA-SHA2 已内置；但 `hmac_sha1` 实测为 VM 缺陷、实算 HMAC-SHA-512，hashed known_hosts 不支持 → 存明文 + TOFU，见第 7 条顶部实测复核横幅），
> **第 6 条（struct）由 Tabby 侧决定不做、直接用 dict**，第 12 / 13 条（macOS）是唯一仍待官方的事项。上报队列相应收口（见 §21）。
>
> **状态更新（2026-12-04）**：VM 侧已修复 `hmac_sha1` / `hmac_sha1_bytes` 缺陷（RFC 2202 四向量实测全过，hex API 恢复 40 字符）。
> **第 7 条 hmac-sha1 子项解决**：myssh 已移除对应 workaround——MAC 提议恢复 `hmac-sha1-etm@openssh.com` / `hmac-sha1`（置 sha2-256 之后，
> 能力探测按 RFC 2202 验值），hashed known_hosts `|1|` 行恢复正常匹配（`ssh_keys.keys_hashed_host_match`）；
> 互通验收：本地 paramiko 服务端强制 `aes256-ctr + hmac-sha1` 全链路认证成功。DH-group14 / nistp384/521 仍无，第 7 条整体仍为部分解决。
>
> 相关文档：[00](00-总览与架构.md) §3（可行性矩阵缺口行逐条指向本文）、§9（风险登记表——与本文条目互链，映射见第 21 节）；
> [01](01-SSH协议层设计.md) §3.1（算法协商）、§14.4（线程预算与读泵轮询）；
> [04](04-插件规格.md)（系统库适配层设计，**已整卷归档**：crypto_shim 层废除、零 extern）§2.2（crypto_shim 函数表）、§2.8（测试向量与版本矩阵）、§4（M0 extern 验证点 V1–V11）、§5.3（已知限制）。

## 0. 汇总表与收录规则

| # | 主题 | 优先级 | 类别 | 状态（2026-10 复核） | v1 处置 |
|---|---|---|---|---|---|
| 1 | TCP_NODELAY / SO_KEEPALIVE socket 选项 | P0 | 内置库 | ✅ 已解决（内置 `tcp_set_option`，2026-10-31） | 连接建好后 `nodelay`；SSH 层 keepalive 可保留为应用层兜底 |
| 2 | sock_poll 就绪聚合 API | P0 | 内置库 | ✅ 已解决（内置 `io_wait`） | 改用 `io_wait`（10ms 轮询绕行废止） |
| 3 | 毫秒级时间戳 `timestamp_ms()` | P1 | 内置库 | ✅ 已解决 | 直接用内置 `timestamp_ms()`（秒粒度差分废止） |
| 4 | emit 跨线程参数传递语义未定义 | P0 | 语言核心 | ✅ 已解决（语义完整定义：标量/string 按值、集合共享引用；残余面关闭） | 共享 dict + mutex 纪律保留其并发安全部分 |
| 5 | 加密原语（AES-GCM/CTR / ECDH / ECDSA / RSA-SHA2 / X25519 / Ed25519 / CSPRNG / SHA-512） | P0 | 内置库 | ✅ 已解决（2026-10-31：含 RSA-SHA2，`rsa_sign` / `rsa_verify` / `rsa_import_pkcs8`） | crypto_shim 整体退役，myssh 零 extern |
| 6 | 用户自定义类型（struct）缺失 | P2 | 语言核心 | ⛔ 不做（Tabby 侧决定：直接用 dict） | dict 工厂函数即正式方案，不再是绕行 |
| 7 | RSA/ECDSA/DH-group14/hmac-sha1 老算法 | P2 | 内置库 + bigint | ⚠ 部分解决（RSA-SHA2 已内置；**`hmac_sha1` VM 缺陷已修复（2026-12-04，RFC 2202 全过）**；DH-group14、nistp384/521 仍无） | RSA 主机/用户密钥可用；**hmac-sha1(-etm) MAC 与 hashed known_hosts 已恢复**；known_hosts 写入仍为明文 + TOFU |
| 8 | zlib@openssh.com 压缩 | P2 | 内置库 | ✅ 能力已解决（流式 `deflate_stream_*` / `inflate_stream_*`，2026-10-31） | v1 仅提议 `none`（压缩路径留待后续里程碑） |
| 9 | 终端控制能力（raw mode/非阻塞按键/尺寸/原始输出） | P0 | 内置库 | ✅ 已解决（9 个内置 `term_*`） | 改用内置 `term_*`（`term_io.tb` 退役） |
| 10 | emit 并发线程上限 16（`MAX_ASYNC_THREADS`） | P1 | VM | ✅ 已解决（升至 1024，`--max-events` 可调） | 线程预算放宽 |
| 11 | mem_* 读写语义与大块上限行为未文档化（strlen 截断 / 65535 钳制） | P0 | 工具链 | ✅ 已解决（语义已文档化 + 新增 `mem_write_bytes` / `mem_read_bytes`，2026-10-31） | base64 出入桥与 49151B 分块可退役 |
| 12 | extern 的 macOS 支持 | P0 | 工具链 | ❌ 未解决（缺口收窄：代码路径已是 libffi，缺构建与实测） | v1 平台收窄 Win+Linux；本条阻塞（后续）三平台目标 |
| 13 | 工具链 `build_macos.sh` 与 macOS CI | P1 | 工具链 | ❌ 未解决 | 与第 12 条联动：VM 分发缺口跟踪 |
| 14 | `tcp_connect` 阻塞无超时参数 | P1 | 内置库 | ✅ 已解决（新增 `timeout_ms`，覆盖 DNS） | 直接带 `timeout_ms`（计时放弃绕行简化） |
| 15 | 系统加密库能力/版本差异兼容矩阵维护成本 | P1 | 生态 | ✅ 已解决（SSH 全部算法含 RSA 已是纯 C 内置，矩阵消失） | `crypto_capabilities()` 探测退役 |
| 16 | extern 支持 byte/stream 参数直传 | P1 | 工具链 | ✅ 已解决（extern `stream` 参数类型，2026-10-31；返回通道走 `mem_read_bytes`） | base64 进方向桥可退役 |
| 17 | `mem_write_string` strlen 语义与 Tabby 字符串长度自携带语义矛盾 | P1 | 工具链 | ✅ 已解决（`mem_write_bytes` 二进制写入，2026-10-31；`mem_write_string` 保持 C 字符串语义并已文档化） | `mem_write_int32` 分块可退役 |
| 18 | `bcrypt_pbkdf` / 有口令私钥解密 | P2 | 内置库 + extern | ✅ 已解决（内置 `bcrypt_pbkdf`，2026-10-31） | 加密私钥可直接加载 |
| 19 | extern 库名别名 / SONAME 解析支持 | P1 | 工具链 | ✅ 已解决（库名 `a\|b\|c` 候选列表，2026-10-31） | 一条声明写三个 SONAME，探测逻辑退役 |
| 20 | 本地鼠标事件（`term_read_key` 读不到点击） | P1 | 内置库 | ✅ 已解决（`term_mouse(mode)`，2026-11-03） | 透传 tab 按远端 `?1000h`/`?1000l` 开关 `term_mouse` |

**优先级定义**：

- **P0**：影响 v1 核心功能或正确性，v1 必须有明确解法（绕行方案）；
- **P1**：影响 v1 非核心体验或开发 / 发布运维，v1 有绕行但代价可感知；
- **P2**：v1 明确不做（范围裁剪），列为长期方向。

**状态标注约定**（以汇总表「状态」列为准）：

- **✅ 已解决**：官方内置能力已覆盖，绕行方案在 00–04 废止并改用内置（第 2 / 3 / 9 / 10 / 14 条）——条目保留原文与四段式作为决策历史，顶部标注替代能力；
- **⚠ 部分解决**：官方新增能力覆盖条目的一部分，绕行方案相应收窄但仍需保留（第 4 / 5 / 15 条）；
- **❌ 未解决**：现状未变，绕行方案照旧。

历史上「短期 extern 适配、长期建议内置」的标注（第 5、9 条）已部分兑现：第 9 条（终端）官方内置 `term_*` 全面收编、`term_io.tb` 退役；第 5 条（加密）官方内置纯 C 的 CSPRNG / ECDH-P256 / ECDSA-P256，crypto_shim 相应收窄——印证「适配层函数表即建议内置 API 的同构预演，官方收编时可直接平移」（第 21 节上报路径）。

**条目编号是跨文档锚点**：[00](00-总览与架构.md) §3 缺口矩阵、§9 风险表，[01](01-SSH协议层设计.md) §3.1/§8.3/§10/§14.4，[04](04-插件规格.md) §1.1/§5.3 均以「第 N 条」或条目主题（「macOS extern 支持条目」「extern 直传条目」）引用本文；调整条目主题时必须全库同步。

**证据出处速查表**（「现状与证据」段引用的全部外部出处，核验时按下表定位）：

| 出处 | 被引用条目 | 核验要点 |
|---|---|---|
| `.claude/skills/tabby/builtins/networking.md` | 1 / 2 / 14 | **第 1 条已解决（2026-10-31）**：新增 `tcp_set_option(id, name, value)`（nodelay / keepalive / keepidle / keepintvl / keepcnt，失败一律抛可捕获错误，TCP 与 SSL id 均适用）；**第 2 条已解决**：新增 `io_wait(watch, timeout_ms)` 聚合等待（就绪子集，2026-10-05）；**第 14 条已解决**：`tcp_connect(host, port [, timeout_ms])` 建连期限且覆盖 DNS 解析（2026-10-08） |
| `.claude/skills/tabby/builtins/time.md` | 3 | **第 3 条已解决**：新增 `timestamp_ms()`（毫秒 Unix 时间戳，与 `timestamp()` 同一墙钟，`timestamp_ms()/1000 == timestamp()`；SKILL 约定 21） |
| `.claude/skills/tabby/events/emit.md`、`builtins/collections.md` | 4 | **第 4 条部分解决**：仍 32 参数上限（`MAX_ASYNC_ARGS`）；集合实参语义已在 collections.md 文档化（共享同一集合、不复制、事件任务持有至结束），且 2026-10-08 修复了「集合实参被换成另一个集合」的损坏 |
| `.claude/skills/tabby/builtins/threading.md` | 4 / 10 | GIL 模型；**第 10 条已解决**：emit 上限升至 **1024**（`MAX_ASYNC_THREADS` 默认值，`vm --max-events <n>` 1..65535 可调；池满排协作队列 + stderr 告警 + `--emit-wait`）/ 64 mutex；`mutex_create` 等签名 |
| `.claude/skills/tabby/builtins/crypto.md` | 5 / 7 | **第 5 条部分解决**：内置新增 `crypto_random_bytes`（CSPRNG）、`ec_p256_keygen/ecdh/sign/verify`（ECDH-P256 + ECDSA-P256，纯 C）、`aes_128_gcm_*`、`hkdf_sha256`；**仍无** AES-256-GCM/CTR、SHA-512、X25519、Ed25519、RSA。**第 7 条仍未解决**：无 hmac_sha1、无 bigint/DH |
| `.claude/skills/tabby/language/types.md`、`builtins/types.md` | 6 | 值类型清单，无 struct/class 语法 |
| `.claude/skills/tabby/builtins/io.md` | 9 | **第 9 条已解决**：新增 9 个原始终端 I/O 内置 `term_raw`/`term_read_key`/`term_read_bytes`/`term_size`/`term_write`/`term_write_bytes`/`term_write_err`/`term_flush`/`term_is_tty`（2026-09-18，SKILL 约定 44）——`term_read_key` 双平台统一返回 xterm 转义序列（Windows 内部将 INPUT_RECORD 转译），跨 Win/Linux/macOS |
| `.claude/skills/tabby/builtins/memory.md` | 11 / 16 / 17 | **2026-10-30 已文档化**（「文本语义」节）：`mem_write_string` 按 `strlen(str)+1` 写入（首个嵌入 NUL 即截断）；`mem_read_string` 将 max_len 钳制到 65535（`MARSHAL_BUF_SIZE-1`）**且结果在首个 NUL 处截止**（读回缓冲后再 `strlen`，`builtin_mem.c` L186）——含 NUL 的二进制读写两个方向都不可用，无错误码 |
| `.claude/skills/tabby/language/strings.md` | 11 | 堆分配无 64KB 上限；`throw` 消息缓冲 64KB 定长（先例） |
| `.claude/skills/tabby/modules/extern.md` | 12 / 16 / 19 | 「仅 Windows x64 与 Linux x86-64」「其他平台不支持」原文；仅标量（int/real/string/byte）+ 指针 + callback、≤16 参数、无 struct 传值、字符串实参含 NUL 抛错；无库名候选列表 / SONAME 解析支持。**2026-10-30**：参数/返回类型清单成为编译期强制（`list`/`stream` 等报 `'extern' parameter type 'list' is not supported`），此前 `list` 可编译通过但 VM 侧是永远传 NULL 的死分支 |
| `D:\GitHub\Tabby\src\common\src\socketio.c` | 1 | 仅设 `SO_REUSEADDR` / `SO_RCVTIMEO` |
| `D:\GitHub\Tabby\build_all.bat` / `build_linux.sh` | 13 | 无 macOS 对应物 |
| 项目群实证（WebMaster `ws.tb`） | 4 | emit 传 dict 引用损坏 |

---

## 1. TCP_NODELAY / SO_KEEPALIVE socket 选项（P0 · 内置库）

> **✅ 已解决 @ 2026-10-31**：Tabby 新增 `tcp_set_option(id, name, value) → bool`（`builtins/networking.md`），`name` 为 `nodelay` / `keepalive` / `keepidle` / `keepintvl` / `keepcnt`（后三者秒 / 次），即本条建议 API 的第一种形式。**所有失败都抛可捕获错误**（未知名、非 TCP socket、平台不支持、`setsockopt` 失败），不返回 false——没生效的 nodelay 从外面看不出来。Windows 10 1709+ / Linux / macOS 五个名字都可用（Windows 走 `TCP_KEEPIDLE/INTVL/CNT`，无需 `SIO_KEEPALIVE_VALS`），更老 Windows 对后三者抛 `not supported on this platform`，可捕获后退回 SSH 层 keepalive。SSL socket 的 id 同样适用。**绕行调整**：[01](01-SSH协议层设计.md) 连接建立后立即 `nodelay`；SSH 层 `keepalive@openssh.com` 仍建议保留（探测「TCP 通但 sshd 已死」的半开场景是 TCP keepalive 做不到的），TCP keepalive 作为第二层兜底。M1「快速输入回显延迟」实测项保留，用于确认 nodelay 生效。以下为原始记录。

**现状与证据**：`builtins/networking.md` 的 TCP API 表（`tcp_connect` / `tcp_listen` / `tcp_accept` / `tcp_recv` / `tcp_send` / `tcp_close`）不含任何 socket 选项设置接口；`D:\GitHub\Tabby\src\common\src\socketio.c` 的 socket 初始化仅设置 `SO_REUSEADDR` 与 `SO_RCVTIMEO`（[00](00-总览与架构.md) §3 引用行），既未设置 `TCP_NODELAY`，也未暴露 `SO_KEEPALIVE` 族（keepidle / keepintvl / keepcnt）配置。

**对 myssh 的影响**：

1. **Nagle 算法**（客户端→服务端方向只有按键 / 请求小包）：
   - 无在途未确认数据时 Nagle 不缓存独立小包（立即发送）——单次按键回显不受影响；
   - 快速连续输入时，前包未 ACK 的后续小包会被 Nagle 合并——典型影响为低毫秒级批处理；
   - 真正的 Nagle × 延迟 ACK 交互劣化（40ms 级）需要「客户端小包 + 服务端小回包交替且服务端延迟 ACK」的组合——SSH echo 场景是否命中待实测（已列入 M1 验证项）；
2. **SO_KEEPALIVE 不可配**：空闲死连接（网线拔出、NAT 表项超时、对端整机消失）在 TCP 层无兜底探测，需应用层自建。

**建议 API**：`tcp_set_option(id, name, value) → int`（`name` ∈ `nodelay` / `keepalive` / `keepidle` / `keepintvl` / `keepcnt`），或最简专用形式 `tcp_set_nodelay(id, on) → int`。VM 内 socket 子系统已统一持有句柄并注册进 IOCP/epoll/kqueue 监视器，加一层 `setsockopt` 转发的实现成本极低，且与平台无关（三系统调用同名）。

**短期绕行**（v1 已采用）：

- SO_KEEPALIVE → SSH 层 `keepalive@openssh.com` 全局请求：30 秒间隔、连续 3 次无响应判死线（[01](01-SSH协议层设计.md) §4.9 keepalive）。应用层保活反而更可靠——SSH keepalive 是加密载荷，不会被中间设备当作 TCP keepalive 探测包静默丢弃，且能同时探测「TCP 通但对端 sshd 已死」的半开场景；
- TCP_NODELAY → v1 接受默认 Nagle；M1 互通测试加入「快速输入回显延迟」实测项（连续击键 10 秒、对比逐字符回显延迟分布），若感知劣化则推动本条目升级优先级。

**绕行验收**（P0 条目须有可判定的验收手段）：①keepalive 绕行——M1 用 `iptables`/防火墙规则静默丢弃测试连接的所有包，观测 myssh 在 90–120 秒内（30s × 3 次无响应）判死线并进入断线流程，UI 状态从「已连接」转「断开」；②Nagle 影响——M1 记录快速输入场景的回显延迟分布（对比 Windows `ssh.exe` 基线），若 P99 差异 >10ms 则升级本条目优先级并评估临时手段。

## 2. socket 就绪聚合 API `sock_poll`（P0 · 内置库）

> **✅ 已解决 @ 2026-10-05**：Tabby 新增内置 `io_wait(watch, timeout_ms)`（`builtins/networking.md`），聚合等待一组 socket 返回就绪子集，支持 `{sock:[], ipc:[]}` dict 形式与 `timeout_ms=0` 非阻塞探测——与本条建议 API `sock_poll(ids_list, timeout_ms) → list` 语义基本同构。**绕行废止**：[01](01-SSH协议层设计.md) §14.4 合并读泵已从「10ms 短超时逐个轮询」改为单次 `io_wait` 就绪驱动；64 连接上限、每秒 ~6400 次探测的 CPU 代价测算、M5 轮询阈值随之作废。以下为原始记录，保留作决策历史。

**现状与证据**：`builtins/networking.md` 网络模型节明示 VM 内部已由平台原生设施驱动就绪通知——「Windows 用 IOCP（zero-byte overlapped WSARecv），Linux 用 epoll（边缘触发），macOS 用 kqueue（EV_CLEAR）……客户端 socket 在创建时注册进监视器，数据到达时立即唤醒阻塞中的 `tcp_recv`」。**但就绪状态不暴露给 .tb 层**：不存在「等待一批 socket 中任意一个可读」的聚合 API，`tcp_recv` 只能逐个带超时探测。

**对 myssh 的影响**：端口转发的合并读泵（[01](01-SSH协议层设计.md) §14.4）必须对（监听 socket + 全部桥接连接）逐个做 10ms 短超时 `tcp_recv` 轮询：

```tabby
// 合并读泵主循环（示意，[01] §14.4）
while (running == 1) {
    var int i = 0
    while (i < total_sockets) {          // 监听 + 桥接连接
        var string data = tcp_recv(socks[i], 0)   // timeout_ms=0 非阻塞探测
        // …就绪则派发桥接 / accept…
        i = i + 1
    }
    sleep(10)                            // 每轮 10ms
}
```

典型规模（≤64 连接）每秒约 6400 次系统调用级探测——CPU 可忽略但纯浪费；规模上千时 CPU 线性上升且调度粒度（最坏 10ms/轮）劣化转发延迟。

**建议 API**：`sock_poll(ids_list, timeout_ms) → list`——聚合等待一批 socket id，返回就绪子集（id 列表）。VM 内部一次 `epoll_wait` / `WSAWaitForMultipleEvents` / `kevent` 即可服务，与现有唤醒机制同源，无新增系统设施；timeout_ms=0 立即返回当前就绪集，用于与其他事件的组合轮询。

**短期绕行**（v1 已采用）：合并读泵 10ms 短超时轮询（[01](01-SSH协议层设计.md) §14.4，含 CPU 代价测算）；v1 声明转发规模上限 64 连接（超出仅性能降级，不失效）；读泵单线程内顺序探测保证无竞态。

**绕行验收**：M5（端口转发里程碑）实测 64 连接并发转发时读泵 CPU 占用 <5%（单核）且转发附加延迟 <15ms（10ms 轮询周期 + 处理时间）；超过任一阈值则重新评估分桶多读泵或推动本条目。

## 3. 毫秒级时间戳 `timestamp_ms()`（P1 · 内置库）

> **✅ 已解决**：Tabby 新增内置 `timestamp_ms()`（`builtins/time.md`，SKILL 约定 21），毫秒 Unix 时间戳、与 `timestamp()` 同一墙钟（`timestamp_ms()/1000 == timestamp()`）——即本条建议 API。**绕行废止**：[02](02-终端交互层设计.md) §8 速度显示已从「秒粒度差分 + 块计数估算」升级为毫秒精度瞬时速度；M1 性能基准可用亚秒采样（不再局限于「总字节 / 总秒数」均值形态）。以下为原始记录。

**现状与证据**：`builtins/time.md`：`timestamp()` 返回 Unix 时间戳**秒**，且明示「分辨率为秒，不提供毫秒/微秒精度；同一秒内多次调用会返回相同值」。整个 time 模块（`timestamp` / `timezone` / `time_format` / `sleep`）无任何亚秒精度读数。注意：事件系统的 `timeout(ms)` 块是毫秒语义，说明 VM 内部有毫秒时钟，只是未暴露为读数 API。

**对 myssh 的影响**：

1. SFTP / 目录同步的速度显示（[02](02-终端交互层设计.md) §8）只能秒粒度差分——秒级窗口对小文件（亚秒完成）显示「∞ 或 0」跳变；对大文件首秒无读数；
2. SSH RTT 测量（连接质量指示）、KEX 耗时、各里程碑性能基准（M1 吞吐 / 延迟测试）只能秒级取整，粒度不够出可信结论；
3. 日志时间戳（tasks tab 环形日志）同秒事件无法排序。

**建议 API**：`timestamp_ms() → int`（毫秒 Unix 时间戳；实现即现有秒级值 ×1000 + `clock_gettime(CLOCK_REALTIME)` / `GetSystemTimeAsFileTime` 的亚秒部分，跨平台零新依赖）。

**短期绕行**（v1 已采用）：速度显示 = 秒粒度差分 + 「窗口内块计数 × 块大小」的瞬时估算（[02](02-终端交互层设计.md) §8 秒粒度快照：速度 = Σ(本秒成功块大小)，首秒以已完成块外推）——UI 显示场景足够；协议路径无毫秒计时需求（超时全部用 `sleep` 周期计数或事件 `timeout(ms)` 块实现）；性能基准（M1）用「总字节 / 总秒数」的均值形态规避峰值测量。

**绕行验收**：files tab 大文件传输（>100MB）全程速度显示连续无跳变（相邻秒差 <50%）、小文件（<1MB）不显示「∞」；M1 吞吐基准以总时长均值报告（不引入亚秒采样），结论与 `scp` 基线对比误差 <10%。

## 4. emit 跨线程参数传递语义未定义（P0 · 语言核心）

> **✅ 残余面关闭 @ 2026-10-30**（Tabby 侧复核）：语义已**完整**定义，不存在「未定义」部分——标量与 string **按值拷贝**（`_async_task.args` 为 owned `TbStr`），集合（list/dict/stream）**共享引用**、事件任务从 emit 起持有到任务结束（`collections.md`）；`MAX_ASYNC_ARGS`=32 是实现上限而非缺口。「官方改为深拷贝」的建议**不采纳**：深拷贝让热路径每次复制整个 dict，且打破「共享 dict 当任务表」这一现行模式。本项目的 mutex 纪律就是共享引用语义下的正确模型，保留。§21 上报队列中本条残余已移除。以下横幅与原文保留作决策历史。
>
> **⚠ 部分解决 @ 2026-10-08**：①语义已文档化——`builtins/collections.md` 明确 emit/await 集合实参为**共享同一集合（不复制）、事件任务从 emit 起持有引用至任务结束**（本条建议 API 的「最低限度文档明确」路径已落地）；②WebMaster 观测到的「传 dict 引用后接收线程读到损坏数据」的真实成因（集合实参被提前释放、槽位被下一个新建集合复用）已于 2026-10-08 **修复**。**绕行放宽**：所有权 / 生命周期不再是猜测——[00](00-总览与架构.md) §4.2 铁律 2、[01](01-SSH协议层设计.md) §1.2 的「int id + 共享 dict + mutex」三件套中，「为规避引用损坏而强制间接层」的理由消失；但**共享引用（非深拷贝）下跨线程并发变异仍需 mutex**（GIL 不保证复合操作原子），故纪律保留其并发安全部分、去掉「防损坏」部分。以下为原始记录。

**现状与证据**：`events/emit.md` 只定义「emit / await 调用最多传 32 个参数（`MAX_ASYNC_ARGS`）」——**未定义参数跨线程传递的所有权 / 拷贝语义**（深拷贝？引用共享？引用计数如何在 GIL 切换点同步？）。项目群实证（WebMaster 的 `ws.tb`）：emit 传递 `dict` 引用后，接收线程读到的数据损坏（推测为跨线程共享容器在 GIL 切换点上的变异竞态）。官方文档对「什么类型可以安全地作为 emit 参数」没有任何声明。

**对 myssh 的影响**：并发线程间传复杂数据被迫绕经「int id 句柄 + 共享 dict + mutex」三件套（[00](00-总览与架构.md) §4 并发纪律第 2 条「emit 只传 int」）：

```tabby
// 每次线程间 payload 传递的三步形态（示意）
mutex_lock(MX_TASKS)
var int id = next_task_id()               // 1. 分配句柄
dict_put(TASKS, id, payload)              // 2. payload 入共享 dict
mutex_unlock(MX_TASKS)
emit worker_step(id)                      // 3. 只传 int id
// worker 侧：mutex 内 dict_get(TASKS, id) 取回 → 处理 → dict_remove
```

每次传递多一次共享字典写读与加锁；代码形态僵化（注册 / 取回 / 清理三步不能少一步，泄漏即垃圾堆积）。这是本项目**全部**线程间通信的强制模式（23 个模块处处可见）。

**建议 API**：不需要新函数——需要**语义澄清或实现修复**：官方明确「emit / await 参数按值深拷贝」并实现之（在 emit 点一次性深拷贝，语义最安全、无跨线程共享）；或最低限度在文档明确「复合类型（list / dict / stream）不得作为 emit 参数跨线程传递，仅标量与 string 安全」。两者都能让并发代码摆脱猜测——前者顺带解锁「emit 直接传任务上下文」的简洁写法。

**短期绕行**（v1 已采用，全局纪律）：emit / await 只传 int id（任务句柄、socket id、seq 号）；payload 一律经模块级共享 dict 传递并持 mutex 访问；event 的 `succeed` / `fail` 结果值同样只传小值（string / int）。该模式已在 WebMaster 服务端长稳运行，其正确性有实证。

**绕行验收**：M0 起全部模块遵守纪律（代码评审项：grep 检查 emit/await 调用点实参仅为 int / string 字面量或变量）；M2 压力测试（SFTP 满速传输 + 多任务并发）72 小时无共享状态损坏告警——若出现，第一排查方向即本纪律的违规点。

## 5. 加密原语：AES-GCM/CTR / ECDH / ECDSA / RSA-SHA2 / X25519 / Ed25519 / CSPRNG / SHA-512（P0 · 内置库 · 短期 extern 直调系统库、长期建议内置）

> **✅ 已解决（含 RSA）@ 2026-10-31 晚**：`rsa_sign(key, msg, hash)` / `rsa_verify(key, msg, sig, hash)`（RSASSA-PKCS1-v1_5，`hash` 取 `sha256` / `sha512` / `sha1`，即 `rsa-sha2-256` / `rsa-sha2-512` / `ssh-rsa`）与 `rsa_import_pkcs8`（PEM/DER → `{n, e, d, p, q}`）已内置：32 位 limb Montgomery 大数，模数 512–8192 位，签名与 Python `cryptography` 逐字节相等。密钥是 `{n, e[, d]}` 的 dict，SSH wire 上的 mpint 直接可用（前导零可带）。至此第 5 条**全部**算法内置，crypto_shim 可整体退役。
>
> **✅ 基本解决 @ 2026-10-31**：Tabby 内置（纯 C，三平台一致）新增 `aes_256_gcm_encrypt/decrypt`、AES-CTR 双形态（`aes_ctr_crypt` 一次性；`aes_ctr_new` / `aes_ctr_update` / `aes_ctr_close` 流式，计数器与块内偏移跨包延续——正是 `aes256-ctr` 需要的）、`x25519_keygen` / `x25519_ecdh`、`ed25519_keygen` / `ed25519_sign` / `ed25519_verify`（接受 openssh-key-v1 的 64 字节私钥形态，拒绝 `S ≥ L`）、`sha512` / `hmac_sha512(_bytes)`、`hmac_sha1(_bytes)`。`crypto.md` 新增「SSH 2.0 传输层需要的算法与对应内置」对照表。**仍缺且短期不做的只有 RSA-SHA2**（需通用大数，Tabby 侧列为第三批）。**绕行退役**：crypto_shim 的 12 个 extern 函数中 11 个可删，只剩 RSA；若 v1 不提议 `rsa-sha2-*`（OpenSSH ≥ 6.5 的服务器都有 ed25519 或 ecdsa 主机密钥），crypto_shim 可整体退役、myssh 变成零 extern。Windows 上 X25519 / Ed25519 不再受 CNG 版本限制，[00](00-总览与架构.md) §6.2 的平台分列提议集可以合并。以下为原始记录。
>
> **⚠ 部分解决 @ 2026-09-19 / 2026-10-04**：内置新增纯 C（无 OpenSSL/CNG 依赖、跨平台一致、含未来 macOS）的 `crypto_random_bytes`（CSPRNG）、`ec_p256_keygen` / `ec_p256_ecdh`（ECDH-P256）、`ec_p256_sign` / `ec_p256_verify`（ECDSA-P256）、`aes_128_gcm_*`、`hkdf_sha256`。**crypto_shim 收窄**（[04](04-插件规格.md) §2.2，**17→12 函数**）：CSPRNG、ECDH-P256（keygen + shared）、**ECDSA-P256（sign + verify）** 改走内置——`ecdh-sha2-nistp256` 的 KEX 与 `ecdsa-sha2-nistp256` 主机密钥验签 / 用户密钥签名由此跨平台内置化。**ECDSA-P256 内置与 SSH 语义一致**（更正前版误判）：RFC 5656 §6.2.1 规定 P-256 的 ECDSA 消息哈希为 SHA-256、§4 对交换哈希 H 签名——即 `ECDSA(SHA-256(H))`；内置 `ec_p256_sign/verify` 正是 ES256（`SHA-256(data)` + ECDSA），对同一 H 产出同一签名；且二者均输出 raw 64B `r‖s`（crypto_shim 原契约亦为定长 64B，仅 Linux 分支内部做 DER↔r‖s），SSH wire 的 mpint r/s ↔ 64B 转换由 `wire_*_mpint32` 特化承担（[01](01-SSH协议层设计.md) §2.3）。**仍缺（crypto_shim extern 保留 12 函数）**：AES-256-GCM（内置仅 AES-**128**-GCM，密钥长度不符 ssh 的 aes256-gcm@openssh.com）、AES-256-CTR、SHA-512/HMAC-SHA-512、X25519、Ed25519、RSA-SHA2-256（另 `crypto_capabilities` 能力探测仍需）。以下为原始记录。

**现状与证据**：`builtins/crypto.md` 内置仅有 MD5 / SHA-1 / SHA-256 / HMAC-SHA256 / PBKDF2 / Base64 / Base32 / SCRAM。对 Tabby 源码仓库做 AES、ChaCha20、X25519、Ed25519、RSA、ECDH、ECDSA、CSPRNG、SHA-512 关键字搜索为**源码级 0 命中**（[00](00-总览与架构.md) §3 可行性矩阵逐行结论）。SSH 2.0 传输层的硬需求与缺口对照：

| SSH 需求 | 内置现状 |
|---|---|
| AEAD 按包加密（`aes256-gcm@openssh.com` / `aes256-ctr` + etm MAC） | 无 AES |
| KEX `ecdh-sha2-nistp256` / `curve25519-sha256`（ECDH P-256 / X25519 标量乘） | 无 ECDH、无 X25519 |
| 主机密钥 / 用户密钥 `ecdsa-sha2-nistp256` 验签、`ssh-ed25519` 验签、`rsa-sha2-256` 签名 | 无 ECDSA、无 Ed25519、无 RSA |
| 密钥与 nonce 生成 | 无 CSPRNG（内置随机仅限哈希种子级） |
| exchange hash / 推导（SHA-256） | **有**（`sha256_bytes` / `hmac_sha256_bytes`，内置直用不经适配层，[01](01-SSH协议层设计.md) §3.2） |
| openssh-key-v1 加密私钥（bcrypt_pbkdf + aes256-ctr） | 无 bcrypt_pbkdf、无 Blowfish（v1 明确不支持有口令私钥，[01](01-SSH协议层设计.md) §8.2、[04](04-插件规格.md) §5.3） |

纯 .tb 自解 AES 实测推算约 10–25 KB/s（解释器 ~1µs/语句、逐字节循环 ~7 语句/字节）——比 SFTP 目标吞吐（≥2 MB/s）低两个数量级，数学上不可行。

**对 myssh 的影响**：无此缺口解法即无 SSH 客户端。这是 `crypto_shim.tb` 适配层存在的根本理由之一（另一个是第 9 条的 `term_io.tb`）。

**建议 API**（长期，官方收编后可平移自适配层函数表）：`crypto_capabilities()`、`crypto_random(n)`、`sha512(data)`、`hmac_sha512(key, data)`、`ecdh_p256_keypair()`、`ecdh_p256_shared(priv, peer)`、`ecdsa_p256_sign(d, msg)`、`ecdsa_p256_verify(pub, msg, sig)`、`rsa_sha256_sign(...)`、`rsa_sha256_verify(...)`、`x25519_pubkey(priv)`、`x25519_shared(priv, peer)`、`ed25519_sign(seed, msg)`、`ed25519_verify(pub, msg, sig)`、`aes256gcm_encrypt(key, iv, aad, pt)`、`aes256gcm_decrypt(...)`、`aes256_ctr_crypt(key, iv, data)`——与 [04](04-插件规格.md) §2.2 的 crypto_shim 函数表（17 函数）逐一对应，该表已按双平台系统加密库的 API 面收敛（平台无某算法时入口仍存在、返回空串 + `unsupported`），可直接作为内置化规格；内置化后 X25519 / Ed25519 在 Windows 侧亦可用（当前 X25519 因 CNG 自 Win10 1607 起可用但 Win7/8 无、v1 为跨版本一致性仅 Linux 提议，Ed25519 则 CNG 全线无——均仅 Linux 提议，[00](00-总览与架构.md) §6.2）。

**短期绕行**（v1 已采用，2026-08 决策变更后口径）：**extern 直调系统加密库**——`crypto_shim.tb` 纯 .tb 编排层（extern 声明块 + mem_* 内存桥 + base64 出入桥 + `get_os()` 平台分支），零 C 代码、零二进制分发：

| 平台 | 系统库 | 备注 |
|---|---|---|
| Windows x64 | CNG（`bcrypt.dll` + `crypt32.dll`，extern 声明时自动 `LoadLibraryA`） | 系统必带；无 Ed25519——X25519 自 Win10 1607 起可用（`BCRYPT_ECC_CURVE_25519`）但 Win7/8 无，v1 为跨版本一致性仅 Linux 提议（[00](00-总览与架构.md) §6.2） |
| Linux x86-64 | 系统 OpenSSL libcrypto（SONAME 候选 `libcrypto.so.3` / `libcrypto.so.1.1` / `libcrypto.so`，自动 `dlopen` 按序探测，[04](04-插件规格.md) §2.5 / 第 19 条） | EVP 稳定 API，兼容 1.1.1 与 3.x |

（macOS：extern 尚不支持——见第 12 条；v1 平台范围即 Windows x64 + Linux x86-64。）

二进制（密钥 / 密文 / 哈希 / 签名，可含 NUL）**双向均经 base64 桥**过桥：进方向——内置 `base64_encode`（NUL 安全）→ base64 文本（无 NUL，strlen 语义安全）→ `mem_write_string` → 原生侧 base64 解码进目标缓冲区（Windows `CryptStringToBinaryA` / Linux `EVP_DecodeBlock`）；出方向——系统库 base64 编码（`CryptBinaryToStringA` / `EVP_EncodeBlock`）→ `mem_read_string` 读回（单次读回二进制 ≤ 49151B，超出分块）→ 内置 `base64_decode` 还原——进 / 出方向桥的完整设计与开销量化见 [04](04-插件规格.md) §1.2 / §5.1（小尺寸定长值如 32B 密钥走 `mem_write_int32` 分块通道避免 base64 开销，[04](04-插件规格.md) §2.3）。适配层只用稳定 API、每次调用无跨调用状态（句柄生命周期一次调用内闭合，[04](04-插件规格.md) §2.3）。**长期建议官方内置统一 crypto 面**——届时所有 Tabby 项目（不只是 myssh）获得跨平台一致的加密面，myssh 零改动切换。

**绕行验收**：M0 全量过官方向量——NIST SP 800-56A（ECDH-P256）、NIST CAVP（ECDSA）、RFC 8017 / RFC 8332（RSA-SHA2-256）、RFC 8032（Ed25519，仅 Linux）、RFC 7748（X25519，仅 Linux）、NIST GCM/CTR 向量、FIPS 180-4 / RFC 4231（SHA-512 / HMAC-SHA-512）（[04](04-插件规格.md) §2.8 向量表）；M1 与真实 OpenSSH（本机 9.5p1 + WSL sshd）完成两后端互通（gcm / ctr×etm），Windows 腿与 WSL 腿分别覆盖（平台算法差异经协商层消化，[01](01-SSH协议层设计.md) §3.1）。向量全绿 + 互通成功 = 绕行成立。

## 6. 用户自定义类型（struct）缺失（P2 · 语言核心）

> **⛔ 不做 @ 2026-10-31**（Tabby 侧决定）：不引入 struct / class 语法，**直接用 dict**。理由：① 本条列出的三个痛点里，「字段表靠注释维护」与「跨模块结构依赖隐式」靠工厂函数（`channel_new(id) → dict`，统一初始化全部键、零值显式填充）就已解决——工厂函数所在的模块就是字段表，所有键名拼写收敛在一处；② 「键名 typo 编译期不查」在 Tabby 的宽松错误模型下代价可控：读到 `notfound` 只能进 `var any`，赋给具体类型当场抛可捕获类型错误（约定 2），所以 typo 不会静默传播数层——它在第一次把值接进 `var int` / `var string` 时就炸；③ struct 要动词法、类型检查、`type_of`、集合存储与序列化五处核心，受众只有「大型协议实现」，而 Tabby 的定位是脚本与胶水语言。**建议写法**：每种记录一个工厂函数 + 若干读写函数放同一模块，外部只调函数不直接 `dict_get` 裸键；需要结构校验时在工厂里 `dict_has` 逐键断言。本项目 v1 的「短期绕行」即为正式方案，不再上报。以下为原始记录。

**现状与证据**：`language/types.md` 与 `builtins/types.md`——Tabby 值类型为 int / string / list / dict / stream / any（及 notfound / timeout / expired 等特殊类型），**无 struct / class 定义语法**；复合状态建模只有 dict 一途（`type_of` 对 dict 不区分「结构」）。

**对 myssh 的影响**：协议层 23 个模块中大量「记录型」状态全部用模块级 dict + 约定键名模拟：

- channel 状态（id / 远端 window / 类型 / 绑定 socket）——[01](01-SSH协议层设计.md) §10；
- 方向加密状态 `C2S` / `S2C`（backend / key / iv / counter / seq）——[01](01-SSH协议层设计.md) §3.5；
- 任务注册表条目（tasks tab）——[02](02-终端交互层设计.md) §9.1；
- 转发连接映射、agent 帧分片缓冲、视图模型……

键名 typo 编译期不查（运行时静默读出 notfound，错误向下游传播数层才暴露）；「字段表」只能靠注释维护；跨模块传 dict 时接收方对结构的依赖完全隐式（改动发送方键名，接收方无编译期报警）。

**建议 API**：`type ChannelState { id : int, remote_window : int, backend : string, ... }` + `ChannelState.new(...)` 构造与 `.` 字段访问（编译期字段存在性检查）。可与现有 dict 语义并存——struct 即「编译期冻结键集的 dict」，序列化 / 迭代行为与 dict 一致，迁移成本为零。

**短期绕行**（v1 已采用）：每个「类型」配一个集中式工厂函数（如 `channel_new(id) → dict` 统一初始化全部键名，零值显式填充——notfound 即未初始化的信号）；所有键名读写的拼写收敛在单一模块内（跨模块传递时字段表写入文档注释）；本文档集各模块状态小节（[01](01-SSH协议层设计.md) §3.5 等）即是字段表的替代物。

## 7. RSA / ECDSA / DH-group14 / hmac-sha1 老算法（P2 · 内置库 + bigint · v1 明确不做）

> **✅ hmac-sha1 子项已解决 @ 2026-12-04（VM 修复，实测复核）**：Tabby VM 已修复 `hmac_sha1` / `hmac_sha1_bytes` 实算 HMAC-SHA-512 的缺陷——
> RFC 2202 case 1–4 向量全过、hex API 恢复 40 字符（`testcase/probe.tb` 与 `ssh_crypto.crypto_probe` 均按向量验值，防回归）。
> myssh 对应 workaround 已移除：① MAC 提议恢复 `hmac-sha1-etm@openssh.com` / `hmac-sha1`（置 sha2-256 系之后，KDF E/F 密钥随之取 20B，
> seal/open/whole_packet_len 改按方向状态 `mac_len` 变长分帧）；② hashed known_hosts `|1|salt|hash` 行恢复正常匹配
> （`ssh_keys.keys_hashed_host_match`，含 `@revoked` / 非 22 端口形态；写入侧仍为明文 + TOFU）。
> 互通验收：本地 paramiko 服务端强制 `aes256-ctr + hmac-sha1`（非 etm）KEX + password 认证全链路通过；
> sha1-etm 路径由单测往返覆盖（paramiko 无 sha1-etm 服务端能力）。兼容下限由 OpenSSH 5.9 放宽至 5.7/5.8（ecdh-sha2-nistp256 + hmac-sha1 组合可协商）。
> **DH-group14 / nistp384/521 仍无**，本条整体维持部分解决。下方原横幅与四段式保留作历史记录。
>
> **❌ 前提推翻 @ 2026-10-31（实测复核）【hmac_sha1 缺陷已于 2026-12-04 由 VM 侧修复，本横幅保留作历史】**：下方「部分解决」横幅声称 `hmac_sha1` 已内置且 RFC 2202 向量全过——**经实测证伪**。在 Tabby v1.0.0 VM 上，`hmac_sha1(key, msg)` 返回 **128 个 hex 字符**、`hmac_sha1_bytes(key, msg)` 返回 **64 字节**（均为 SHA-512 摘要尺寸，而非 SHA-1 的 40 hex / 20 字节）；RFC 2202 case 1（key=20×0x0b, data=`Hi There`）期望 `b617318655057264e28bc0b6fb378c8ef146be00`，实测返回 SHA-512 尺寸值且不匹配——**内置 `hmac_sha1` 实为 HMAC-SHA-512，系 VM 缺陷**。
>
> **设计后果**：① MAC 提议**禁用 `hmac-sha1`**（仅用 `hmac-sha2-256`，[01](01-SSH协议层设计.md) §3.1）；② OpenSSH **hashed known_hosts（`|1|salt|hash`，需真 HMAC-SHA1）不支持**，myssh 存**明文主机名 + TOFU**，读到 `|1|` 行跳过并警告一次（[01](01-SSH协议层设计.md) §8.3、[00](00-总览与架构.md) R6/D10）。RSA-SHA2 / DH-group14 / 其它曲线结论不变（RSA-SHA2 已内置，DH/p384/p521 仍无）。下方原横幅与四段式保留作历史记录。
>
> **⚠ 部分解决 @ 2026-10-31【已被上方实测复核推翻，`hmac_sha1` 结论作废，保留作历史】**：`hmac_sha1(key, msg) → hex` / `hmac_sha1_bytes(key, msg) → stream` 已内置（`builtins/crypto.md`，输入收 string / stream / byte list，~~RFC 2202 向量全过~~ **实测为 HMAC-SHA-512，不过**）。~~hashed known_hosts 行（`|1|salt|hash`）可以直接匹配：`base64_encode(hmac_sha1_bytes(base64_decode(salt), host)) == hash`，[01](01-SSH协议层设计.md) §8.3 的「跳过并警告」可改为正常解析。~~ RSA / DH-group14 / 其它曲线仍无，v1 裁剪不变。
>
> **ℹ 影响面修正 @ 2026-10-30**（Tabby 侧复核）：`hmac_sha1` 子项不属于「老服务器」范畴——Debian / Ubuntu 发行的 `ssh_config` 默认 `HashKnownHosts yes`，这些系统上用户现有的 `~/.ssh/known_hosts` **多数是 `|1|` 哈希行**；myssh 读取用户 known_hosts 时「跳过并警告」会命中主流客户端环境。Tabby 侧 `sha1.c` 已在，加 HMAC 包装是小时级工作，建议该子项单独按 P1 上报；DH-group14 / RSA 需通用大数（`p256.c` 是定宽 8×32 limb，不可复用），维持 P2。原文保留。

**现状与证据**：三重前置缺失——

1. 内置无 `hmac_sha1`（`builtins/crypto.md` 仅 HMAC-SHA256）；
2. DH-group14 需要通用 bigint（任意精度模幂），Tabby `int` 为固定宽度、无大整数类型；mpint 编解码仅覆盖 32 字节定长场景（x25519 公钥 / SHA 系哈希，[00](00-总览与架构.md) D9 决策）；
3. v1 白名单外的曲线与哈希（`ecdsa-sha2-nistp384/521`、`rsa-sha2-512`）未纳入 `crypto_shim` 函数面（[04](04-插件规格.md) §2.2——RSA-SHA2-256 / ECDSA-P256 已支持，见第 5 条）。

SSH 老服务器常见配置恰好依赖这些算法：

| 老算法 | 用途 | myssh 缺口归因 |
|---|---|---|
| `ssh-rsa`（RSA-SHA1）/ `rsa-sha2-512` | 主机密钥 / 用户密钥 | SHA-1 面缺口；512 未入函数面 |
| `ecdsa-sha2-nistp384/521` | 主机密钥 / 用户密钥 | 未纳入 crypto_shim 函数面 |
| `diffie-hellman-group14-sha1/256` 等 | KEX | DH 模幂 + bigint |
| `hmac-sha1` / `hmac-sha1-etm@openssh.com` | MAC | hmac_sha1 |
| known_hosts hashed 行（`|1|salt|hmac_sha1`） | 主机指纹哈希化 | hmac_sha1 |

**对 myssh 的影响**：OpenSSH < 5.9（hmac-sha2-256 引入前）或仅启用老算法的 sshd 无法连接（[00](00-总览与架构.md) R2）；known_hosts 中 hashed `|1|` 行只能跳过并警告（[01](01-SSH协议层设计.md) §8.3 降级矩阵）。

**建议 API**：若未来支持，建议同样经 extern 直调系统库路线**增量扩展 crypto_shim 函数面**（系统库全量覆盖：CNG / OpenSSL EVP 的 DH 接口与 ECDSA 其他曲线均为稳定 API）——`dh_group14_shared(priv, peer_pub)`、`hmac_sha1(key, data)`、`ecdsa_p384_*` / `rsa_sha512_*` 为适配层增量函数；bigint 基础设施不建议进语言核心（受众太窄，系统库内部自带）。

**短期绕行**（v1 已采用）：白名单外算法握手失败时输出服务端实际算法清单 + 明确指引（升级 sshd 或换客户端，[00](00-总览与架构.md) §6.4 协商失败报告格式）；hashed known_hosts 行跳过并警告一次。**兼容面声明**（[00](00-总览与架构.md) §6.3）：服务器需支持 `ecdh-sha2-nistp256` + `ecdsa-sha2-nistp256`（或 `rsa-sha2-256`）+（`aes256-gcm@openssh.com` 或 `aes256-ctr` + `hmac-sha2-256-etm@openssh.com`）——OpenSSH ≥ 7.2（2016-02 发布）及之后所有版本满足全部选项，更老版本满足任一组合即可协商连通（ecdh-sha2-nistp256 自 5.7、aes256-gcm 自 6.2、hmac-sha2-256 自 5.9 起——兼容下限取 5.9：5.7/5.8 无 hmac-sha2-256 且无 GCM，MAC 无交集协商必败）；主流发行版 2012 年后的 sshd 同样满足。

**绕行验收**：M1 搭一台仅启用老算法的 WSL sshd（`HostKeyAlgorithms ssh-rsa` + `KexAlgorithms diffie-hellman-group14-sha1`），验证 myssh 报错信息完整列出双方算法清单与指引文案；known_hosts 含 `|1|` 哈希行的加载测试（警告一次、连接不中断）。

## 8. zlib@openssh.com 压缩（P2 · 内置库 · v1 明确不做）

> **✅ 已解决 @ 2026-10-31**：Tabby 新增流式句柄 `deflate_stream_new([level [, format]])` / `deflate_stream_push(h, data [, flush])` / `deflate_stream_close(h)` 与 `inflate_stream_new([format])` / `inflate_stream_push(h, data [, max_size])` / `inflate_stream_close(h)`（`builtins/compression.md`「流式」一节）：一个压缩器贯穿会话，每包 `partial` flush，对端此刻即可解完，后续包利用前面历史——即 RFC 4253 §6.2 的语义；与 Python zlib `Z_PARTIAL_FLUSH` 产物双向互通。`zlib@openssh.com` 的「认证成功后才启用」由协议层在 USERAUTH_SUCCESS 后再开句柄即可。v1 是否提议压缩由项目自行决定，缺口本身已关闭。
>
> **⚠ 部分解决 + 前提修正 @ 2026-10-30**：Tabby 已内置 `zlib_compress` / `zlib_uncompress` / `deflate_*` / `gzip_*` / `crc32`（`builtins/compression.md`，miniz，纯计算不受沙箱门控，输入 string/stream 输出 stream）。**但下方「建议 API」的前提「SSH 压缩按包独立、无跨包字典复用问题」是错的**：RFC 4253 §6.2 规定压缩上下文在密钥交换后初始化、**跨包延续**，每包末尾只做 partial flush（OpenSSH 用 `Z_PARTIAL_FLUSH`）——对端的解压状态依赖之前所有包。一次性的 `zlib_compress` 产出的是带独立头尾的完整流，无法互通。真正需要的是**带句柄的流式 deflate 接口**（如 `deflate_stream_new(level)` / `deflate_stream_push(h, data, flush_mode)` / `inflate_stream_push`），本条缺口以此形态保留，P2 与「v1 协商 `none`」的处置不变。原文保留。

**现状与证据**：内置库（crypto / strings / collections / filesystem 等）无任何 DEFLATE / zlib / gzip 压缩函数；SSH 压缩算法 `zlib@openssh.com`（RFC 4253 §6.2 的延迟压缩语义：认证成功后才启用）无实现路径。

**对 myssh 的影响**：带宽受限链路（调制解调器级 / 计量网络）下吞吐受限；若服务器**强制**要求压缩（`none` 不在其算法表）则握手失败——实际罕见：OpenSSH 客户端默认提议 `none`，服务端默认配置（`Compression delayed` / `yes`）均接受 `none`，强制压缩需管理员显式配置。

**建议 API**：`zlib_compress(data, level) → string`、`zlib_decompress(data) → string`（二进制安全经 string 通道——.tb string 可含任意字节；SSH 压缩按包独立、无跨包字典复用问题，函数式 API 足够）。

**短期绕行**（v1 已采用）：compression 提议恒为 `none`（[01](01-SSH协议层设计.md) §3.1 协商表）；协商到非 none → 失败并明确报错（[01](01-SSH协议层设计.md) §4.6 协商失败报告）。SSH 加密前压缩对已加密流（SFTP 大块、代理流量）收益本就有限（高熵数据不可压缩），v1 裁剪合理。

## 9. 终端控制能力：raw mode / 非阻塞按键 / 尺寸查询 / 原始输出（P0 · 内置库 · 短期 extern 直调系统终端 API、长期建议内置）

> **✅ 已解决 @ 2026-09-18**：Tabby 新增 9 个原始终端 I/O 内置（`builtins/io.md`，SKILL 约定 44）：`term_raw(enable [, capture_signals])` / `term_read_key([ms])` / `term_read_bytes(max [, ms])` / `term_size()` / `term_write(v)` / `term_write_bytes(bytes)` / `term_write_err(v)` / `term_flush()` / `term_is_tty([which])`——覆盖本条建议 API 的五函数契约，且是**原生内置、跨 Win/Linux/macOS 均可用**（不经 extern，故不受第 12 条 macOS extern 缺口阻塞）。**绕行废止**：`term_io.tb` 适配层**退役**（[04](04-插件规格.md) §3 整章废止），L2 改用内置 `term_*`（[02](02-终端交互层设计.md) §2）。函数映射：`term_raw()`→`term_raw(true)`；`term_restore()`→`term_raw(false)`（且正常退出 / `process_exit` / Ctrl+C·SIGTERM / 崩溃四条路径自动还原终端，忘写不留坏终端）；`term_key_poll(ms)`→`term_read_key(ms)`（双平台统一返回 xterm 转义序列，Windows 内部把 INPUT_RECORD 转译；超时 `""`、stdin 结束 `notfound`，须接 `var any`）；`term_size()`→内置 `term_size()`（**签名变化**：返回 dict `{cols, rows}` 而非 list `[cols, rows]`，无 tty 时 `notfound`，调用侧自挑 fallback）；`term_write(data)`→`term_write_bytes(data)`（字节精确、无换行转换，收 stream/string/byte list）。**残留差异**：Backspace 双平台不统一（Windows `\b`(8) / POSIX `\x7f`(127)），[02](02-终端交互层设计.md) §4.2 键表两个都判。以下为原始记录，保留作决策历史。

**现状与证据**：`builtins/io.md`：`print(value)` 输出后**强制换行**（「输出值到 stdout 并换行」）、`input(prompt?)` 从 stdin 读**一行**（行式阻塞）——两者都不具备 TUI 能力。全内置库无：

| TUI 能力 | 内置现状 |
|---|---|
| raw mode 切换（termios / Win32 console 模式） | 无 |
| 非阻塞 / 超时按键读取 | 无 |
| 终端尺寸查询（`ioctl TIOCGWINSZ` / `GetConsoleScreenBufferInfo`） | 无 |
| 按字节原样写出 stdout（无换行、无编码加工） | 无 |

TUI 的一切前提（即时按键、帧重绘、光标控制、ANSI 转义序列输出）在纯内置路径上为零。

**对 myssh 的影响**：无此缺口解法即无 TUI（myssh 的 L2 层整体不存在）。

**建议 API**（长期内置，与适配层 API 同构）：`term_raw() → int`、`term_restore() → int`、`term_size() → list`（`[cols, rows]`）、`term_key_poll(timeout_ms) → string`、`term_write(bytes) → int`——五函数与 [04](04-插件规格.md) §3.1 的 term_io 函数表一一对应（该表已含 Windows 输入统一转译为 xterm 语义、编码中立 + `SetConsoleOutputCP` 切换、restore 幂等等设计，[04](04-插件规格.md) §3.3），官方收编时可直接平移。

**短期绕行**（v1 已采用）：`term_io.tb` extern 直调系统终端 API（[04](04-插件规格.md) §3——Windows kernel32.dll Console API / Linux libc.so.6 termios，纯 .tb 编排零 C 代码）；extern 加载系统库失败的处置：**拒绝启动**并报错指引（kernel32 / libc 为 OS 必带，加载失败仅理论可能；无终端能力时 TUI 不可用，宁可明确失败也不半瘫运行——降级矩阵见 [02](02-终端交互层设计.md) §12）。

**绕行验收**：M0 冒烟覆盖双平台的 raw 进出（V6 / V7：按键回显无行缓冲、恢复后属性逐位比对；`term_size` 与真实终端一致，V8）、Ctrl+C / 方向键 / F 键等转义序列解码（[02](02-终端交互层设计.md) §4.2 键名规范表逐项）、restore 幂等（异常退出后终端不残留 raw 状态——`reset` 命令免调用）；M1 Windows 腿实测 vt100 输入转译（[04](04-插件规格.md) §3.3 转译表）。

## 10. emit 并发线程上限 16（`MAX_ASYNC_THREADS`）（P1 · VM）

> **✅ 已解决**：`builtins/threading.md` 限制表——最大同时存活 emit 任务由 16 升至 **1024**（`MAX_ASYNC_THREADS` 默认值），且 `vm --max-events <n>`（1..65535）运行时可调；到顶行为已文档化——**事件排进协作队列 + stderr 限流告警**（不静默丢弃）。**绕行放宽**：[01](01-SSH协议层设计.md) §14.4 线程预算表不再被 16 上限硬卡（稳态 2–4 emit 槽，峰值余量充裕）；原风险场景（SFTP 4 并发 + `tcp_connect` 长阻塞占槽 + 多转发瞬时峰值三者叠加打满 16 槽）随上限提升与第 14 条 `timeout_ms` 消解；「短命任务队列化」纪律可保留为背压手段，但已非上限所迫。以下为原始记录。

**现状与证据**：`builtins/threading.md` 限制表：「最大并发 emit 线程 16（`MAX_ASYNC_THREADS`）」「最大同时存在互斥锁 64」。**达到上限后再 emit 的行为（排队？报错？静默丢弃？）未文档化**；也没有运行时查询当前池占用的 API。

**对 myssh 的影响**：myssh 常驻执行体预算（[01](01-SSH协议层设计.md) §14.4）：

| 执行体 | 占用 |
|---|---|
| SSH 读泵（常驻 emit） | 1 |
| 转发合并读泵（常驻 emit，有转发时） | 1 |
| 主循环（主线程，非 emit） | 0（不占池） |
| 连接建立任务（短命，见第 14 条） | ≤1 |
| SFTP 并行下载 worker（短命） | ≤4（v1 上限） |

稳态约 2–4 个 emit 槽。风险场景：①多文件并行 SFTP；②`tcp_connect` 长阻塞占槽（第 14 条联动——Windows 默认 ~21s、Linux ~127s 的 SYN 重试期全程占槽）；③快速开启多个转发连接的瞬时初始化峰值。三者叠加可能瞬时打满 16 槽——而「打满后新 emit 的行为未知」使故障形态不可预测。

**建议 API**：①上限提高（64 / 128——emit 线程多为 IO 等待载体，真实调度成本远低于 OS 线程）；②至少文档化「池满时 emit 的行为」；③提供 `emit_pool_used() → int` 查询，便于运行时自检与背压决策（myssh 可在 UI 状态栏显示并限制用户开新任务）。

**短期绕行**（v1 已采用）：①线程预算表硬约束（[01](01-SSH协议层设计.md) §14.4：SFTP 并发上限 4、短命任务总量上限）；②短命任务队列化——共享 dict 任务队列 + 常驻 worker 消费，把「并发数」从线程数解耦为队列长度（排队不失败，只是延迟）；③`tcp_connect` 计时放弃（第 14 条绕行）避免长占槽。

**绕行验收**：M2 压力测试同时满载（SFTP 4 并发 + 多转发 + agent 同步任务）运行 1 小时，观测无任务饥饿（队列积压告警不触发）、无「池满」类异常行为；若 VM 对池满的行为未定义且实测出现静默丢弃，则在 worker 侧加自计数保险丝（发射前检查在途任务数 < 预算）。

## 11. mem_* 读写语义与大块上限行为未文档化（P0 · 工具链）

> **✅ 已解决 @ 2026-10-31**：新增 **`mem_write_bytes(ptr, offset, data) → int`**（data 为 string / stream / byte list，按携带长度写、不补 NUL）与 **`mem_read_bytes(ptr, offset, len) → stream`**（原样读 len 字节，无 NUL 截止、无 64KB 钳制，上限 1GB；`ptr` 为 0 / `len` 为负 / 超上限抛可捕获错误）。`mem_write_string` / `mem_read_string` 保持 C 字符串语义并已文档化。**绕行退役**：[04](04-插件规格.md) §1.2 / §2.4 的 base64 双向出入桥、49151B 分块上限、`mem_write_int32` 分块通道都不再需要——进方向改 extern `stream` 参数（第 16 条）或 `mem_write_bytes`，出方向原生侧写 `mem_alloc` 缓冲后 `mem_read_bytes` 读回。V9 验证点改为验证新函数的 NUL 密集往返。
>
> **⚠ 部分解决 @ 2026-10-30**：「语义澄清」一半已落地——`builtins/memory.md` 新增「文本语义」节，明确两个函数是 **C 字符串接口**，并写明二进制过桥写法。复核同时发现一个**原文低估**的事实：`mem_read_string` 不只是 65535 钳制，它把字节拷进缓冲后再按 `strlen` 取值（`builtin_mem.c` L186），**结果在首个 NUL 处截止**——含 NUL 的二进制**读侧也完全读不回来**，不只是写侧。本项目 base64 出方向桥（系统库先编成 base64 文本再读回）因此不是「优化」而是**唯一可行路径**，V9 验证点与 49151B 分块上限不变。「提升上限 / 超限返回错误码」与新增二进制读写函数（`mem_write_bytes` / `mem_read_bytes → stream`，Tabby 侧评估为低成本）仍待官方，与第 17 条合并上报。原文保留。

**现状与证据**：`builtins/memory.md` 定义 mem 桥四函数（`mem_alloc` / `mem_write_string` / `mem_read_string` / `mem_free`），但**读写语义与大块上限均未文档化**。VM 源码（`D:\GitHub\Tabby\src\common\src\builtin_mem.c` L91–106）核实两个事实：① `mem_write_string(ptr, offset, str)` 按 `strlen(str)+1` 写入——**首个嵌入 NUL 即截断**（strlen 语义，与 Tabby 字符串长度自携带语义矛盾，单独列为第 17 条）；② `mem_read_string` 将 max_len 钳制到 65535（`MARSHAL_BUF_SIZE-1`）——**大块读取静默截断**（无错误码）。旁证：`language/strings.md` 列出「仍受定长缓冲约束（64KB）的路径」包含 `throw` 的错误消息缓冲——VM 内部存在 64KB 定长缓冲的先例，mem 路径的 65535 钳制与之同源。

**对 myssh 的影响**：base64 双向出入桥（[04](04-插件规格.md) §2.4）的每次往返都在该通道上跑——SFTP 流水线（[01](01-SSH协议层设计.md) §12，64×32KB 流水 READ）的每块加解密都要经桥：

```tabby
// SFTP 读块的加解密往返（每块 32KB，热路径）
var string block = sftp_read_chunk(...)               // 密文块
var string plain = crypto_shim.aes256_ctr_crypt(key, iv, block)
    // shim 内部（进方向）：base64_encode(block) → mem_write_string（base64 文本，
    //                      无 NUL——strlen 截断不触发）→ extern 系统调用（原生侧解码）
    //           （出方向）：系统库 base64 编码 → mem_read_string（48KB base64 段，
    //                      < 65535——钳制不触发）→ 内置 base64_decode
```

32KB 块的 base64 文本 43691 字符 < 65535，SFTP 主路径不受影响；但若直接对更大块（> 49151B 二进制，即 > 65535 base64 字符）单次读回，将触发**静默截断**——块校验失败但源数据正确、故障与块大小相关且无错误码，是最难排查的故障形态。这直接威胁 v1 最核心的吞吐路径正确性。

**建议 API**：不需要新函数——需要契约澄清：官方文档明确 `mem_read_string` 的 65535 钳制行为（或提升上限、或超限返回错误码而非静默截断——截断是最恶劣的失败模式）；与第 17 条合并考虑（`mem_write_bytes` 二进制语义写入）。

**短期绕行**（v1 已采用）：分块协议（[04](04-插件规格.md) §2.3 / §2.4）——写入侧大 payload 按 offset 分段多块写入；读回侧单块二进制 ≤ 49151B（floor(65535×3/4)，mem_read_string 65535 钳制的 base64 反推上限）；[04](04-插件规格.md) §4 验证点 V9——NUL 密集样本（全 0x00 缓冲、随机含 NUL）经「`base64_encode` → `mem_write_string` → 原生解码 → 原生编码 → `mem_read_string` → `base64_decode`」全路径往返逐字节比对，并验证 49151B 分块上限与 65535 钳制行为，M0 期间自证无截断与无损坏。

**绕行验收**：即上述 V9 测试本身——全路径往返零失配、分块上限行为符合预期为通过；同时 M1 互通中 SFTP 大文件（>100MB）哈希校验完整，作为真实载荷下的旁证。V9 结果无论通过与否都记录进 [04](04-插件规格.md) §2.8 版本矩阵（每个平台 × 每个系统库版本组合跑一次）。

## 12. extern 的 macOS 支持（P0 · 工具链 · 阻塞（后续）三平台目标）

> **ℹ 缺口收窄 @ 2026-10-30**（Tabby 侧复核）：`extern.c` 的调用路径按 `#ifdef _WIN32` 二分——非 Windows 分支就是 **libffi**（`dlopen` + `ffi_call`），不是 Linux 专属；`socketio.c`（kqueue）、`p256.c`（`arc4random_buf`）、`builtin_mem.c`、`plugin_host.c` 已有 `__APPLE__` 分支，`crypto_random_bytes` / IPC 文档也已列出 macOS 行为。因此 macOS extern 缺的不是代码路线，而是**构建脚本、CI 与在 arm64 上实跑**（第 13 条）；libffi 在 arm64 上处理 AAPCS64，工程量约为「有一台 Mac 的人一天」。一个已知坑：arm64 上 libffi 调**可变参数函数**须走 `ffi_prep_cif_var`，现有代码未区分，`printf` 类 extern 在 macOS arm64 上会出错（`extern.md` 本就声明不支持变参，但 x86-64 上碰巧能用）。P0 定位不变，上报时按「工具链打包缺口」而非「平台能力缺失」描述。原文保留。

**现状与证据**：`modules/extern.md` 明示 extern 仅支持 **Windows x64 与 Linux x86-64**，「其他平台不支持」——macOS 为硬缺口。用户已确认 Tabby 后续将支持 macOS extern（决策记录见 [00](00-总览与架构.md) §10）。

**对 myssh 的影响**：extern 直调系统库路线已转正为正式方案（硬约束 C2/C7——零 C 代码、零插件，[00](00-总览与架构.md) §10 决策变更记录），macOS extern 缺失即**阻塞（后续）三平台目标**：v1 平台范围收窄为 Windows x64 + Linux x86-64（[00](00-总览与架构.md) §1.2 非目标 / §2 硬约束 C3（平台范围）；风险登记 R11），macOS 用户无法使用 myssh。适配层已为扩展预留——`crypto_shim` / `term_io` 的 `get_os()` 分支结构中 macOS 分支为增量（系统 LibreSSL 与 libc 的 extern 声明集增量很小，[04](04-插件规格.md) §5.3）。

> 决策变更记录：设计期本条曾为 P2「已被 C 插件路线取代」——插件 ABI 3 可完整覆盖三平台（含 macOS `.dylib`）。2026-08 用户最终决策反转：**零 C 代码优先于三平台覆盖**，extern + mem_* 桥路线转正，本条随之升级为 P0（阻塞项），完整记录见 [00](00-总览与架构.md) §10。

**建议 API**：官方扩展 extern 至 macOS——`dlsym` 路线与 Linux libffi 同构（工程成本低；声明集已按平台分支结构预留，myssh 届时仅需在两个适配模块增补 macOS 声明集与平台分支）。

**短期绕行**（v1 已采用）：v1 平台范围明确收窄为 Windows x64 + Linux x86-64（[00](00-总览与架构.md) §1.2 非目标 / §2 硬约束 C3（平台范围））；README 与文档全局明示「macOS 待 Tabby extern 支持后加入」；macOS 腿的全部里程碑验证顺延（与第 13 条联动）。

**绕行验收**：①v1 发布物（`myssh.t` 单文件）不含任何平台二进制附件——Windows / Linux 双平台零分发即「绕行成立」的直接证据；②官方 macOS extern 落地后（版本号回填本条），在 macOS 环境复跑 [04](04-插件规格.md) §4 验证点 V1–V11 的 macOS 等价项（LibreSSL / libc 声明集），全绿后开放 macOS 平台支持。

## 13. 工具链 `build_macos.sh` 与 macOS CI（P1 · 工具链 · 与第 12 条联动）

**现状与证据**：Tabby 工具链仓库现有构建脚本仅 `build_all.bat`（Windows MSVC）与 `build_linux.sh`——**无 macOS 对应物**；官方 CI 矩阵无 macOS 腿。工具链自身的 macOS 分发（`vm` 可执行文件等价物）缺失——没有 VM 就无法在 macOS 运行任何 .tb。本项目开发机为 Windows。

**对 myssh 的影响**：零 C 代码后 myssh 自身**无任何构建需求**（v1 发布物 = `myssh.t` 单文件，[04](04-插件规格.md) §1.3——原「本项目自带三平台插件构建脚本」的需求随插件路线归档一并消失）。本条的残余影响全部集中在第 12 条的下游：macOS extern 支持落地后，若无 macOS VM 分发与 CI 腿，myssh 的 macOS 验证与发布（M0 冒烟复跑、M1 互通、M7 发布）仍悬置于「有 Mac 环境」这一外部条件。

**建议 API**（工具链侧）：①仓库新增 `build_macos.sh`（clang 工具链，与 `build_linux.sh` 同构：编译 VM / 工具 → 跑最小冒烟）；②CI 矩阵增加 macOS 腿（arm64 + x64 双架构——macOS 生态 arm64 占比高，不能只验 x64）。

**短期绕行**（v1 已采用）：v1 平台收窄（第 12 条绕行）使本条在 v1 内无直接影响面——myssh 交付物不含平台二进制，双平台验证以 Windows 开发机 + WSL 完成；macOS 里程碑不在 v1 里程碑矩阵内（v1 里程碑矩阵为双平台验收，[00](00-总览与架构.md) §7），macOS 里程碑待第 12 条落地后增补。

**绕行验收**：M7 发布物为 `myssh.t` 单文件（+ manifest），无任何按平台的构建产物需要分发或验证；macOS 腿若 CI 未就绪则显式标注「未执行」（不允许静默缺失——「未执行」与「通过/失败」是三种不同的单元格状态；该状态仅出现于第 12 条落地后增补的 macOS 里程碑，v1 矩阵本身无此单元格）。

## 14. `tcp_connect` 阻塞无超时参数（P1 · 内置库）

> **✅ 已解决 @ 2026-10-08**：`tcp_connect(host, port [, timeout_ms])` 新增可选建连期限（`builtins/networking.md`），到期返回 `-1`，**DNS 解析也在期限内**（`getaddrinfo` 无自身超时，有期限时解析放辅助线程、期限一到即返回 `-1`），期限上限 1 小时，建连阻塞期间**不持解释器锁**（其它 emit 照常跑）——即本条建议 API。**绕行简化**：[01](01-SSH协议层设计.md) §11 连接流程直接带 `timeout_ms`（如 10s），「计时放弃」不再依赖等 OS SYN 重试自然返回（Windows ~21s / Linux ~127s 的最坏阻塞被期限截断）；连接动作仍可放后台 emit 保持 UI 响应，但不再有「无法中断的长阻塞占满 emit 槽」风险（与第 10 条联动消解）。**残留**：无 `tcp_connect_cancel`——用户「立即取消」仍需等 `timeout_ms` 到期，但最坏窗口已被参数收敛到可接受范围。以下为原始记录。

**现状与证据**：`builtins/networking.md`：`tcp_connect(host, port)` 仅两个参数、无超时可选项——对比：`tcp_accept(server_id [, timeout_ms])` 与 `tcp_recv` 均有可选 `timeout_ms`；文档明示「阻塞式 TCP 客户端」「DNS 通过 `getaddrinfo` 解析」（DNS 解析同样无超时控制）。

**对 myssh 的影响**：连接不可达主机或被防火墙静默丢 SYN 时，`tcp_connect` 阻塞时长由 OS TCP SYN 重试策略决定——Windows 默认约 21 秒（3 次重试）、Linux 默认约 127 秒（6 次重试、指数退避）。后果链：

- 若在主循环直接调用 → UI 冻结整个阻塞窗口（用户只能强杀进程）；
- 即使放入后台 emit → 占用一个线程槽（与第 10 条的 16 上限联动）；
- 用户「取消连接」无法真正中断系统调用（.tb 无取消线程的手段）——只能逻辑放弃、等它自然返回。

**建议 API**：`tcp_connect(host, port [, timeout_ms]) → int`——超时返回 `<= 0`（内部用非阻塞 connect + 就绪等待实现，与现有 IOCP / epoll / kqueue 设施同源，无新增依赖）；可选联动 `tcp_connect_cancel(id)`（关闭 socket 使阻塞中的连接立即失败返回）。

**短期绕行**（v1 已采用）：连接动作放入后台 emit 任务（[01](01-SSH协议层设计.md) §11.1 连接流程）：

```tabby
// 主循环侧（示意）：立即显示「连接中」，不冻结 UI
conn_state_set(CONNECTING)
emit do_connect(host, port)        // 只传标量参数（纪律见第 4 条）

// do_connect body：s = tcp_connect(host, port)（可能长阻塞）
//               成功 → 注册 socket / 触发 banner 交换；失败 → conn_state_set(FAILED)
// 主循环侧「取消」：conn_state_set(CANCELLED) —— 逻辑放弃；
//   后台 tcp_connect 最终返回后按状态丢弃结果（不注册、close）
```

每次待完成的连接占用 1 个 emit 槽；v1 单会话串行连接（连接中禁止再发起），无多连接叠加打满线程池的风险。

**绕行验收**：M1 实测连接不可达地址（如 203.0.113.1 非路由 IP）：UI 立即显示「连接中」且可继续操作（tab 切换/退出）；用户选择放弃后 UI 即刻转「已取消」——不等待后台 `tcp_connect` 返回（其结果到达后被静默丢弃并 close）；观测 Windows 腿 ~21s、WSL 腿 ~127s 后 emit 槽回收、任务计数归零。

## 15. 系统加密库能力/版本差异兼容矩阵维护成本（P1 · 生态 · 长期建议内置统一 crypto 面）

> **✅ 基本解决 @ 2026-10-31**：见第 5 条横幅——除 RSA-SHA2 外，SSH 传输层全部算法已是 Tabby 纯 C 内置，OpenSSL 1.1.1/3.x 与 CNG 版本矩阵、`crypto_capabilities()` 运行时探测、[04](04-插件规格.md) §2.8 版本矩阵测试都可以退役；R9 / R12 随之关闭。唯一残留是 RSA：若保留 extern 路线只为 RSA，矩阵只剩「RSA EVP / BCrypt RSA BLOB」一行。
>
> **⚠ 部分解决**：内置纯 C 加密原语（`crypto_random_bytes` / `ec_p256_*` / `aes_128_gcm_*` / `hkdf_sha256`，无 OpenSSL/CNG 依赖、跨平台一致、含未来 macOS）使 CSPRNG、ECDH-P256、ECDSA-P256 脱离系统库版本矩阵——这两类原语的 OpenSSL 1.1.1/3.x 差异、CNG 句柄链版本行为不再是维护面。**矩阵收窄但未消除**：AES-256-GCM/CTR、SHA-512/HMAC-SHA-512、X25519、Ed25519、RSA-SHA2 仍走 crypto_shim extern，系统库版本差异矩阵（[04](04-插件规格.md) §2.8）与运行时能力探测纪律照旧（R9 相应部分收窄）；长期「官方内置统一 crypto 面」（与第 5 条合流）建议不变。以下为原始记录。

**现状与证据**：crypto_shim 适配器策略（[04](04-插件规格.md) §2.1）依赖两个系统库的稳定 API 面，二者的版本差异构成持续矩阵：

| 系统库 | 版本差异点 | 已知影响与对策 |
|---|---|---|
| Linux OpenSSL | 1.1.1 与 3.x 并存（各发行版差异）；3.x 将 Blowfish 移入**默认禁用**的 legacy provider | 适配层只用 EVP 稳定 API 可跨两者（`HMAC()` 一次性函数为唯一例外）；`bcrypt_pbkdf` 无系统等价物 → v1 不支持有口令私钥（[01](01-SSH协议层设计.md) §8.2、[04](04-插件规格.md) §5.3）；无 libcrypto 的极简发行版 → 启动即拒 + 指引（[00](00-总览与架构.md) R12） |
| Windows CNG | 随 Windows 版本演进；GCM 认证结构体、RSA BLOB、ECC 公钥点等句柄链行为需按 Windows 版本实测 | M0 验证点 V2（GCM 结构体拼装）/ V4 / V5 / V10（RSA 私钥 BLOB 拼装）（[04](04-插件规格.md) §4）；结构体偏移常量集中单点定义 + 实测固化（[04](04-插件规格.md) §2.3） |

另外 CNG 无 Ed25519（全线）、X25519 自 Win10 1607 起可用（`BCRYPT_ECC_CURVE_25519`）但 Win7/8 无——v1 为跨版本一致性仅 Linux 提议 `curve25519-sha256` 与 `ssh-ed25519`（[00](00-总览与架构.md) §6.2 平台分列表）；chacha20-poly1305 已整体移出提议面（CNG 无 ChaCha20，且 Linux EVP 的 SSH 变体 tag 布局与标准 RFC 8439 AEAD 不同——跨平台算法面一致性起见统一移除，[00](00-总览与架构.md) R10）。

（macOS LibreSSL 腿随第 12 条顺延：extern 支持落地后并入本矩阵——macOS 12+ 系统 LibreSSL ≥3 有 raw-key EVP。）

**对 myssh 的影响**：这是**长期持续成本**而非一次性工程：新 OpenSSL 大版本、新 Windows 都可能改变能力面或行为细节（如 OpenSSL 4.x 的 provider 策略变化）；[04](04-插件规格.md) §2.8 的版本矩阵测试需随平台演进而持续回归。风险登记为 R9（[00](00-总览与架构.md) §9）。

**建议 API**（生态级）：长期由 Tabby 官方**内置统一 crypto 面**（与第 5 条建议合流，一次解决）——公共域实现（OpenSSH portable 同源），平台差异在 VM 内部抹平，能力面跨平台一致（Windows 也有 X25519 / Ed25519，无需按 CNG 平台差异分列提议面）——所有 Tabby 项目受益，兼容矩阵维护成本收敛到官方一处。

**短期绕行**（v1 已采用）：

1. **运行时能力探测**：`crypto_capabilities()` 返回平台实际支持的算法 token（直接采用 SSH 算法名、真实连通探测，[04](04-插件规格.md) §2.2.1），KEXINIT 提议 = 白名单 ∩ 能力（[01](01-SSH协议层设计.md) §3.1）——CNG 无 Ed25519、X25519 仅 Win10 1607+ 的平台差异在协商层自动消化，而非散落各处的硬编码平台分支；
2. **版本矩阵测试表**（[04](04-插件规格.md) §2.8）纳入 M0 与每次发布的回归项；
3. **加载失败即拒**：无 libcrypto 的极简环境（distroless 容器等）→ `crypto_capabilities()` 返回空列表 → 启动即拒 + 安装指引（[00](00-总览与架构.md) R12）——零 C 代码无从 vendored 回退，拒绝运行优于静默降级。

**绕行验收**：①M0 在 Windows / WSL-Ubuntu 双环境启动时打印能力表，与 [04](04-插件规格.md) §2.2.1 的平台典型输出逐 token 比对（Windows 5 token / Linux 7 token）；②M1 在两环境分别完成后端互通（Windows 走 gcm/ctr；WSL 走 gcm/ctr，且仅 Linux 算法 curve25519 / ed25519 优先协商路径实测生效）——能力差异协商路径（白名单 ∩ CAPS）实测有效；③版本矩阵（[04](04-插件规格.md) §2.8）每次发布全绿。

## 16. extern 支持 byte/stream 参数直传（P1 · 工具链）

> **✅ 已解决 @ 2026-10-31**：extern 新增 **`stream` 参数类型**（`modules/extern.md`）：`extern \`lib\` int f(stream buf, int len)`，实参 string / stream / byte list，原生函数拿到指向其字节的只读指针（含 `\0` 原样），长度另传 `int`；`0` / `null` 传 `NULL`；指针只在调用期间有效。**返回通道按 Tabby 侧意见不另开**：原生侧写入 `mem_alloc` 的 out-buffer，再 `mem_read_bytes` 读回（第 11 / 17 条）。**绕行退役**：crypto_shim 进方向的 `base64_encode → mem_write_string → 原生解码` 三段改为直接传 `stream`；出方向 `原生 base64 编码 → mem_read_string → base64_decode` 三段改为 `mem_read_bytes`。[04](04-插件规格.md) §5.1 量化的每包 0.5–2ms 桥开销随之消失，§5.2 吞吐预估应按 C 级重估。
>
> **ℹ 证据补强 @ 2026-10-30**：Tabby 侧复核发现 `extern.c` 曾有一个 `list` 参数类型分支，**无论实参如何都把 `NULL` 交给原生函数**，且旁边注释声称「二进制可用 byte list 加长度传过去」——与实际行为不符，且 `cl` 对参数类型不做校验，`extern ... (list data, int len)` 能编译通过并在运行期静默传空指针。2026-10-30 起 `cl` 校验 extern 参数/返回类型（只认 int/long/real/string/byte/callback），其它类型报编译错误，VM 删除死分支并加同文守卫。这证实本条「无二进制缓冲区参数语义」的结论，并把失败形态从「静默」改成「响亮」。Tabby 侧对建议 API 的意见：加 `stream` 参数类型（调用期间借用数据指针、长度由调用方另传 `int`）成本低；**返回通道不必新增**——原生侧写入 `mem_alloc` 的 out-buffer，再由第 11 / 17 条的 `mem_read_bytes` 读回即可。原文保留。

**现状与证据**：`modules/extern.md` 定义 extern 参数仅**标量**（int / real / string / byte）+ 指针 + callback，≤16 参数——**无二进制缓冲区参数语义**：string 实参含 NUL 即抛错，二进制无法经 extern 参数通道直接进出；返回值同样仅标量（无二进制返回通道）。

**对 myssh 的影响**：含 NUL 二进制（密钥 / 密文 / 哈希 / 签名）进出系统库被迫走**双向对称的 base64 桥**——进方向「内置 `base64_encode` + `mem_write_string` + 原生侧 base64 解码」、出方向「系统库 base64 编码 + `mem_read_string` + 内置 `base64_decode`」（[04](04-插件规格.md) §1.2）：每字节约 1.33 倍临时扩展 + 约 3 次全量拷贝 + extern 调用固定开销，每 SSH 包**双向各承担一次**（[04](04-插件规格.md) §5.1 量化：32KB 块每包净增 ~0.5–2ms，M0 实测回写；风险登记 [00](00-总览与架构.md) R14）。这是 extern 路线相对 C 级实现的主要吞吐代价来源——**该诉求落地后双向开销同时消除**。这正是本条诉求的价值论证：双向对称的桥开销（尤其进方向——其存在正是 `mem_write_string` strlen 语义所强制，见第 17 条）量化了 extern byte/stream 直传的收益。

**建议 API**：extern 声明支持二进制参数形态（调用点直接绑定 .tb string / stream 的数据区——借用语义、调用期间只读）与二进制返回通道（如 `extern ... → bytes`）——落地后 crypto_shim 的按包加密调用可省去双向 base64 编解码段与拷贝，吞吐预估回到与 C 级实现同一数量级（[04](04-插件规格.md) §5.2 对照）。

**短期绕行**（v1 已采用）：base64 双向出入桥（[04](04-插件规格.md) §1.2 / §2.4）——批量化纪律（一次 extern 调用处理整包 ≤36KB，严禁逐块放大调用次数）+ SFTP 64 路流水线掩盖，吞吐预估 10–20MB/s 量级（[04](04-插件规格.md) §5.2，双向对称桥口径下的保守估计，M0 实测回写），满足 v1 目标（≥2MB/s）约一个数量级。

**绕行验收**：M0 V3（base64 编解码双向字母表往返逐字节比对）与 V9（base64 桥全路径往返：NUL 密集样本 + 49151B 分块上限 + 65535 钳制行为）双绿；M1 SFTP 大文件吞吐实测 ≥10MB/s（千兆局域网）即桥代价可接受，低于预估一个数量级则按 [01](01-SSH协议层设计.md) §15 排查路径分测定位（桥拷贝 / extern 次数 / base64 三项）。

## 17. `mem_write_string` strlen 语义与 Tabby 字符串长度自携带语义矛盾（P1 · 工具链）

> **✅ 已解决 @ 2026-10-31**：`mem_write_bytes(ptr, offset, data)` 已内置（见第 11 条横幅），即本条建议 API 的第二种形式；`mem_write_string` 保留 strlen 语义不改（它服务的是 C struct 里的 `char*` 字段），文档已写明两者分工。
>
> **⚠ 部分解决 @ 2026-10-30**：`builtins/memory.md` 已把 `mem_write_string` 明确为 **C 字符串接口**（按 `strlen` 写到首个 `\0` 为止并补结尾 NUL；原表格「把字符串字节（含 NUL）拷到」指的是尾部 NUL，已改写避免误读），所以「矛盾」在文档层面已消除：它与 Tabby `string` 不是同一语义，是有意的。二进制写入函数（建议 API 的 `mem_write_bytes(ptr, offset, data)`，收 string/stream/byte list、按携带长度写）仍待官方，与第 11 条合并上报。原文保留。

**现状与证据**：Tabby 字符串为长度自携带的二进制安全类型（可含嵌入 NUL，`str_byte_len` 返回真实字节长度，SKILL 约定 12）；但 `builtins/memory.md` 的 `mem_write_string(ptr, offset, str)` 实现为按 `strlen(str)+1` 写入——VM 源码 `D:\GitHub\Tabby\src\common\src\builtin_mem.c` L101 直接以 `strlen(str)` 取长度，**首个嵌入 NUL 即截断**（文档表述「按 str 的字节长度写入」实指拷贝时带上结尾 NUL，并非二进制无损语义）。

**对 myssh 的影响**：二进制数据（密钥 / 密文 / 哈希 / 签名，普遍含 NUL）进方向（.tb → 系统库）被迫绕经 base64 桥——每次传输 1.33 倍扩展 + 多次全量拷贝（[04](04-插件规格.md) §1.2 / §5.1）；与第 16 条（extern byte/stream 直传）叠加构成本项目数据面的全部桥开销。

**建议 API**：`mem_write_string` 改为按 `str_byte_len(str)` 写入（与 Tabby 字符串语义一致）；或新增 `mem_write_bytes(ptr, offset, stream)` 二进制语义写入函数（保留旧函数兼容既有代码）。

**短期绕行**（v1 已采用）：base64 桥（内置 `base64_encode` 编码后写入——base64 文本无 NUL，strlen 语义安全，[04](04-插件规格.md) §1.2）+ 小尺寸定长值走 `mem_write_int32` 分块通道（每次 4 字节整型参数，NUL 安全——32B AES 密钥仅 8 次调用，[04](04-插件规格.md) §2.3）。

**绕行验收**：M0 V9 的 NUL 密集样本全路径往返逐字节零失配（[04](04-插件规格.md) §4）即证明绕行正确；若未来官方修复 strlen 语义，V9 可直接复测验证原生二进制写入路径。

## 18. `bcrypt_pbkdf` / 有口令私钥解密（P2 · 内置库 + extern）

> **✅ 已解决 @ 2026-10-31**：Tabby 内置 `bcrypt_pbkdf(password, salt, rounds, key_len) → stream`（纯 C Blowfish，π 表脚本生成并与 OpenSSH 常量核对，向量来自 Python `bcrypt.kdf`），配合 `aes_ctr_crypt` 与 `ed25519_sign` 即可直接加载 `ssh-keygen -N 口令` 写出的私钥——Tabby 回归 `test_bcrypt` 里就是解一把真实 ssh-keygen 产物并验签。**绕行退役**：[01](01-SSH协议层设计.md) §8.2 的「拒绝加密私钥 + 转换指引」改为正常解密；口令错误表现为两个 `checkint` 不相等。以下为原始记录。

**现状与证据**：openssh-key-v1 加密私钥（cipher≠none）的 KDF 为 `bcrypt_pbkdf`（基于 Blowfish）。两个平台系统加密库均无公开等价物：Windows CNG **无 Blowfish**（BCrypt 算法表无此算法）；Linux OpenSSL 3.x 将 Blowfish 移入**默认禁用的 legacy provider**（需显式加载 provider 且不属于稳定 API 面）；零 C 代码约束下无从 vendored 实现。旁证：`builtins/crypto.md` 内置 PBKDF2 为 HMAC 形态、无 bcrypt_pbkdf 变体。

**对 myssh 的影响**：加密私钥（`ssh-keygen` 默认对新格式 ed25519 密钥即加密存储）无法在 myssh 内解密使用——用户需先 `ssh-keygen -p` 转为无口令形态（[01](01-SSH协议层设计.md) §8.2 的拒绝路径 + 转换指引）。

**建议 API**：官方内置 `bcrypt_pbkdf(password, salt, rounds, keylen)`（OpenSSH portable 同源实现，与内置 PBKDF2 并列）；或 extern 支持可调 OpenSSL legacy provider（显式声明加载，工程成本与维护成本均高，列为次选）。

**短期绕行**（v1 已采用）：拒绝加载加密私钥并输出明确转换指引（`ssh-keygen -p -f <key>` 去口令后可用，[01](01-SSH协议层设计.md) §8.2）；口令认证路径（password）不受影响，作为加密私钥用户的替代通道。

**绕行验收**：M2 加载一个加密 openssh-key-v1 私钥（`ssh-keygen -t ed25519 -N passphrase` 生成）——myssh 报「不支持加密私钥 + 转换指引」且不崩溃；转换后同一私钥加载成功。

## 19. extern 库名别名 / SONAME 解析支持（P1 · 工具链）

> **✅ 已解决 @ 2026-10-31**：extern 库名支持 **`|` 分隔的候选列表**（`modules/extern.md`）：`extern \`libcrypto.so.3|libcrypto.so.1.1|libcrypto.so\` int EVP_...(...)`，首次调用时按序 `dlopen` / `LoadLibraryA`，第一个成功的生效；全部失败时错误信息逐个列出每个候选与各自的原因；`--extern-allow` 白名单按每个候选匹配，加载时只尝试白名单内的候选。即本条建议 API 的第一种形式（候选列表），自动 SONAME 枚举未做（候选列表已覆盖实际需要）。**绕行退役**：[04](04-插件规格.md) §2.5 的三套重复声明与启动探测选路删除，声明块回到一份；V11 改为验证候选列表在三类环境下的选路与报错。以下为原始记录。

**现状与证据**：`modules/extern.md` 的 extern 声明库名为单一名（`extern "name" func "lib.so"` 形态），无候选列表 / 自动 SONAME 解析。Linux 主流发行版运行时库为 SONAME 形态（`libcrypto.so.3` / `libcrypto.so.1.1`），`libcrypto.so` 符号链接随开发包（libssl-dev / openssl-devel）分发——未装开发包的服务器上 `dlopen("libcrypto.so")` 大概率失败（[00](00-总览与架构.md) R12 的首要成因）。

**对 myssh 的影响**：`crypto_shim.tb` 被迫为同一 libcrypto 维护**三套重复 extern 声明**（`libcrypto.so.3` / `libcrypto.so.1.1` / `libcrypto.so`，别名区分），启动时按序探测选路（[04](04-插件规格.md) §2.5）——声明块膨胀 ×3、探测逻辑自维护，且无法覆盖未来新 SONAME（如 `libcrypto.so.4`）需发版跟进。

**建议 API**：extern 声明支持库名候选列表（如 `extern ... from ["libcrypto.so.3", "libcrypto.so.1.1", "libcrypto.so"]`，加载时按序取首个成功者）；或自动 SONAME 解析（按 SONAME 约定枚举系统库目录）。

**短期绕行**（v1 已采用）：三套重复声明 + 运行时按序探测（[04](04-插件规格.md) §2.5）；M0 验证点 V11 验证 extern 对缺失库的失败行为（声明时 / 调用时 / 返回值形态，[04](04-插件规格.md) §4），失败路径与 R12 的错误指引衔接。

**绕行验收**：M0 V11 在（无 libcrypto 的 WSL/distroless 模拟环境 + 有 SONAME 无 .so 链接的环境 + 完整环境）三类环境下验证探测选路与失败报错行为正确；V1（BCryptGenRandom 回环）在 Windows 腿同时验证 crypt32.dll 声明加载。

---

## 20. 本地鼠标事件：`term_read_key` 读不到点击（P1 · 内置库）

> **✅ 已解决 @ 2026-11-03**：Tabby 新增 `term_mouse(mode)`（`builtins/io.md`「鼠标」一节）：`false`/`0` 关，`true`/`1` 点击与滚轮，`2` 加按住拖动，`3` 全部移动。开启后点击以 **xterm SGR 1006** 序列（`\x1b[<Cb;列;行M`，松开 `m`）从 `term_read_key` 整体读出，与 Xshell 这类终端模拟器发给 htop 的字节一样。Windows 侧 VM 现在向控制台请求 `ENABLE_MOUSE_INPUT`、把 `MOUSE_EVENT` 记录翻译成 SGR（坐标相对视口、按格去重、开启期间关掉 QuickEdit 否则点击被控制台拿去选文字）；POSIX 侧向终端写 DECSET `?1000h`/`?1002h`/`?1003h` + `?1006h`。四条退出路径与 `term_raw(false)` 一起还原。

**现状与证据**（实现时反馈，2026-11-03）：`termio.c` 的 `translate_record()` 开头 `if (rec->EventType != KEY_EVENT) return 0;` 丢弃全部 `MOUSE_EVENT`；`termio_raw_enable()` 从不设置 `ENABLE_MOUSE_INPUT`；项目侧 `ansi.tb` 启动时写 `MOUSE_OFF` 且无 `MOUSE_ON`。透传链路本身是鼠标友好的（远端 `\x1b[?1000h` 原样到达本地、本地 raw 字节原样上发），缺的只是 VM 的输入捕获。

**对 myssh 的影响**：htop「点击列名」、vim 鼠标定位等远端 TUI 的鼠标交互全部不可用。

**项目侧要做的**：① 去掉启动时的 `MOUSE_OFF`，或只对框架 tab 关；② 透传 tab 的输出侧解析远端写来的 `\x1b[?1000h` / `?1002h` / `?1003h`（开）与对应 `l`（关），据此调用 `term_mouse(1/2/3)` / `term_mouse(false)`——终端模拟器就是这么做的；③ `term_read_key` 读到以 `\x1b[<` 开头的按键时原样上发远端（现有逃逸前缀状态机不会吞它，它是完整的 CSI）；④ 切回框架 tab 时 `term_mouse(false)`，否则点击会灌进框架的按键处理。

## 21. 收录规则与上报路径

**收录规则**：本清单只收录「v1 已有解法但值得推动官方改进」的事项。已排除项：

1. 纯项目内部设计决策（属 [00](00-总览与架构.md)–[04](04-插件规格.md) 的设计文档职责）；
2. 猜想性缺口——每条的「现状与证据」必须给出可核验出处（文档路径 + 原文引述、常量名、源码文件或项目群实证），无证据不入清单；
3. SSH 协议本身的能力项——第 7 条（老算法）同时是协议裁剪决策与内置缺口，收录时以「内置库 + bigint」为缺口主体、协议裁剪为影响面。

**上报路径**（v1 发布后执行）：将本清单按优先级整理为 Tabby 工具链仓库的 issue 集——

> **队列现状（2026-10-31）**：第 2 / 3 / 9 / 10 / 14 条由官方内置能力解决（2026-10-23 前）；第 4 条残余关闭（emit 参数语义已完整定义，深拷贝不采纳）；**Tabby 侧三批落地**（2026-10-31）关闭第 1 / 5 / 8 / 11 / 15 / 16 / 17 / 18 / 19 条——`tcp_set_option`、`mem_write_bytes` / `mem_read_bytes`、extern `stream` 参数与库名候选列表、`hmac_sha1` / `sha512` / `hmac_sha512`、AES-256-GCM、AES-CTR 双形态、X25519、Ed25519、`bcrypt_pbkdf`、流式 `deflate_stream_*` / `inflate_stream_*`、RSA（`rsa_sign` / `rsa_verify` / `rsa_import_pkcs8`）全部内置，crypto_shim 与 base64 桥整体退役；第 6 条（struct）Tabby 侧决定不做、直接用 dict；第 7 条的 DH-group14 与 nistp384/521（v1 不提议）不上报，**但实测发现内置 `hmac_sha1` / `hmac_sha1_bytes` 实算 HMAC-SHA-512（VM 缺陷），新增一条 bug 上报（见下表）**。Tabby 侧记录见其仓库 `docs/TODO：myssh 缺口清单待办.md` 与 `.claude/skills/tabby/CHANGELOG.md`。下表为**仍需上报**的条目。

| 批次 | 条目 | issue 形态 |
|---|---|---|
| **P1 bug 帖** | 第 7 条（`hmac_sha1` VM 缺陷） | 按「内置函数行为 bug」描述：`hmac_sha1(key, msg)` 返回 128 hex、`hmac_sha1_bytes(key, msg)` 返回 64 字节，均为 SHA-512 摘要尺寸；RFC 2202 case 1（key=20×0x0b, data=`Hi There`，期望 `b617318655057264e28bc0b6fb378c8ef146be00`）不匹配——内置 HMAC-SHA1 包装误绑定了 SHA-512；附 myssh 后果（hmac-sha1 MAC 与 hashed known_hosts 不可用）与复现脚本 |
| **P0 需求帖** | 第 12 条（macOS extern 支持） | 按「工具链打包缺口」描述：`extern.c` 非 Windows 路径已是 libffi、源码已有 `__APPLE__` 分支，缺 `build_macos.sh`、CI 腿与 arm64 实测；附 arm64 变参函数需 `ffi_prep_cif_var` 的提示 |
| 跟踪帖 | 第 13 条（build_macos.sh + macOS CI） | 工具链路线图跟踪，与第 12 条合并处理 |

**与风险登记表的关系**：[00](00-总览与架构.md) §9 的 R2 / R4 / R9 / R11 / R12 分别对应本文第 7 / 10 / 15 / 12 / 19 条的运行期风险面（2026-10 复核后：**R4／第 10 条已随 emit 上限升至 1024 消解**、**R9／第 15 条随内置纯 C 原语部分收窄**，00 §9 相应标注）；R14 / R15（base64 双向出入桥开销、extern 调用约定限制）共同对应第 16 / 17 条（R15 的「无 struct 传值」面另经 [04](04-插件规格.md) §4 V2 失败后果通道上报 struct 支持诉求）。本文新增的是「向官方推动」维度——风险表管「v1 内如何活得下去」，本文管「长期如何活得更好」。两处对同一事项的表述保持口径一致（引用方向：风险表 → 本文条目编号）。

**维护纪律**：①官方工具链每出新版本（语言 / 内置库 / extern 与 mem_* / 构建脚本），对照本文逐条复核「现状与证据」是否被官方解决——已解决的条目在**顶部横幅**标注「已解决 @ <版本>」并保留原文四段式（决策历史不删），同时从本节上报队列**关闭**；②新缺口入清单须走「证据 → 影响 → 建议 → 绕行」四段完整形态，缺证据不入；③「绕行验收」段随对应里程碑（M0–M7）实际执行后回填结果（通过 / 不通过 + 实测数据）。
