# 05 · Tabby 需求说明（残余缺口清单）

> **导读**：本文档汇总 myssh 设计过程中识别出的 Tabby 语言 / 内置库 / 工具链 / extern 与内存桥残余缺口，
> 共 19 条，每条按四段式组织：**现状与证据 → 对 myssh 的影响 → 建议 API → 短期绕行**。
>
> - 「现状与证据」段的每条论断都给出可核验出处（`.claude/skills/tabby/` 文档路径、常量名、
>   Tabby 源码文件或项目群实证），不含猜想性论断；
> - 「建议 API」面向 Tabby 官方工具链（长期方向），**不构成本项目 v1 的实现范围**；
> - 「短期绕行」是 v1 设计已采用的方案，均已在 [00](00-总览与架构.md)–[04](04-插件规格.md) 落地，
>   并标注对应章节；P0 / P1 条目另附**「绕行验收」**段——给出该绕行在 M0–M7 里程碑中的
>   可判定验收手段（绕行不等于免检）。
>
> 相关文档：[00](00-总览与架构.md) §3（可行性矩阵缺口行逐条指向本文）、§9（风险登记表——与本文条目互链，映射见第 20 节）；
> [01](01-SSH协议层设计.md) §3.1（算法协商）、§14.4（线程预算与读泵轮询）；
> [04](04-插件规格.md)（系统库适配层设计）§2.2（crypto_shim 函数表）、§2.8（测试向量与版本矩阵）、§4（M0 extern 验证点 V1–V11）、§5.3（已知限制）。

## 0. 汇总表与收录规则

| # | 主题 | 优先级 | 类别 | v1 处置 |
|---|---|---|---|---|
| 1 | TCP_NODELAY / SO_KEEPALIVE socket 选项 | P0 | 内置库 | SSH 层 keepalive 绕行 |
| 2 | sock_poll 就绪聚合 API | P0 | 内置库 | 10ms 短超时轮询绕行 |
| 3 | 毫秒级时间戳 `timestamp_ms()` | P1 | 内置库 | 秒粒度差分绕行 |
| 4 | emit 跨线程参数传递语义未定义 | P0 | 语言核心 | int id + 共享 dict 纪律 |
| 5 | 加密原语（AES-GCM/CTR / ECDH / ECDSA / RSA-SHA2 / X25519 / Ed25519 / CSPRNG / SHA-512） | P0 | 内置库 | **extern 直调系统加密库（crypto_shim.tb）** |
| 6 | 用户自定义类型（struct）缺失 | P2 | 语言核心 | dict 工厂函数模拟 |
| 7 | RSA/ECDSA/DH-group14/hmac-sha1 老算法 | P2 | 内置库 + bigint | v1 明确不做 |
| 8 | zlib@openssh.com 压缩 | P2 | 内置库 | v1 明确不做（协商 `none`） |
| 9 | 终端控制能力（raw mode/非阻塞按键/尺寸/原始输出） | P0 | 内置库 | **extern 直调系统终端 API（term_io.tb）** |
| 10 | emit 并发线程上限 16（`MAX_ASYNC_THREADS`） | P1 | VM | 线程预算表绕行 |
| 11 | mem_* 读写语义与大块上限行为未文档化（strlen 截断 / 65535 钳制） | P0 | 工具链 | V9 自测 + 分块协议绕行 |
| 12 | extern 的 macOS 支持 | P0 | 工具链 | v1 平台收窄 Win+Linux；本条阻塞（后续）三平台目标 |
| 13 | 工具链 `build_macos.sh` 与 macOS CI | P1 | 工具链 | 与第 12 条联动：VM 分发缺口跟踪 |
| 14 | `tcp_connect` 阻塞无超时参数 | P1 | 内置库 | 后台 emit + 计时放弃 |
| 15 | 系统加密库能力/版本差异兼容矩阵维护成本 | P1 | 生态 | 运行时能力上报 + 长期建议内置统一 crypto 面 |
| 16 | extern 支持 byte/stream 参数直传 | P1 | 工具链 | base64 双向出入桥绕行 |
| 17 | `mem_write_string` strlen 语义与 Tabby 字符串长度自携带语义矛盾 | P1 | 工具链 | base64 桥 + `mem_write_int32` 分块绕行 |
| 18 | `bcrypt_pbkdf` / 有口令私钥解密 | P2 | 内置库 + extern | v1 拒绝加密私钥并输出转换指引 |
| 19 | extern 库名别名 / SONAME 解析支持 | P1 | 工具链 | 三套重复声明 + 运行时探测绕行 |

**优先级定义**：

- **P0**：影响 v1 核心功能或正确性，v1 必须有明确解法（绕行方案）；
- **P1**：影响 v1 非核心体验或开发 / 发布运维，v1 有绕行但代价可感知；
- **P2**：v1 明确不做（范围裁剪），列为长期方向。

**状态标注约定**：已由 extern 直调系统库绕行的条目（第 5、9 条）标注「短期 extern 适配、长期建议内置」——`crypto_shim.tb` / `term_io.tb` 的函数表即建议内置 API 的同构预演，官方收编时可直接平移（第 20 节的上报路径说明如何利用这一点）。

**条目编号是跨文档锚点**：[00](00-总览与架构.md) §3 缺口矩阵、§9 风险表，[01](01-SSH协议层设计.md) §3.1/§8.3/§10/§14.4，[04](04-插件规格.md) §1.1/§5.3 均以「第 N 条」或条目主题（「macOS extern 支持条目」「extern 直传条目」）引用本文；调整条目主题时必须全库同步。

**证据出处速查表**（「现状与证据」段引用的全部外部出处，核验时按下表定位）：

| 出处 | 被引用条目 | 核验要点 |
|---|---|---|
| `.claude/skills/tabby/builtins/networking.md` | 1 / 2 / 14 | TCP API 表无选项接口；IOCP/epoll/kqueue 内部通知；`tcp_connect` 无 timeout |
| `.claude/skills/tabby/builtins/time.md` | 3 | `timestamp()` 秒级、「不提供毫秒/微秒精度」原文 |
| `.claude/skills/tabby/events/emit.md` | 4 | 32 参数上限（`MAX_ASYNC_ARGS`），无拷贝语义声明 |
| `.claude/skills/tabby/builtins/threading.md` | 4 / 10 | GIL 模型；16 线程（`MAX_ASYNC_THREADS`）/ 64 mutex；`mutex_create` 等签名 |
| `.claude/skills/tabby/builtins/crypto.md` | 5 / 7 | 内置仅 MD5/SHA-1/SHA-256/HMAC-SHA256/PBKDF2/Base64/Base32/SCRAM |
| `.claude/skills/tabby/language/types.md`、`builtins/types.md` | 6 | 值类型清单，无 struct/class 语法 |
| `.claude/skills/tabby/builtins/io.md` | 9 | `print` 强制换行、`input` 行式阻塞 |
| `.claude/skills/tabby/builtins/memory.md` | 11 / 16 / 17 | mem_alloc / mem_write_string / mem_read_string / mem_free；文档未声明大块尺寸上限——VM 源码（`builtin_mem.c` L91–106）核实：`mem_write_string` 按 `strlen(str)+1` 写入（首个嵌入 NUL 即截断）、`mem_read_string` 将 max_len 钳制到 65535（`MARSHAL_BUF_SIZE-1`） |
| `.claude/skills/tabby/language/strings.md` | 11 | 堆分配无 64KB 上限；`throw` 消息缓冲 64KB 定长（先例） |
| `.claude/skills/tabby/modules/extern.md` | 12 / 16 / 19 | 「仅 Windows x64 与 Linux x86-64」「其他平台不支持」原文；仅标量（int/real/string/byte）+ 指针 + callback、≤16 参数、无 struct 传值、字符串实参含 NUL 抛错；无库名候选列表 / SONAME 解析支持 |
| `D:\GitHub\Tabby\src\common\src\socketio.c` | 1 | 仅设 `SO_REUSEADDR` / `SO_RCVTIMEO` |
| `D:\GitHub\Tabby\build_all.bat` / `build_linux.sh` | 13 | 无 macOS 对应物 |
| 项目群实证（WebMaster `ws.tb`） | 4 | emit 传 dict 引用损坏 |

---

## 1. TCP_NODELAY / SO_KEEPALIVE socket 选项（P0 · 内置库）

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

**现状与证据**：`builtins/time.md`：`timestamp()` 返回 Unix 时间戳**秒**，且明示「分辨率为秒，不提供毫秒/微秒精度；同一秒内多次调用会返回相同值」。整个 time 模块（`timestamp` / `timezone` / `time_format` / `sleep`）无任何亚秒精度读数。注意：事件系统的 `timeout(ms)` 块是毫秒语义，说明 VM 内部有毫秒时钟，只是未暴露为读数 API。

**对 myssh 的影响**：

1. SFTP / 目录同步的速度显示（[02](02-终端交互层设计.md) §8）只能秒粒度差分——秒级窗口对小文件（亚秒完成）显示「∞ 或 0」跳变；对大文件首秒无读数；
2. SSH RTT 测量（连接质量指示）、KEX 耗时、各里程碑性能基准（M1 吞吐 / 延迟测试）只能秒级取整，粒度不够出可信结论；
3. 日志时间戳（tasks tab 环形日志）同秒事件无法排序。

**建议 API**：`timestamp_ms() → int`（毫秒 Unix 时间戳；实现即现有秒级值 ×1000 + `clock_gettime(CLOCK_REALTIME)` / `GetSystemTimeAsFileTime` 的亚秒部分，跨平台零新依赖）。

**短期绕行**（v1 已采用）：速度显示 = 秒粒度差分 + 「窗口内块计数 × 块大小」的瞬时估算（[02](02-终端交互层设计.md) §8 秒粒度快照：速度 = Σ(本秒成功块大小)，首秒以已完成块外推）——UI 显示场景足够；协议路径无毫秒计时需求（超时全部用 `sleep` 周期计数或事件 `timeout(ms)` 块实现）；性能基准（M1）用「总字节 / 总秒数」的均值形态规避峰值测量。

**绕行验收**：files tab 大文件传输（>100MB）全程速度显示连续无跳变（相邻秒差 <50%）、小文件（<1MB）不显示「∞」；M1 吞吐基准以总时长均值报告（不引入亚秒采样），结论与 `scp` 基线对比误差 <10%。

## 4. emit 跨线程参数传递语义未定义（P0 · 语言核心）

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

**现状与证据**：内置库（crypto / strings / collections / filesystem 等）无任何 DEFLATE / zlib / gzip 压缩函数；SSH 压缩算法 `zlib@openssh.com`（RFC 4253 §6.2 的延迟压缩语义：认证成功后才启用）无实现路径。

**对 myssh 的影响**：带宽受限链路（调制解调器级 / 计量网络）下吞吐受限；若服务器**强制**要求压缩（`none` 不在其算法表）则握手失败——实际罕见：OpenSSH 客户端默认提议 `none`，服务端默认配置（`Compression delayed` / `yes`）均接受 `none`，强制压缩需管理员显式配置。

**建议 API**：`zlib_compress(data, level) → string`、`zlib_decompress(data) → string`（二进制安全经 string 通道——.tb string 可含任意字节；SSH 压缩按包独立、无跨包字典复用问题，函数式 API 足够）。

**短期绕行**（v1 已采用）：compression 提议恒为 `none`（[01](01-SSH协议层设计.md) §3.1 协商表）；协商到非 none → 失败并明确报错（[01](01-SSH协议层设计.md) §4.6 协商失败报告）。SSH 加密前压缩对已加密流（SFTP 大块、代理流量）收益本就有限（高熵数据不可压缩），v1 裁剪合理。

## 9. 终端控制能力：raw mode / 非阻塞按键 / 尺寸查询 / 原始输出（P0 · 内置库 · 短期 extern 直调系统终端 API、长期建议内置）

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

**现状与证据**：`modules/extern.md` 定义 extern 参数仅**标量**（int / real / string / byte）+ 指针 + callback，≤16 参数——**无二进制缓冲区参数语义**：string 实参含 NUL 即抛错，二进制无法经 extern 参数通道直接进出；返回值同样仅标量（无二进制返回通道）。

**对 myssh 的影响**：含 NUL 二进制（密钥 / 密文 / 哈希 / 签名）进出系统库被迫走**双向对称的 base64 桥**——进方向「内置 `base64_encode` + `mem_write_string` + 原生侧 base64 解码」、出方向「系统库 base64 编码 + `mem_read_string` + 内置 `base64_decode`」（[04](04-插件规格.md) §1.2）：每字节约 1.33 倍临时扩展 + 约 3 次全量拷贝 + extern 调用固定开销，每 SSH 包**双向各承担一次**（[04](04-插件规格.md) §5.1 量化：32KB 块每包净增 ~0.5–2ms，M0 实测回写；风险登记 [00](00-总览与架构.md) R14）。这是 extern 路线相对 C 级实现的主要吞吐代价来源——**该诉求落地后双向开销同时消除**。这正是本条诉求的价值论证：双向对称的桥开销（尤其进方向——其存在正是 `mem_write_string` strlen 语义所强制，见第 17 条）量化了 extern byte/stream 直传的收益。

**建议 API**：extern 声明支持二进制参数形态（调用点直接绑定 .tb string / stream 的数据区——借用语义、调用期间只读）与二进制返回通道（如 `extern ... → bytes`）——落地后 crypto_shim 的按包加密调用可省去双向 base64 编解码段与拷贝，吞吐预估回到与 C 级实现同一数量级（[04](04-插件规格.md) §5.2 对照）。

**短期绕行**（v1 已采用）：base64 双向出入桥（[04](04-插件规格.md) §1.2 / §2.4）——批量化纪律（一次 extern 调用处理整包 ≤36KB，严禁逐块放大调用次数）+ SFTP 64 路流水线掩盖，吞吐预估 10–20MB/s 量级（[04](04-插件规格.md) §5.2，双向对称桥口径下的保守估计，M0 实测回写），满足 v1 目标（≥2MB/s）约一个数量级。

**绕行验收**：M0 V3（base64 编解码双向字母表往返逐字节比对）与 V9（base64 桥全路径往返：NUL 密集样本 + 49151B 分块上限 + 65535 钳制行为）双绿；M1 SFTP 大文件吞吐实测 ≥10MB/s（千兆局域网）即桥代价可接受，低于预估一个数量级则按 [01](01-SSH协议层设计.md) §15 排查路径分测定位（桥拷贝 / extern 次数 / base64 三项）。

## 17. `mem_write_string` strlen 语义与 Tabby 字符串长度自携带语义矛盾（P1 · 工具链）

**现状与证据**：Tabby 字符串为长度自携带的二进制安全类型（可含嵌入 NUL，`str_byte_len` 返回真实字节长度，SKILL 约定 12）；但 `builtins/memory.md` 的 `mem_write_string(ptr, offset, str)` 实现为按 `strlen(str)+1` 写入——VM 源码 `D:\GitHub\Tabby\src\common\src\builtin_mem.c` L101 直接以 `strlen(str)` 取长度，**首个嵌入 NUL 即截断**（文档表述「按 str 的字节长度写入」实指拷贝时带上结尾 NUL，并非二进制无损语义）。

**对 myssh 的影响**：二进制数据（密钥 / 密文 / 哈希 / 签名，普遍含 NUL）进方向（.tb → 系统库）被迫绕经 base64 桥——每次传输 1.33 倍扩展 + 多次全量拷贝（[04](04-插件规格.md) §1.2 / §5.1）；与第 16 条（extern byte/stream 直传）叠加构成本项目数据面的全部桥开销。

**建议 API**：`mem_write_string` 改为按 `str_byte_len(str)` 写入（与 Tabby 字符串语义一致）；或新增 `mem_write_bytes(ptr, offset, stream)` 二进制语义写入函数（保留旧函数兼容既有代码）。

**短期绕行**（v1 已采用）：base64 桥（内置 `base64_encode` 编码后写入——base64 文本无 NUL，strlen 语义安全，[04](04-插件规格.md) §1.2）+ 小尺寸定长值走 `mem_write_int32` 分块通道（每次 4 字节整型参数，NUL 安全——32B AES 密钥仅 8 次调用，[04](04-插件规格.md) §2.3）。

**绕行验收**：M0 V9 的 NUL 密集样本全路径往返逐字节零失配（[04](04-插件规格.md) §4）即证明绕行正确；若未来官方修复 strlen 语义，V9 可直接复测验证原生二进制写入路径。

## 18. `bcrypt_pbkdf` / 有口令私钥解密（P2 · 内置库 + extern）

**现状与证据**：openssh-key-v1 加密私钥（cipher≠none）的 KDF 为 `bcrypt_pbkdf`（基于 Blowfish）。两个平台系统加密库均无公开等价物：Windows CNG **无 Blowfish**（BCrypt 算法表无此算法）；Linux OpenSSL 3.x 将 Blowfish 移入**默认禁用的 legacy provider**（需显式加载 provider 且不属于稳定 API 面）；零 C 代码约束下无从 vendored 实现。旁证：`builtins/crypto.md` 内置 PBKDF2 为 HMAC 形态、无 bcrypt_pbkdf 变体。

**对 myssh 的影响**：加密私钥（`ssh-keygen` 默认对新格式 ed25519 密钥即加密存储）无法在 myssh 内解密使用——用户需先 `ssh-keygen -p` 转为无口令形态（[01](01-SSH协议层设计.md) §8.2 的拒绝路径 + 转换指引）。

**建议 API**：官方内置 `bcrypt_pbkdf(password, salt, rounds, keylen)`（OpenSSH portable 同源实现，与内置 PBKDF2 并列）；或 extern 支持可调 OpenSSL legacy provider（显式声明加载，工程成本与维护成本均高，列为次选）。

**短期绕行**（v1 已采用）：拒绝加载加密私钥并输出明确转换指引（`ssh-keygen -p -f <key>` 去口令后可用，[01](01-SSH协议层设计.md) §8.2）；口令认证路径（password）不受影响，作为加密私钥用户的替代通道。

**绕行验收**：M2 加载一个加密 openssh-key-v1 私钥（`ssh-keygen -t ed25519 -N passphrase` 生成）——myssh 报「不支持加密私钥 + 转换指引」且不崩溃；转换后同一私钥加载成功。

## 19. extern 库名别名 / SONAME 解析支持（P1 · 工具链）

**现状与证据**：`modules/extern.md` 的 extern 声明库名为单一名（`extern "name" func "lib.so"` 形态），无候选列表 / 自动 SONAME 解析。Linux 主流发行版运行时库为 SONAME 形态（`libcrypto.so.3` / `libcrypto.so.1.1`），`libcrypto.so` 符号链接随开发包（libssl-dev / openssl-devel）分发——未装开发包的服务器上 `dlopen("libcrypto.so")` 大概率失败（[00](00-总览与架构.md) R12 的首要成因）。

**对 myssh 的影响**：`crypto_shim.tb` 被迫为同一 libcrypto 维护**三套重复 extern 声明**（`libcrypto.so.3` / `libcrypto.so.1.1` / `libcrypto.so`，别名区分），启动时按序探测选路（[04](04-插件规格.md) §2.5）——声明块膨胀 ×3、探测逻辑自维护，且无法覆盖未来新 SONAME（如 `libcrypto.so.4`）需发版跟进。

**建议 API**：extern 声明支持库名候选列表（如 `extern ... from ["libcrypto.so.3", "libcrypto.so.1.1", "libcrypto.so"]`，加载时按序取首个成功者）；或自动 SONAME 解析（按 SONAME 约定枚举系统库目录）。

**短期绕行**（v1 已采用）：三套重复声明 + 运行时按序探测（[04](04-插件规格.md) §2.5）；M0 验证点 V11 验证 extern 对缺失库的失败行为（声明时 / 调用时 / 返回值形态，[04](04-插件规格.md) §4），失败路径与 R12 的错误指引衔接。

**绕行验收**：M0 V11 在（无 libcrypto 的 WSL/distroless 模拟环境 + 有 SONAME 无 .so 链接的环境 + 完整环境）三类环境下验证探测选路与失败报错行为正确；V1（BCryptGenRandom 回环）在 Windows 腿同时验证 crypt32.dll 声明加载。

---

## 20. 收录规则与上报路径

**收录规则**：本清单只收录「v1 已有解法但值得推动官方改进」的事项。已排除项：

1. 纯项目内部设计决策（属 [00](00-总览与架构.md)–[04](04-插件规格.md) 的设计文档职责）；
2. 猜想性缺口——每条的「现状与证据」必须给出可核验出处（文档路径 + 原文引述、常量名、源码文件或项目群实证），无证据不入清单；
3. SSH 协议本身的能力项——第 7 条（老算法）同时是协议裁剪决策与内置缺口，收录时以「内置库 + bigint」为缺口主体、协议裁剪为影响面。

**上报路径**（v1 发布后执行）：将本清单按优先级整理为 Tabby 工具链仓库的 issue 集——

| 批次 | 条目 | issue 形态 |
|---|---|---|
| 第一批 | 第 1 / 2 / 3 / 14 条（内置库，建议 API 明确） | 每条一 issue，附证据与建议签名 |
| 第一批 | 第 4 / 10 / 11 / 17 条（语义澄清类） | 每条一 issue，附实证用例（第 4 条附 WebMaster 损坏复现、第 11 / 17 条附 V9 测试结果与 builtin_mem.c 源码证据） |
| **P0 需求帖** | 第 12 条（macOS extern 支持） | 高优 issue：阻塞（后续）三平台目标的平台能力请求（`dlsym` 与 libffi 同构，工程成本低）；附本条决策变更记录 |
| 第二批 | 第 5 / 9 条（extern 适配内置化类） | 设计讨论帖：[04](04-插件规格.md) §2.2 / §3.1 函数表可直接引用为内置化实现规格 |
| 第二批 | 第 16 / 19 条（extern 通道增强类） | 设计讨论帖：第 16 条附 [04](04-插件规格.md) §5.1 开销量化与 M0 V3/V9 实测数据；第 19 条附三套重复声明实证与 R12 成因分析 |
| 第三批 | 第 6 / 8 / 18 条（长期方向） | 低优先 issue，附使用场景说明（第 18 条附 openssh-key-v1 加密私钥用户影响面） |
| 跟踪帖 | 第 13 / 15 条 | 工具链路线图跟踪（build_macos.sh + CI；内置统一 crypto 面） |

**与风险登记表的关系**：[00](00-总览与架构.md) §9 的 R2 / R4 / R9 / R11 / R12 分别对应本文第 7 / 10 / 15 / 12 / 19 条的运行期风险面；R14 / R15（base64 双向出入桥开销、extern 调用约定限制）共同对应第 16 / 17 条（R15 的「无 struct 传值」面另经 [04](04-插件规格.md) §4 V2 失败后果通道上报 struct 支持诉求）。本文新增的是「向官方推动」维度——风险表管「v1 内如何活得下去」，本文管「长期如何活得更好」。两处对同一事项的表述保持口径一致（引用方向：风险表 → 本文条目编号）。

**维护纪律**：①官方工具链每出新版本（语言 / 内置库 / extern 与 mem_* / 构建脚本），对照本文逐条复核「现状与证据」是否被官方解决——已解决的条目标注「已解决 @ <版本>」并保留原文（决策历史不删）；②新缺口入清单须走「证据 → 影响 → 建议 → 绕行」四段完整形态，缺证据不入；③「绕行验收」段随对应里程碑（M0–M7）实际执行后回填结果（通过 / 不通过 + 实测数据）。
