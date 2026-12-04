# 01 SSH 协议层设计（L1）

> 本文是 L1 SSH 协议层的详细设计，展开到函数签名级。代码片段为**示意**（函数签名、帧格式、常量、状态机伪码），遵守 Tabby 真实语法（反引号字符串、`var` 声明、`function f(a, b) : { ... }`、无三元、注释仅 `//`、块必须跨行），**不是实现**。总览见 [00-总览与架构.md](00-总览与架构.md)；**加密全部直接消费 Tabby v1.0.0 内置纯 C 原语（无 extern、无适配层）**，原系统库适配规格见 [04-插件规格.md](04-插件规格.md)（**已整卷归档**）；语言能力缺口见 [05-Tabby需求说明.md](05-Tabby需求说明.md)。

**RFC 依据**：RFC 4251（通用 wire 类型）、RFC 4253（transport/KEX/认证）、RFC 4252（用户认证）、RFC 4254（连接协议/channel/转发）、RFC 5656（ECDH-P256 KEX 与 ECDSA 签名）、RFC 8332（RSA-SHA2-256 签名）、RFC 8731（curve25519-sha256 KEX）、RFC 8709（ssh-ed25519 签名）、RFC 5647（AES-GCM for SSH）、draft-ietf-secsh-filexfer-02（SFTPv3）。

## 目录

1. 总则（语言铁律映射）
2. `ssh_wire.tb` — RFC 4251 wire 编解码
3. `ssh_crypto.tb` — 加密门面与能力探测
4. `ssh_transport.tb` — 传输层（banner/BPP/读泵/协商/状态机/rekey/keepalive）
5. KEX 全流程（ecdh-sha2-nistp256 / curve25519-sha256）
6. 密钥推导公式汇总
7. rekey 流程与状态机
8. `ssh_keys.tb` — 私钥/known_hosts/公钥 blob
9. `ssh_auth.tb` — 用户认证
10. `ssh_channel.tb` — channel 与窗口背压
11. `ssh_conn.tb` — 连接生命周期与多路复用
12. `sftp.tb` — SFTPv3
13. `scp.tb`（可选低优先）/ §13.1 `shfs.tb`（shell 兜底后端）
14. `fwd.tb` — 端口转发
15. 性能预算表
16. 测试要点

## 1. 总则

### 1.1 职责边界

L1 负责「一条 TCP 连接上的完整 SSH-2 客户端协议」：从 banner 到 SFTP/转发的全部协议状态。对上（L2/L3）暴露的 API 形态：

- `ssh_conn.connect(cfg)` → conn_id；`ssh_conn.chan_open(...)` → chan_id；
- channel 收发：`ssh_channel.send_data(chan_id, bytes)` / 从 channel 接收队列取事件；
- 文件：`sftp.*`；转发：`fwd.*`；
- 全部回调风格交互经共享 dict 队列（见 [00](00-总览与架构.md) §5.3）。

### 1.2 语言铁律映射表

L1 的每个设计都对应一条已核验的语言事实（证据：`.claude/skills/tabby/SKILL.md` 约定编号）：

| 语言铁律 | 对 L1 设计的直接影响 |
|---|---|
| 单读者（约定 14） | 每连接**唯一**常驻读泵 emit 任务独占 `tcp_recv`；其他任何代码不得对该 socket 调 recv |
| `tcp_send` 保证写完整 buffer（约定 19） | 整包发送可一次 `tcp_send_bytes` 完成，无需应用层写循环 |
| GIL、回调只在语句间泵出（约定 15/25） | 读泵、主循环、短命 emit 通过 mutex 串行化关键段；大计算拆分摊帧 |
| emit 并发上限 1024（`builtins/threading.md`，MAX_ASYNC_THREADS；`--max-events` 可调，2026-10 起由 16 提升，[05](05-Tabby需求说明.md) 第 10 条已解决） | 线程预算表（§14.4）：1 读泵 + 1 转发合并读泵 + 主循环 + 少量短命 emit，余量充裕 |
| mutex 上限 64 | L1 仅用 3 把锁：`MX_RX`（接收缓冲+派发）、`MX_TX`（发送）、`MX_CONN`（连接/channel 表）；全局锁序恒为 `MX_RX → MX_TX`（绝不反向） |
| 无用户自定义类型（SKILL 语法） | 协议状态一律模块级 dict + list + 字符串键表达；无 struct/enum |
| 模块顶层变量对外只读（约定 40） | 跨模块状态修改一律经持有模块导出函数 |
| 模块顶层不能 `return`（约定 39） | 顶层装配代码不写早退逻辑，包进函数 |
| 一行一语句、内联块只执行首句（约定 22） | 全部伪码示例块均跨行 |
| `notfound` 只能存进 `any`（约定 2） | 所有可能缺失的取值（`dict_get`/`list_get`）声明为 `var any` |
| `timestamp()` 秒级 / `timestamp_ms()` 毫秒级（约定 21；毫秒墙钟 2026-10 内置，[05](05-Tabby需求说明.md) 第 3 条已解决） | 超时/限速可用 `timestamp_ms()` 做亚秒墙钟差分，或 `sleep(ms)` 相对节拍 |
| stream 1 字节/元素、批量消费者零拷贝（约定 31/37） | 二进制负载用 stream；22 处批量消费者（含 `tcp_send_bytes`）对 stream/string 均零拷贝借用 |
| 逐字节循环 ≈ 7 语句/字节（性能基线） | 热路径仅用 C 级原语：`list_read_be32` / `stream_slice` / `list_extend` / `stream_find` / `stream_concat`；**严禁逐字节循环处理 MB 级数据** |
| 事件属性块必须跨行（约定 26） | 读泵/转发泵 event 体全部多行 |

### 1.3 数据表示约定（全层统一）

| 数据 | 表示 | 理由 |
|---|---|---|
| 接收缓冲 RXBUF | `list`（元素 int 0–255） | `tcp_recv_bytes` 返回 stream，`list_extend(rxbuf, chunk)` 为 C 级单次操作；`list_read_be32` 直接可用（pgsql 先例） |
| 发送帧构造 | `list`（int 0–255），发送前视需转 stream/string | `list_push`/`list_extend` 原地追加；`tcp_send_bytes` 接受三种字节表示 |
| 文件块 / channel 数据 payload | `stream` | `file_read_chunk`/`tcp_recv_bytes` 产出 stream；`tcp_send_bytes`/`file_append_stream` 零拷贝消费 |
| 内置加密原语产出二进制（密钥/密文/签名） | `stream`（或 byte list） | 内置函数直接返回 stream（如 `crypto_random_bytes`/`aes_ctr_crypt`/`hmac_sha256_bytes`/ECDH 共享密钥），零拷贝、NUL 安全；`ssh_crypto` 封装层按需 `stream_to_str`/`str_to_stream` 转换 |
| wire 字符串字段（算法名、路径） | `string` / `stream` | 协议字段按字节处理，UTF-8 语义由上层解释 |
| hex 摘要 | `string` | 内置哈希（`sha256`/`sha512`/`hmac_*`）均产小写 hex |

mpint 编码注意：Tabby 无 bigint，wire 层只实现「定长 32 字节场景」的 mpint 编解码（§2.3）。

## 2. `ssh_wire.tb` — RFC 4251 wire 编解码

### 2.1 职责

RFC 4251 §5 全部 wire 数据类型的编码（put，追加进 list）与解码（take，从 list/stream 的 pos 处「不拷贝推进」读取，返回 `[value, new_pos]`——pgsql 先例 `__pgsql_read_cstring` 的返回形态）。本模块零依赖（只用内置），是全项目唯一的字节级编解码出入口，保证 wire 语义单点正确。

### 2.2 公开函数签名表

```tabby
// —— 写入方向：追加到 buf（list，元素 0-255）——

function wire_put_u32(buf, v) : { ... }          // 4 字节 big-endian
function wire_put_u64(buf, v) : { ... }          // 8 字节 big-endian（bit_shl/bit_or 组装，list_read_be32 只有 be32）
function wire_put_bool(buf, v) : { ... }         // 1 字节 0/1
function wire_put_string(buf, s) : { ... }       // u32(len) + 字节；s 接受 string/stream/list
function wire_put_mpint32(buf, b32) : { ... }    // 32 字节定长 mpint（见 §2.3）
function wire_put_namelist(buf, items) : { ... } // list[string] → 逗号连接的 string 再 put_string
function wire_pad_to_block(buf, block) : { ... } // 追加随机填充使 (4+1+n+p) 对齐 block（≥4，NEWKEYS 后首包 ≥16）

// —— 读取方向：从 data（list 或 stream）的 pos 处取值 ——
// 返回 [value, new_pos]；越界/长度字段超出剩余字节 → [notfound, pos]

function wire_take_u32(data, pos) : { ... }      // → [int, new_pos]
function wire_take_u64(data, pos) : { ... }      // → [int, new_pos]（移位组装）
function wire_take_bool(data, pos) : { ... }     // → [int(0/1), new_pos]
function wire_take_string(data, pos) : { ... }   // → [stream, new_pos]（stream_slice 单次拷贝）
function wire_take_mpint32(data, pos) : { ... }  // → [stream(32B), new_pos]；长度 >33 抛错
function wire_take_namelist(data, pos) : { ... } // → [list[string], new_pos]（str_split `,`）

// —— 组合便捷函数（仅协商/KEX 用，非热路径）——

function wire_read_kexinit(data) : { ... }       // 整包解析 → dict（§4.5）
function wire_read_hostkey_blob(blob) : { ... }  // → dict {algo, pub}
function wire_read_sig_blob(blob) : { ... }      // → dict {algo, sig}
```

take 系列的「不拷贝推进」语义：函数不改 `data` 本身，只返回新游标；调用方负责在外层推进消费偏移（见 §4.3 RXPOS 游标）。这避免了「每读一个字段 slice 一次缓冲」的二次方行为。

### 2.3 mpint 的 32 字节定长场景（RFC 4251 §5.2）

SSH 协议中 myssh 实际遇到的 mpint 均为 32 字节定长场景：

- ECDH 共享密钥 K——ecdh-sha2-nistp256 的 K 为公共 x 坐标（RFC 5656 §4，32 字节）；curve25519-sha256 的 K 同为 32 字节（RFC 8731 §3：K 以 mpint 编码进 exchange hash）；
- ECDSA 签名的 r / s——ecdsa-sha2-nistp256 的签名 blob 为 `string(r mpint) ‖ string(s mpint)`（RFC 5656 §3.1.2），P-256 下 r、s 各 32 字节定长。内置 `ec_p256_sign`/`ec_p256_verify` 产出/接收 **raw 64B（r‖s）**，wire 侧 `raw 64B ↔ string(mpint r)‖string(mpint s)` 的转换由 `wire_put_mpint32`/`wire_take_mpint32` 承担；
- 私钥标量 D——openssh-key-v1 的 ECDSA 私钥段以 mpint 编码 D（§8.1），同为 32 字节定长场景，`wire_take_mpint32` 兼收。

（哈希值在 SSH wire 中均为 string，不是 mpint；上述均为定长场景，令 mpint32 特化实现无需求通用 bigint。）

编码规则（RFC 4251 §5.2 对正值）：**剥离前导零字节；若最高字节的最高位为 1，前置一个 `0x00`**。解码为其逆。32 字节输入的输出只可能是 32 或 33 字节：

```tabby
// 示意：mpint32 编码核心（非热路径，逐字节可接受，输入恒 32B）
function wire_put_mpint32(buf, b32) :
{
    var int start = 0
    var int n = stream_size(b32)
    var int i = 0
    while (i < n && stream_get(b32, i) == 0) {
        start = start + 1
        i = i + 1
    }
    var int lead = 0
    if (start < n) {
        if (bit_and(stream_get(b32, start), 128) != 0) {
            lead = 1
        }
    }
    wire_put_u32(buf, n - start + lead)
    if (lead == 1) {
        list_push(buf, 0)
    }
    list_extend(buf, stream_slice(b32, start))
}
```

**通用 bigint（DH-group14 的 mpint 乘幂、RSA 的模幂）明确不做**——那是「支持老服务器」需求（[05](05-Tabby需求说明.md) 第 7 条）的前置能力，v1 白名单不含任何需要它的算法。

### 2.4 性能规则与测试向量

- put/take 单值操作 O(长度) 且全部经批量原语（`list_extend`/`stream_slice`/`list_read_be32`），无逐字节循环出现在 >64 字节字段路径上；
- 单元测试向量：RFC 4251 §5 的示例编码（含 `0x12345678` → `00 00 00 04 12 34 56 78`）、mpint 示例组（`0x12345678`、`0x9a378f9b2e332a7`、`0x80`、`0x1234`…）、u64 边界（`0`、`0xFFFFFFFFFFFFFFFF`）、string 含 NUL 往返、namelist 逗号转义边界。

## 3. `ssh_crypto.tb` — 加密门面与能力探测

### 3.1 启动能力探测与 KEXINIT 提议构造

全项目 L1 内**唯一直接消费 Tabby 内置加密原语**的模块（无 extern、无适配层、无系统库加载，见 [00](00-总览与架构.md) §5.2）。`main` 启动时（连接前）调用 `crypto_probe()`：

```tabby
// ssh_crypto 直接消费 Tabby v1.0.0 内置加密原语（纯 C、跨平台一致），无 extern、无系统库加载；
// crypto_probe() 逐一自测内置可用性（对应 testcase/probe.tb），任一必备项异常则拒绝启动。

var dict CAPS = dict_new()                // token → true

function crypto_probe() :
{
    // 逐一自测内置原语可用性（try/catch），置位 CAPS：
    //   aes_256_gcm_encrypt/decrypt、aes_ctr_crypt、sha512、hmac_sha256_bytes、hmac_sha512_bytes、
    //   hkdf_sha256、ec_p256_keygen/ecdh/sign/verify、x25519_keygen/ecdh、ed25519_keygen/sign/verify、
    //   rsa_verify、bcrypt_pbkdf、zlib_compress/uncompress、crypto_random_bytes
    // 必备项检查：无任一 cipher（aes256-gcm、aes256-ctr）→ 拒绝启动并给指引。
    // 注意：hmac_sha1/hmac_sha1_bytes 曾实测为 HMAC-SHA-512（VM 缺陷），2026-12-04 已修复；
    //       探测按 RFC 2202 case 1 向量验值（仅验长度不足以甄别算法错算），不过则 hmac-sha1 自动缺席。
}
```

提议列表构造（平台无关的静态偏好顺序，见 [00](00-总览与架构.md) §6.2）：

| 类别 | 静态偏好顺序（平台无关） | 生成的提议 |
|---|---|---|
| kex | `curve25519-sha256`（，`curve25519-sha256@libssh.org` 别名作服务端匹配兜底），`ecdh-sha2-nistp256` | ∩ CAPS |
| host key | `ssh-ed25519`，`ecdsa-sha2-nistp256`，`rsa-sha2-256`，`ssh-rsa`（遗留 SHA-1，置末位仅为兼容老服务器如 dropbear < 2020.79） | ∩ CAPS |
| cipher | `aes256-gcm@openssh.com`，`aes256-ctr` | ∩ CAPS |
| mac | `hmac-sha2-256-etm@openssh.com`，`hmac-sha2-256`，`hmac-sha1-etm@openssh.com`，`hmac-sha1` | sha2-256 系优先；sha1 系置后仅为兼容老服务器（OpenSSH < 5.9），∩ CAPS（hmac_sha1 经 RFC 2202 验值；2026-12-04 VM 修复后恢复） |
| compression | `none`（v1 仅提议 `none`；zlib 能力已内置，`zlib@openssh.com` 压缩路径留待后续里程碑） | 恒 `none` |

```tabby
// 内置原语跨平台恒同，提议列表为平台无关的静态偏好顺序（无需 get_os() 分支）；
// 白名单顺序表为模块级常量 list，构造 = 按序过滤 dict_has(CAPS, name)

function crypto_cipher_proposals() : { ... }        // → list[string]（恒两项 ∩ CAPS）
function crypto_kex_proposals() : { ... }           // 恒两项：curve25519-sha256, ecdh-sha2-nistp256（∩ CAPS）
function crypto_hostkey_proposals() : { ... }       // 恒四项：ssh-ed25519, ecdsa-sha2-nistp256, rsa-sha2-256, ssh-rsa（遗留 SHA-1 置末，∩ CAPS）
function crypto_mac_proposals() : { ... }           // sha2-256 系两项 + sha1 系两项（∩ CAPS，sha1 经 RFC 2202 验值）
```

### 3.2 内置原语一览（全部计算路径）

全部加密计算均由 Tabby v1.0.0 内置纯 C 原语承担（跨平台一致、零拷贝批量消费 stream/byte list，无 extern、无 base64 桥）：

| 计算 | 实现 | 说明 |
|---|---|---|
| exchange hash H | 内置 `sha256_bytes` | RFC 5656 §4 与 RFC 8731 §3 均指定 SHA-256 |
| 密钥推导 K1/K2…（§6） | 内置 `sha256_bytes` | 同上 |
| MAC（etm/非 etm） | 内置 `hmac_sha256_bytes` | 32 字节摘要直接作 tag |
| CSPRNG（cookie/padding/临时密钥） | 内置 `crypto_random_bytes` | 跨平台纯 C |
| ECDH-P256（KEX 密钥对/共享） | 内置 `ec_p256_keygen` / `ec_p256_ecdh` | 跨平台纯 C，恒可用 |
| X25519（curve25519 KEX） | 内置 `x25519_keygen` / `x25519_ecdh` | 跨平台纯 C，恒可用 |
| ECDSA-P256（主机密钥验签/用户密钥签名） | 内置 `ec_p256_sign` / `ec_p256_verify` | 语义即 ECDSA(SHA-256(H))（RFC 5656 §6.2.1/§4），与 SSH ecdsa-sha2-nistp256 一致；产出 raw 64B r‖s，wire mpint32 转换见 §2.3 |
| Ed25519（主机密钥验签/用户密钥签名） | 内置 `ed25519_keygen` / `ed25519_sign` / `ed25519_verify` | 跨平台纯 C，恒可用 |
| RSA-SHA2-256 / RSA-SHA1（主机密钥验签） | 内置 `rsa_verify`（+`rsa_import_pkcs8`） | 跨平台纯 C；`rsa-sha2-256` 用 `sha256`，遗留 `ssh-rsa` 用 `sha1`（兼容 dropbear < 2020.79 等只提供 ssh-rsa 的老服务器） |
| AES-256-GCM / AES-256-CTR | 内置 `aes_256_gcm_encrypt/decrypt` / `aes_ctr_crypt` | 见 §3.4 |
| SHA-512 / HMAC-SHA-512 / HKDF | 内置 `sha512` / `hmac_sha512_bytes` / `hkdf_sha256` | 供密钥推导与未来 `hmac-sha2-512`/`rsa-sha2-512` 扩展 |
| bcrypt_pbkdf（有口令私钥 KDF） | 内置 `bcrypt_pbkdf` | openssh-key-v1 有口令私钥解密，见 §8.2 |
| zlib 压缩（能力备用） | 内置 `zlib_compress` / `zlib_uncompress` | 能力已具备；v1 仅提议 `none`，`zlib@openssh.com` 压缩路径留待后续里程碑（§4.5 KEXINIT compression 字段） |

> **hmac_sha1 已恢复（2026-12-04）**：内置 `hmac_sha1`/`hmac_sha1_bytes` 曾实测为 HMAC-**SHA-512**（VM 缺陷），现已修复（RFC 2202 向量全过）；`hmac-sha1(-etm)` MAC 与 hashed known_hosts 均已启用，能力探测按向量验值防回归（[05](05-Tabby需求说明.md) 第 7 条顶部横幅）。

### 3.3 KEX 数学

按协商到的 KEX 算法分派（内部形态对 §5 报文层透明）：

```tabby
function kex_keypair(kex_algo) : { ... }
    // → dict {priv, pub}
    // nistp256：内置 ec_p256_keygen()
    //           → dict{private:32B, public:65B}；pub = 65B 非压缩点（0x04 || X || Y，RFC 5656 §3.1 紧凑格式）
    // curve25519：内置 x25519_keygen()（clamp 在内置完成）→ dict{private:32B, public:32B}

function kex_shared(kex_algo, priv, peer_pub) : { ... }
    // → string K(32B)
    // nistp256：内置 ec_p256_ecdh(priv, peer_pub) —— 取共享点 x 坐标 32B（RFC 5656 §4）
    // curve25519：内置 x25519_ecdh(priv, peer_pub32) → 32B（RFC 8731）

function kex_exchange_hash(vc, vs, ic, is_, ks, qc, qs, k_mpint) : { ... }
                                              // → string(32B)，拼接见 §5.2，用内置 sha256_bytes

function hostkey_verify(algo, pub, msg, sig) : { ... }
    // → bool：按协商主机密钥算法分派验签
    //   ecdsa-sha2-nistp256：内置 ec_p256_verify(Q65, msg=H, sig64)   // sig64 = r(32)‖s(32) raw；语义 ECDSA(SHA-256(H))（RFC 5656 §6.2.1/§4）；wire mpint32↔raw64 见 §2.3
    //   ssh-ed25519：内置 ed25519_verify(pub32, msg, sig64)
    //   rsa：K_S algo 恒为 ssh-rsa（密钥类型）；摘要按 sig blob algo 分派——
    //     rsa-sha2-256 → rsa_verify(key, msg, sig, `sha256`)；ssh-rsa（遗留）→ `sha1`
```

### 3.4 按包加解密门面（两后端）

协商完成后按 cipher 建立方向状态（模块级 dict，键含方向）：

```tabby
// 模块级方向状态（示意）
// C2S = dict { backend, key, iv_or_counter, mac_key, seq, blocks }
// backend ∈ `aes256gcm` | `aes256ctr`

function seal_packet(dir, payload) : { ... }     // → stream/string 整包（含 MAC/tag）
function open_packet(dir, pkt) : { ... }         // → stream payload | notfound（验签失败）
function peek_packet_len(dir, rxbuf) : { ... }   // → int | notfound（密文长度字段按后端/MAC 模式可解/明文可读）
function whole_packet_len(dir, rxbuf) : { ... }  // → int（含 MAC 的整包长度）| notfound
```

`peek_packet_len` 的后端差异是读泵的关键依赖（§4.3）：gcm 与 ctr+etm 的 length 字段明文可读（`list_read_be32`）；**ctr+非 etm 的 length 字段是密文**（§3.4.2 布局 D：length 一并加密），须以当前计数器块解出前 4 字节才能知道整包长度——CTR 的随机访问特性使这可行（解密 4 字节不推进计数器，真正的解密在整包收齐后按同一起始计数器重做）。

#### 3.4.1 后端一：`aes256-gcm@openssh.com`（RFC 5647）

密钥材料：key 32B + IV 12B（均 §6 推导；`IV = HASH(...) 前 12 字节`）。

```
IV 拆分：fixed(4B) || invocation_counter(8B BE)   // RFC 5647 §7.1
         初值 = 完整 12 字节派生 IV（字母 A/B）：fixed = iv[0:4]，
         invocation_counter = iv[4:12]（派生所得，非 0），每包 +1
AAD      = 明文 packet_length（4 字节）          // RFC 5647 §7.2
tag      = 16 字节，附于密文之后（占 MAC 槽位）
整包     = packet_length(4, 明文) || enc_content(m) || tag(16)
enc_content = AES-256-GCM(key, iv, aad) 作用于 padding_length || payload || padding
```

- 加解密经内置 `aes_256_gcm_encrypt` / `aes_256_gcm_decrypt`（一次调用处理整包，零拷贝）；
- padding 对齐块大小 16（AES 块长；以 M1 互通实测复核，见 [00](00-总览与架构.md) R13）；
- **invocation_counter 初值 = 派生 IV 的后 8 字节（非 0）**：RFC 5647 §5.1 将 Initial IV 定为 `HASH(K‖H‖"A"/"B"‖session_id)` 的 12 字节，§7.1 将其拆为 4 字节 fixed + 8 字节 invocation counter，计数器从派生值起算、每包 +1（与 OpenSSH `crypt_gcm` 一致）。~~早期草稿曾误记「初值 0 / 0-or-1 分歧」~~——该分歧不存在，已于 2026-10-31 依 RFC 5647 原文与 OpenSSH 实现校正；
- 每方向独立 nonce（C2S 用字母 A 的 12B IV、S2C 用字母 B），永不重用；
- GCM 模式下 MAC name-list 协商结果被忽略（无独立 MAC，RFC 5647 §3）。

#### 3.4.2 后端二：`aes256-ctr` + `hmac-sha2-256(-etm)`

密钥材料：key 32B + IV 16B + mac_key 32B。

```
CTR 计数器（每方向）：128-bit 大端，初值 = 推导 IV，按「已加密块数」推进。
实现分工：内置 aes_ctr_crypt(key, iv16, data) 每次调用以给定 iv 为起始计数器
加密整段 data（跨平台纯 C，零拷贝）；亦可用流式 aes_ctr_new/update/close 按方向维持计数器；
.tb 侧维护 CTR 状态并按包推进：

  ctr = [w0, w1, w2, w3]（4 个 32-bit 字，模块级 dict 存放）
  发/收一包：
    iv16 = 编码(ctr)
    密文 = aes_ctr_crypt(key, iv16, data)
    ctr += ceil(len(data) / 16)          // 32-bit 进位链（低位字 +1，溢出向高位进位）

两种包布局（MAC 输入不同，方向决定先后）：

  etm（hmac-sha2-256-etm@openssh.com）：
    整包 = packet_length(4, 明文) || enc_content(m) || mac(32)
    enc_content = CTR(padding_length || payload || padding)
    mac = HMAC-SHA256(mac_key, BE32(seq) || packet_length || enc_content)
          // 先加密后 MAC；收方先验 mac 再解密

  非 etm（hmac-sha2-256，RFC 4253 标准顺序）：
    整包 = enc_packet(4+m) || mac(32)
    enc_packet = CTR(packet_length || padding_length || payload || padding)   // length 一并加密
    mac = HMAC-SHA256(mac_key, BE32(seq) || 明文整包(未加密的 4+1+n+p))
          // MAC 覆盖明文；收方先验 mac 再解密
```

padding 对齐块大小 16。

### 3.5 模块内部状态（示意）

```tabby
var dict C2S = dict_new()    // 客户端→服务端方向（backend/key/iv/ctr/mac_key/seq…）
var dict S2C = dict_new()    // 服务端→客户端方向
var string SESSION_ID = ``   // 首次 KEX 的 H，此后不变（RFC 4253 §7.3）
```

seq 为 32-bit 回绕计数（`seq = (seq + 1) % 4294967296`）。rekey 时两方向状态整体重建（§7）。

## 4. `ssh_transport.tb` — 传输层

### 4.1 版本串与 banner 交换（RFC 4253 §4）

客户端标识（无 comments，避免任何解析歧义）：

```tabby
var string CLIENT_BANNER = `SSH-2.0-TabbyMySSH_1.0\r\n`
```

banner 交换细则：

1. TCP 连接建立后，客户端**立即发送** `CLIENT_BANNER`；
2. 对端 banner 解析（RFC 4253 §4.2）：
   - 格式 `SSH-prot-ver-softwarever [SP comments]`，行尾 CR LF（LF 必需，CR 容忍缺失）；
   - **服务端可在版本行前发送其他行**（如 sshd 的启动横幅）：解析时跳过一切不以 `SSH-` 开头的行；防恶意流：预跳过行数上限 64 行、总字节上限 8KB，超限判协议错误断开；
   - prot-ver 为 `2.0` → 正常；`1.99` → 接受（对端偏好 1.x 但支持 2.0，按 2.0 继续）；`1.x（<1.99）` → **拒绝**，报「服务器仅支持 SSH-1，myssh 不支持」；其他 → 协议错误；
   - banner 行总长上限 255 字节（含 CRLF）；
   - 记录 `V_S`（去 CRLF 的整行）供 exchange hash 使用；我方 `V_C` 为去 CRLF 的 `SSH-2.0-TabbyMySSH_1.0`。
3. banner 交换完成即可收发二进制包（明文块大小 8）。

### 4.2 Binary Packet Protocol（RFC 4253 §6）

明文阶段包布局（NEWKEYS 之前）：

```
偏移   字段              长度    说明
0      packet_length     4       u32，= 1 + payload_len + padding_len（不含自身、不含 MAC）
4      padding_length    1       u8
5      payload           n       消息体（首字节为 msg type）
5+n    padding           p       随机字节，p ≥ 4（明文阶段）
                               使 (4 + 1 + n + p) 为 cipher 块大小（明文阶段 = 8）的倍数
（无 MAC）
```

加密阶段四种包布局（同一逻辑包在两后端 × 两种 MAC 模式下的形态）：

```
A. aes256-gcm@openssh.com（§3.4.1）
   0   packet_length   4    明文
   4   enc_content     m    GCM(key, iv=fixed4||ctr8, aad=明文 length)
   4+m tag             16   GCM tag（占 MAC 槽位；无独立 MAC 字段）

B. aes256-ctr + hmac-sha2-256-etm@openssh.com（§3.4.2）
   0   packet_length   4    明文
   4   enc_content     m    CTR
   4+m mac             32   HMAC-SHA256(mac_key, BE32(seq) || packet_length || enc_content)

C. aes256-ctr + hmac-sha2-256（非 etm）
   0   enc_packet      4+m  CTR 加密（length 一并加密）
   4+m mac             32   HMAC-SHA256(mac_key, BE32(seq) || 明文整包)
```

（D = 明文，见上图。）块大小与密钥材料需求总表：

| cipher | 块大小（padding 对齐） | MAC/tag 长度 | 每方向密钥材料 |
|---|---|---|---|
| 明文（KEX 前） | 8 | 0 | — |
| `aes256-gcm@openssh.com` | 16（仅 body 对齐，length 为 AAD） | 16 | 32B key + 12B IV |
| `aes256-ctr`（+任一 MAC） | 16（`4+packet_length` 对齐） | 32 | 32B key + 16B IV + 32B mac_key |

padding 规则（RFC 4253 §6 / RFC 5647 §7.1，**两后端口径不同**）：

- **明文阶段 / `aes256-ctr`**：`4 + 1 + n + p` 为块大小倍数（length 字段被加密，计入对齐区）；
- **`aes256-gcm@openssh.com`**：`1 + n + p`（= `packet_length`，即被加密的 body）为块大小（16）倍数——length 字段是 AAD 不加密，不参与对齐。RFC 5647 §7.1「the data to be encrypted MUST be padded out to a multiple of the block size」，OpenSSH `cipher.c` 对 GCM 强制 `len % block_size == 0`（`len` 即 body）；
- 通用：`p ∈ [4, 255]`；加密阶段的包 `p ≥ 块大小`（加大熵，对抗已知明文分析）；随机填充字节来自 `crypto_random_bytes`。
- 已于 2026-10-31 连真实 OpenSSH 8.9p1 实测校正：早期实现误将 GCM 也按 `4+packet_length` 对齐，body 非 16 倍数被服务端 `SSH_ERR_INVALID_ARGUMENT` 拒绝断连。

seq number：每方向独立的 32-bit 计数，**从第一个二进制包（明文 KEXINIT）起从 0 计数**，每发/收一包 +1；banner 非二进制包不计；**NEWKEYS 不重置**（含首轮），rekey 亦不清零（RFC 4253 §6.4）。GCM 的 nonce 独立于 seq（见 §3.4.1）；seq 仅 CTR+HMAC 的 MAC 输入用到。

最大包长：接受上限 `MAX_PACKET = 32768 + 1024`（payload ≤ 32KB + 余量；超过即协议错误断开，防内存放大攻击）。

### 4.3 单读者读泵

每连接一个常驻 emit 任务，**独占**该 socket 的全部 `tcp_recv`（单读者铁律）。接收缓冲 `RXBUF`（list）+ 消费游标 `RXPOS`（避免每包从头部物理移除的 O(n²)）；游标超过阈值（1MB）时一次性 `list_slice` 压缩重建（C 级操作）。

```tabby
event ssh_reader_loop(sock_id) :
body:
{
    var int alive = 1
    while (alive == 1) {
        var any chunk = tcp_recv_bytes(sock_id, 1000)
        if (chunk == notfound) {
            // 断线：连接已断 tcp_recv_bytes 返回 notfound（networking.md）——
            // 立即判死，不等 keepalive（§4.9）；notfound 只能存 any（SKILL 约定 2）
            mark_dead(`peer_closed`)             // 立即走 §11.3 断线流程
            alive = 0
        } else {
            var stream s = chunk                  // 此后才安全收窄类型
            var int n = stream_size(s)
            if (n > 0) {
                mutex_lock(MX_RX)
                list_extend(RXBUF, s)
                var int pumped = pump_frames()     // §4.3.1：解出全部整包并派发
                mutex_unlock(MX_RX)
            }
            // 空读（超时给空 stream）= 正常，继续轮询
        }
        alive = TRANSPORT_ALIVE
    }
}
```

读泵语义（networking.md L23）：**超时返回空 stream（正常）、连接已断返回 `notfound`（立即判死）**——`notfound` 赋给具体类型（如 `var stream`）会抛类型错误（SKILL 约定 2），故先以 `var any` 接收、比对后再收窄。

#### 4.3.1 pump_frames：解包与派发（持 MX_RX 调用）

```tabby
function pump_frames() :
{
    var int count = 0
    while (1) {
        var any whole = ssh_crypto.whole_packet_len(S2C, RXBUF, RXPOS)
        if (whole == notfound) { return count }         // 连 length 都不完整，等更多字节
        var int need = whole
        if (list_size(RXBUF) - RXPOS < need) { return count }   // 包未收齐
        var stream pkt = list_to_stream(list_slice(RXBUF, RXPOS, need))
        RXPOS = RXPOS + need
        var any payload = ssh_crypto.open_packet(S2C, pkt)      // 验 MAC/tag + 解密
        if (payload == notfound) {
            transport_fail(`bad_mac_or_decrypt`)                // 协议错误 → 断线
            return count
        }
        dispatch_message(payload)                       // §11.1 派发表
        count = count + 1
        if (RXPOS > 1048576) { compact_rxbuf() }        // 游标压缩（C 级 slice 重建）
    }
}
```

ctr+非 etm 后端的 `whole_packet_len` 内部：缓冲 ≥4 字节时以当前计数器块解出 length 再算整包长（§3.4 peek 说明）。**派发在读泵线程内联执行**（持 MX_RX），channel 队列推送等处理保持 O(小)；需要发送的响应（如 WINDOW_ADJUST、SFTP 补发）在派发内直接调 `send_packet`（获取 MX_TX，锁序恒 `MX_RX → MX_TX`）。

### 4.4 发送路径：锁序与原子性

发送**不在读泵**、不设独立写线程——由调用方线程（主循环/视图/SFTP 补发）直接发送，`MX_TX` 把「seq 分配 + 组包 + 发送」整段串行化（GIL 下两条语句之间可能切换线程，正是 mutex 存在的理由）：

```tabby
function send_packet(payload) :
{
    mutex_lock(MX_TX)                            // 整段临界区：seq 分配→组包→写 socket
    var stream pkt = ssh_crypto.seal_packet(C2S, payload, SEQ_OUT)
    var int rc = tcp_send_bytes(SOCK, pkt)       // tcp_send 保证写完整 buffer（SKILL 约定 19）
    if (rc >= 0) {
        SEQ_OUT = SEQ_OUT + 1
    }
    mutex_unlock(MX_TX)
    if (rc < 0) {
        ssh_conn.mark_dead(`send_failed`)        // 死对端：tcp_send 返回 -1（约定 19）
    }
    return rc
}
```

`TXQ` 队列仅用于两种场景：① KEX 期间到达的「新密钥生效前不可发」的包（§7 暂存）；② 断线后待重发评估的包（v1 直接丢弃并通知上层，不自动重发）。**正常路径零队列、零延迟**。

### 4.5 KEXINIT 字段与算法协商（RFC 4253 §7.1）

SSH_MSG_KEXINIT(20) 字段表：

```
byte   SSH_MSG_KEXINIT(20)
byte[16] cookie                                // crypto_random_bytes(16)
name-list kex_algorithms                       // §3.1 提议
name-list server_host_key_algorithms
name-list encryption_algorithms_client_to_server
name-list encryption_algorithms_server_to_client
name-list mac_algorithms_client_to_server      // AEAD cipher 时忽略（仍需协商成功）
name-list mac_algorithms_server_to_client
name-list compression_algorithms_client_to_server      // v1 仅提议 `none`（zlib 能力已内置，压缩路径留待后续里程碑）
name-list compression_algorithms_server_to_client
name-list languages_client_to_server           // 恒空
name-list languages_server_to_client           // 恒空
boolean first_kex_packet_follows
uint32  0（保留）
```

协商算法（RFC 4253 §7.1）：**每一类取「客户端列表中第一个也出现在服务端列表中」的名字**（客户端列表优先序）。无交集 → 协商失败，按 [00](00-总览与架构.md) §6.4 的格式输出双方算法清单后断开。压缩协商到 `none` 之外 → 失败（v1 仅提议 `none`，未启用 zlib 压缩路径；zlib 能力已内置，见 [05](05-Tabby需求说明.md) 第 8 条）。

`first_kex_packet_follows`：若对端为 TRUE 且其猜测的 KEX 算法 ≠ 实际协商结果（如对端猜了 DH-group14 而协商到 ecdh-sha2-nistp256），其首个 KEX 包**必须丢弃**（长度按其猜测算法解析或直接按「未知包丢弃到 NEWKEYS」处理——实现上：解析失败即丢弃该包并等待对端 KEX_REPLY；stock OpenSSH 客户端对我们不会走到此分支，服务端不会发 first_kex_follows，此逻辑为完备性实现）。我方恒发 FALSE（我们不做猜测优化）。

### 4.6 错误结构与协商失败报告

传输层错误统一为 dict（经 `ssh_conn` 的连接状态暴露给上层）：

```tabby
// {stage: `banner`|`kexinit`|`kex`|`newkeys`|`auth`|`channel`|`transport`,
//  code:  `ssh1_not_supported`|`no_common_algo`|`bad_mac`|`timeout`|`closed`|...,
//  msg:   人类可读中文,
//  detail: string（算法清单/远端版本等）}
function transport_fail(code) : { ... }
```

协商失败（`no_common_algo`）的 `detail` 填入双方 name-list 对照（[00](00-总览与架构.md) §6.4 示例）。

### 4.7 KEX 状态机与 NEWKEYS 时序

```
WAIT_VERSION ──收对端 banner、发我方 banner──▶ WAIT_KEXINIT
WAIT_KEXINIT ──双发 KEXINIT、协商完成────────▶ KEX_IN_PROGRESS
KEX_IN_PROGRESS ──ECDH_INIT/REPLY、验签通过──▶ WAIT_NEWKEYS
WAIT_NEWKEYS ──发出 NEWKEYS 且收到对端 NEWKEYS──▶ ESTABLISHED
ESTABLISHED ──流量/时间触发 rekey────────────▶ REKEYING ──（同 KEX_IN_PROGRESS 起的重协商子流程）──▶ ESTABLISHED
```

要点：

- NEWKEYS(21) 双向：**发出 NEWKEYS 后，本方向后续包立即用新密钥**；**收到对端 NEWKEYS 后，对端方向后续包用新密钥解密**（RFC 4253 §7.3）。两个方向的切换时刻相互独立；
- KEX 报文（KEXINIT/KEX_ECDH_*）本身用**当前（旧）密钥**保护（rekey 场景）或明文（首轮）；
- REKEYING 期间到达的用户数据包正常解密派发（旧密钥继续到对端 NEWKEYS 为止）；本端在收到对端 NEWKEYS 前**暂缓发送用户数据**（入 TXQ，§4.4），避免「我用新密钥发、对端还在等旧密钥」的窗口错位——这是比 RFC 要求更保守的简化（RFC 允许继续用旧密钥发直到自己发 NEWKEYS）；
- 状态非法跃迁（如 ESTABLISHED 下收到 KEXINIT 未发起 rekey）→ 协议错误断开。

### 4.8 rekey 触发与流程

触发条件（任一）：发送+接收累计流量 ≥ 1GB（RFC 4253 §9 的保守建议；GCM 下按时 rekey 同时缓解 invocation counter 复用风险）或连接时长 ≥ 1 小时（无流量的空闲连接由 keepalive 保活、到点主动 rekey）。

流程：主动方发起新 KEXINIT → 完整 KEX 子流程（§5）→ 新密钥推导**覆盖**方向密钥，但 **session_id 不变**（RFC 4253 §7.3：session_id 仅首轮 KEX 的 H）；流量计数器清零。触发由主循环定时器检查（秒级粒度足够）。

### 4.9 keepalive

主循环每 30 秒发送 `SSH_MSG_GLOBAL_REQUEST`（80）：string `keepalive@openssh.com`、boolean want_reply=TRUE（req_id 记入关联表 §11.2）。响应（REQUEST_SUCCESS 81 / REQUEST_FAILURE 82）到达即清零计数；**连续 3 次无响应判死线** → `mark_dead(`keepalive_timeout`)` → 走 §11.3 断线流程。空闲 TCP 无数据的场景由此兜底（`SO_KEEPALIVE` 不可用，[05](05-Tabby需求说明.md) 第 1 条）。

## 5. KEX 全流程（curve25519-sha256 首选 / ecdh-sha2-nistp256 备选；RFC 8731 / RFC 5656 / RFC 4253 §8）

### 5.1 报文序列

```
C → S  SSH_MSG_KEXINIT                         （§4.5，双方）
S → C  SSH_MSG_KEXINIT
C → S  SSH_MSG_KEX_ECDH_INIT(30)  : string Q_C  // 我方 ECDH 公钥
                                      // nistp256：65B 非压缩点（0x04‖X‖Y，RFC 5656 §3.1）
                                      // curve25519：32B 原始字节（RFC 8731 §3）
S → C  SSH_MSG_KEX_ECDH_REPLY(31) : string K_S  // 服务端主机公钥 blob
                                      string Q_S  // 服务端 ECDH 公钥（同 Q_C 形态规则）
                                      string H_sig // 签名 blob
C      验签（hostkey_verify，按协商主机密钥算法分派，§3.3）
C → S  SSH_MSG_NEWKEYS(21)
S → C  SSH_MSG_NEWKEYS(21)
```

### 5.2 共享密钥与 exchange hash 拼接公式（RFC 4253 §8 + RFC 5656 §4 / RFC 8731 §3）

```
K = ECDH(priv_C, Q_S)                      // 32 字节：
                                           //   nistp256：共享点 x 坐标（内置 ec_p256_ecdh）
                                           //   curve25519：X25519 输出（内置 x25519_ecdh，跨平台纯 C）

H = SHA-256( string(V_C) || string(V_S) ||
             string(I_C) || string(I_S) ||
             string(K_S) ||
             string(Q_C) || string(Q_S) ||
             mpint(K) )
```

每一项都带 SSH string 长度前缀（`I_C`/`I_S` 为**对方实际收到的整条 KEXINIT 报文载荷**，含 cookie——不是重编码；实现上直接取解析时的原始 payload 字节）。`K` 按 mpint 编码（§2.3：剥离前导零、最高位为 1 时补 `0x00`）。H 为 32 字节。

**session_id = 首轮 KEX 的 H**，锁定后永不再变（rekey 的新 H 只用于新密钥推导，不更新 session_id——RFC 4253 §7.3）。

### 5.3 主机密钥验签（RFC 5656 §5 / RFC 8709 / RFC 8332）

K_S 与 H_sig 均为「string(algo) || string(算法相关负载)」结构，algo ∈ 白名单四种之一：

| algo（协商结果） | K_S 负载 | H_sig 负载 | 验签（ecdsa / ed25519 / rsa 全部内置，跨平台纯 C） |
|---|---|---|---|
| `ecdsa-sha2-nistp256` | string(`nistp256`) ‖ string(Q 65B 非压缩点) | string(r mpint) ‖ string(s mpint)（RFC 5656 §3.1.2，无 DER 包裹） | 内置 `ec_p256_verify(Q65, msg=H, sig64)`（跨平台纯 C；语义 ECDSA(SHA-256(H))，RFC 5656 §6.2.1/§4；wire 侧 raw 64B r‖s ↔ mpint 转换见 §2.3） |
| `ssh-ed25519` | pub 32B | sig 64B = r‖s（RFC 8709） | 内置 `ed25519_verify(pub32, msg=H, sig64)`（跨平台纯 C） |
| `rsa-sha2-256` | string(e mpint) ‖ string(n mpint)（RFC 4253 §6.6 ssh-rsa 布局；**K_S 内 algo 恒为 `ssh-rsa`**，RFC 8332 §3.1） | PKCS#1 v1.5 签名（RFC 8332 §3，SHA-256） | 内置 `rsa_verify(key, msg=H, sig, `sha256`)`（跨平台纯 C）；**摘要算法取 H_sig 的 algo，不取 K_S 的 algo** |
| `ssh-rsa`（遗留） | 同 `rsa-sha2-256`（RFC 4253 §6.6） | PKCS#1 v1.5 签名，摘要为 **SHA-1**（RFC 4253） | 内置 `rsa_verify(key, msg=H, sig, `sha1`)`（跨平台纯 C）；仅为兼容 dropbear < 2020.79 等只提供 ssh-rsa 的老服务器，提议时置末位 |

统一流程：

```
1) 解析 K_S → algo；algo ∉ 白名单 → 防御性断开（协商本不该到这）
1b) H_sig 的 algo 必须等于协商的主机密钥算法（RFC 8332 §3），不符 → hostkey_algo_mismatch 断开
    （RSA 公钥 blob 的 algo 恒为 ssh-rsa，故只能拿 sig blob 的 algo 与协商值比对；
     2026-12-04 修复：曾误以 K_S algo 分派 RSA 摘要，协商 rsa-sha2-256 时恒走 SHA-1 致验签必败）
2) 验签失败 → 断开并报「主机签名验证失败」（中间人篡改或实现错误的分界留给调试日志）
3) 验签通过后进入 known_hosts 校验（§8.3），两步独立：先验签、后验信任
```

### 5.4 NEWKEYS 时序与密钥切换

验签通过 → 推导新密钥（§6）→ 发 NEWKEYS → 本方向立即用新密钥（§4.7）→ 收对端 NEWKEYS → 对端方向切换。此后先发 SERVICE_REQUEST(5) 等 SERVICE_ACCEPT(6)，再进入 USERAUTH（§9.1）。

## 6. 密钥推导公式汇总（RFC 4253 §7.2）

设 HASH = SHA-256（ecdh-sha2-nistp256 与 curve25519-sha256 套件均指定 SHA-256），K 为 mpint 编码字节、H 为 exchange hash、SID 为 session_id：

```
K1(X) = HASH(K || H || X || SID)            // X 为单字母 "A".."F"
K2    = HASH(K || H || K1)                  // 扩展不带 SID（RFC 4253 §7.2 原文）
K3    = HASH(K || H || K2)（依需）
所需材料 = K1 || K2 || K3 ... 按序截取
```

六个方向字母与用途：

| 字母 | 用途 | 长度（按 cipher） |
|---|---|---|
| A | IV（cipher key，C→S 初始向量） | gcm：12B；ctr：16B |
| B | IV（S→C） | 同上 |
| C | cipher key（C→S） | gcm/ctr：32B |
| D | cipher key（S→C） | 同上 |
| E | MAC key（C→S） | hmac-sha2-256 系：32B；hmac-sha1 系：20B（仅 ctr 后端使用；AEAD 不取） |
| F | MAC key（S→C） | 同上 |

```tabby
function kdf_derive(k_mpint, h, session_id, cipher_name, mac_name) :
{
    // → dict {iv_c2s, iv_s2c, key_c2s, key_s2c, mac_c2s, mac_s2c, mac_len}
    // 按表取 K1/K2 拼接截取；mac_name 决定 E/F 长度（gcm 传 `` 忽略）
}
```

注意 K/H 进 hash 时的形态：`K || H` 中的 K 为 **mpint 编码字节**（即 §5.2 拼接中的同一编码，带长度前缀；此处指编码后的内容字节串参与拼接——实现为 `stream_concat` 的输入序列：`mpint_bytes(K) || H || X || SID`）。

## 7. rekey 流程与状态机

（触发条件与保守发送窗口见 §4.8；状态机图见 §4.7。）补充实现要点：

1. rekey 由任意一方发起（我方定时器或对端 KEXINIT 到达皆可进入 REKEYING）；
2. REKEYING 期间**拒绝新的用户层发送**（入 TXQ 暂存），KEX 报文照常收发；
3. 双 NEWKEYS 交换完成后 flush TXQ（顺序按入队序，seq 连续）；
4. 新一轮 KEXINIT 的 cookie/临时密钥全部重新随机（`crypto_random_bytes`）；
5. 流量阈值触发点检查放在主循环（读流量计数只增不减，避免锁竞争）。

## 8. `ssh_keys.tb` — 私钥 / known_hosts / 公钥 blob

> **实现现状（M2，2026-10）**：`ssh_keys.tb` 已实现并通过单测（`testcase/test_keys.tb` 56 项全绿）与真机 publickey 免密登录验收（`testcase/test_keys_live.tb`）：openssh-key-v1 解析/序列化（cipher=none 与 aes256-ctr+bcrypt 有口令）、ed25519/ecdsa-sha2-nistp256 keygen（RSA 无内置 keygen，仅支持导入解析）、公钥 blob 解析、SHA256 指纹、known_hosts 匹配/@revoked/[host]:port/TOFU 追加、authorized_keys 行生成。产出密钥 dict `{keytype, algo, blob, priv, pub, comment}` 交 `ssh_auth.auth_run` 消费。

### 8.1 openssh-key-v1 私钥格式逐字段（openssh-key-v1，OpenSSH PROTOCOL.key）

```
-----BEGIN OPENSSH PRIVATE KEY-----
<base64 行，解码后：>
偏移  字段                类型        校验/说明
0     "openssh-key-v1\0"  magic+0     14 字符 + NUL，共 15 字节；不符 → 拒绝
15    ciphername          string      白名单：`none`（明文）/ `aes256-ctr`（有口令，§8.2）；其他 → 拒绝
      kdfname             string      白名单：`none`（对应 cipher=none）/ `bcrypt`（对应有口令，§8.2）；其他 → 拒绝
      kdfoptions          string      none：空；bcrypt：`{ salt string, rounds u32 }`
      number_of_keys      u32         v1 仅接受 1（多 key 文件取第一个并警告）
      pubkey              string      公钥 blob（§8.4 解析校验）
      encrypted_section   string      cipher=none 时即明文私钥段；cipher=aes256-ctr 时为密文，解密后同构（§8.2）
-----END OPENSSH PRIVATE KEY-----

明文私钥段内部（cipher=none，结构随 keytype 分三形）：
      checkint            u32
      checkint            u32         必须与上一个相等，否则「密钥文件损坏」
      keytype             string      白名单：`ecdsa-sha2-nistp256` / `ssh-ed25519` / `ssh-rsa`
                                     （rsa-sha2-256 用户密钥的容器 keytype 为 `ssh-rsa`，
                                      签名算法按 RFC 8332 协商为 rsa-sha2-256）
                                     其他（sk-ed25519、ECDSA 其他曲线等）
                                     → 「不支持的密钥类型，见 docs/05 第 7 条」

      — keytype = ecdsa-sha2-nistp256 —
      curve               string      必须 `nistp256`
      Q                   string      65B 非压缩公钥点（0x04‖X‖Y）
      D                   mpint       私钥标量（32B 定长场景，wire_take_mpint32 兼收）
      comment             string      保留显示
      padding             1,2,3,…     逐字节递增至对齐 8

      — keytype = ssh-ed25519 —
      pk                  string      32 字节；须 == sk 的后 32 字节
      sk                  string      64 字节 = seed(32) || pk(32)；签名只用前 32 字节 seed
      comment             string      保留显示
      padding             1,2,3,…     逐字节递增至对齐 8

      — keytype = ssh-rsa —
      n / e / d / iqmp / p / q  mpint  各为字节串（无 bigint 运算需求——签名与验签
                                        全部交内置 rsa_sign/rsa_verify，.tb 只做搬运与组装）
      comment             string      保留显示
      padding             1,2,3,…     逐字节递增至对齐 8
```

### 8.2 私钥形态支持范围（含有口令）

**支持形态**：

1. openssh-key-v1 `cipher=none`（上节，三种 keytype）；
2. **openssh-key-v1 `cipher=aes256-ctr` + `kdf=bcrypt`（有口令）**——用内置 `bcrypt_pbkdf(口令, salt, rounds, 48)` 派生：前 32 字节 = AES-256 密钥、后 16 字节 = CTR 初始计数器；`aes_ctr_crypt(key, ctr_iv, encrypted_section)` 解出私钥段，开头两个 4 字节 `checkint` 相等说明口令正确（与 OpenSSH 逐字节一致，`rounds` 取自 kdfoptions，`ssh-keygen -a` 默认 16）；
3. 明文 PEM：`-----BEGIN RSA PRIVATE KEY-----`（PKCS#1）与 `-----BEGIN EC PRIVATE KEY-----`（SEC1，P-256）——DER/ASN.1 解析在 `.tb` 内实现（TLV 结构定长解析，仅搬运字节、无数学运算；RSA 材料交内置 `rsa_sign` 做 rsa-sha2-256 签名，EC 材料转 openssh 内部形态后交内置 `ec_p256_sign`）。PKCS#8（`BEGIN PRIVATE KEY`）可经内置 `rsa_import_pkcs8` 导入，列后续版本。

**口令错误处理**（解密后 checkint 不一致）：

```
→ 报「私钥口令错误」，错误码 `passphrase_mismatch`
→ 不静默跳过、不尝试任何降级；可提示用户重试
```

> 历史：旧版本曾因无 `bcrypt_pbkdf`（CNG 无 Blowfish、OpenSSL 3.x legacy provider 默认禁用）而拒绝有口令私钥；现 Tabby v1.0.0 已内置 `bcrypt_pbkdf`（`testcase/probe.tb` 实测 OK），该限制已解除（[05](05-Tabby需求说明.md) 第 18 条已解决）。

> **口令来源（M7）**：`ssh_conn.conn_connect` 载入 `-i`/identity 私钥时，把 `cfg.key_passphrase` 传给 `keys_load_private(path, passphrase)` 解密加密私钥（原写死空口令，无法解密 aes256-ctr 私钥）；`key_passphrase` 来自 config.json `servers` 条目的可选字段，由连接管理器（[02](02-终端交互层设计.md) §11.4）新建/编辑时写入（明文落盘，用户选定策略）。无私钥或 publickey 失败时回退交互口令提示（§9.3）。

任何一步解析失败 → 明确错误码（格式损坏 / 不支持类型 / 口令错误），**不静默跳过**。加载成功的密钥在内存中保留原始材料（string）；不落盘缓存任何派生材料。

### 8.3 known_hosts 行格式与 TOFU（RFC 4251 §4.3 之外的 OpenSSH 惯例）

行格式（空行与 `#` 注释行跳过）：

```
[marker] hostpatterns keytype base64(pubkey blob) [comment]
marker        : `@cert-authority` | `@revoked`（无 marker 为普通行）
hostpatterns  : 逗号分隔；`*` 通配；非 22 端口写作 `[host]:port`；可含 `!` 取反
hashed        : `|1|salt_b64|hmac_sha1_b64`（整行主机部分哈希化）
keytype       : `ecdsa-sha2-nistp256` / `ssh-ed25519` / `rsa-sha2-256` 等
```

v1 处理规则（明确的降级矩阵，见 [00](00-总览与架构.md) R6）：

| 条目形态 | 行为 |
|---|---|
| 普通行、keytype ∈ {`ecdsa-sha2-nistp256`, `ssh-ed25519`, `rsa-sha2-256`} | 正常匹配：主机名/`[host]:port` 命中后逐字节比对 blob（与服务端实际协商的 keytype 一致才参与比对） |
| 普通行、其他 keytype | 不匹配（白名单外算法；我方协商不会产生） |
| `@revoked` 行命中 | **拒绝连接**，报「主机密钥已被撤销」 |
| `@cert-authority` 行 | 忽略（v1 不支持证书主机密钥） |
| hashed `|1|` 行 | 正常匹配：`base64_encode(hmac_sha1_bytes(base64_decode(salt), hostpattern)) == hash` 命中后走与普通行相同的 keytype/blob 比对（含 `@revoked` / `[host]:port` 形态）。2026-12-04 起支持——VM `hmac_sha1` 缺陷已修复（RFC 2202 验值，[05](05-Tabby需求说明.md) 第 7 条顶部横幅）；此前为「跳过并警告一次」 |

TOFU（Trust On First Use）流程：

```
连接时拿到服务端 K_S：
1) 指纹 = `SHA256:` + base64(sha256_bytes(K_S)) 去尾部 `=`     // 显示用
2) 遍历 known_hosts：
   命中且 blob 相等        → 通过
   命中且 blob 不等        → 红色警告「主机密钥已变更」（可能的中间人），默认拒绝，
                             显式确认后允许（记录用户选择）
3) 未命中                  → 显示指纹 + 主机信息，提示确认（yes/no）：
   yes → 追加行 `<hostpattern>\t<协商的 keytype>\t<base64 blob>\tmyssh-tofu`
         （hostpattern：port==22 用 host，否则 `[host]:port`）
   no  → 放弃连接
```

known_hosts 路径：`~/.ssh/known_hosts`（读取）+ 追加写入；测试环境用 `~/.myssh/known_hosts.test`（[00](00-总览与架构.md) §8.5）。读取侧明文与 hashed 行均支持；**写入侧（TOFU 追加）恒为明文主机名**，不做哈希化（与 OpenSSH `HashKnownHosts yes` 的产物互读兼容）。

### 8.4 公钥 blob 解析（检查串格式）

```tabby
function keys_parse_public_blob(blob) :
{
    // → dict {algo, pub} | notfound
    // string algo；白名单三种：
    //   ecdsa-sha2-nistp256 → pub 为 {curve: `nistp256`, q: 65B 点}
    //   ssh-ed25519         → pub 为 32B
    //   rsa-sha2-256        → pub 为 {e: mpint, n: mpint}（RFC 4253 §6.6 布局）
    // 长度/形态校验后返回
}
function keys_fingerprint(blob) :
{
    // → `SHA256:<base64 去填充>`，显示用
}
```

公钥文件（`~/.ssh/id_*.pub`，`<algo> <base64> <comment>` 格式）与私钥内嵌 pubkey 双路加载，优先私钥内嵌值（自洽性校验后使用）。

## 9. `ssh_auth.tb` — 用户认证（RFC 4252）

### 9.1 状态机总览

```
（NEWKEYS 后）SERVICE_REQUEST 前置态（RFC 4252 §5）
   │ SSH_MSG_SERVICE_REQUEST(5)（service=`ssh-userauth`）
   ▼
 SERVICE_ACCEPT(6) ──→ 进入认证流程（以下）
   │（其他响应 → 协议错误断开）
   ▼
AUTH_NONE 探测
   │ SSH_MSG_USERAUTH_REQUEST(method=`none`)
   ▼
 SUCCESS(52) ──── 不可能（none 极少直接成功；若成功视为已认证）
   │ FAILURE(51)
   ▼
AUTH_PK（publickey 两步）
   │ 查询（sig_flag=FALSE）→ PK_OK(60) → 签名发送（sig_flag=TRUE）
   │            ↘ FAILURE(51)：看 name-list
   ▼
AUTH_PASSWORD（若服务端允许且用户已提供口令）
   │ SUCCESS(52) / FAILURE(51)
   ▼
失败重试上限 6 次（对齐 OpenSSH MaxAuthTries 默认）→ 断开并报「认证失败次数超限」
```

NEWKEYS 后**必须先发 SSH_MSG_SERVICE_REQUEST(5)（service=`ssh-userauth`）并等待 SSH_MSG_SERVICE_ACCEPT(6)**，才能发起首个 USERAUTH_REQUEST（RFC 4252 §5：认证协议以 service request 为前置；服务端在 USERAUTH 之前收到其他消息应回 SERVICE_ACCEPT 或断开）。

> **两个 service 字段勿混淆（2026-10-31 校正，真实 OpenSSH 8.9p1 实测）**：`SSH_MSG_SERVICE_REQUEST(5)` 携带的是**要请求的服务名 `ssh-userauth`**（请求进入认证子系统）；而 `SSH_MSG_USERAUTH_REQUEST(50)` 内的 `service` 字段携带的是**认证成功后要启动的下一个服务 `ssh-connection`**。早期本卷两处曾误将 SERVICE_REQUEST 的 service 写作 `ssh-connection`，已更正。

`partial_success=TRUE` 的 FAILURE：视为「当前方法通过但还需更多」（v1 场景为密钥+口令双因素）；按 name-list 继续下一方法，状态机不变。

### 9.2 publickey 两步流程与字节布局（RFC 4252 §7）

第一步（查询，无签名）：

```
byte   SSH_MSG_USERAUTH_REQUEST(50)
string user
string service = `ssh-connection`
string method  = `publickey`
boolean FALSE                    // sig_flag：本包不含签名
string  algo                    // 按用户密钥类型：`ecdsa-sha2-nistp256` / `ssh-ed25519`
                                //               / `rsa-sha2-256`（RSA 密钥统一按 RFC 8332 提议 rsa-sha2-256）
string  pubkey_blob
→ SSH_MSG_USERAUTH_PK_OK(60)     // 服务端接受该密钥（或同名 USERAUTH_SUCCESS）
→ SSH_MSG_USERAUTH_FAILURE(51)   // 该密钥不被接受 → 方法回退
```

第二步（签名）：

```
byte   SSH_MSG_USERAUTH_REQUEST(50)
string user
string service = `ssh-connection`
string method  = `publickey`
boolean TRUE
string  algo                    // 同上
string  pubkey_blob
string  signature                // = string(algo) || string(算法相关签名)

被签数据（RFC 4252 §7）：
  sig_msg = string(session_id) || 上述报文从 byte(50) 起到 signature 字段之前的全部字节
            （即「请求报文副本」，不含最后的 signature string）
签名按 algo 分派（ecdsa / ed25519 / rsa 全部内置，跨平台纯 C）：
  ecdsa-sha2-nistp256 → 内置 ec_p256_sign(d, msg)    // 产出 raw 64B r‖s；签名 blob = string(r mpint) || string(s mpint)（§2.3 转换）
  ssh-ed25519         → 内置 ed25519_sign(seed32, msg)     // 签名 blob = sig64（r||s）
  rsa-sha2-256        → 内置 rsa_sign(key, msg, `sha256`)  // PKCS#1 v1.5 + SHA-256（RFC 8332 §3）；私钥经 rsa_import_pkcs8 载入
```

签名内容包含 session_id 保证签名绑定到当前连接（防重放）。

### 9.3 password 与失败重试

```
byte   SSH_MSG_USERAUTH_REQUEST(50)
string user
string service = `ssh-connection`
string method  = `password`
boolean FALSE                    // 不请求改密
string password
```

失败重试策略：publickey 全部失败后，若 `none`/`publickey` 的 FAILURE name-list 含 `password` 且配置提供了口令（来源二选一：① 交互提示收集，经内置 term_* 行模式收集——**不设 `-W` 类命令行参数**，OpenSSH 的 `-W` 是 stdio 转发语义，不得挪用；② config.json `servers` 条目的 `password` 字段，由连接管理器（[02](02-终端交互层设计.md) §11.4）保存——**明文落盘**，用户选定策略）→ password 尝试一次；再失败进入总次数计数。交互提示收集的口令不落盘；日志记录一律脱敏为 `***`。

## 10. `ssh_channel.tb` — channel 与窗口背压（RFC 4254）

### 10.1 生命周期与本地映射表

```
SSH_MSG_CHANNEL_OPEN(90)          string type, u32 sender_chan, u32 initial_window, u32 max_packet
 → CHANNEL_OPEN_CONFIRMATION(91)  u32 recipient_chan(对端号), u32 sender_chan(我方号),
                                  u32 initial_window, u32 max_packet
 → CHANNEL_OPEN_FAILURE(92)       u32 recipient_chan, u32 reason_code, string desc, string lang
```

模块级映射表（归属 `ssh_conn`，键约定见 [00](00-总览与架构.md) §5.3）：

```tabby
// CHAN[local_id] = {
//   type: `session`, remote: 对端 channel 号, state: `opening`|`open`|`eof`|`closed`,
//   win_out: 对端授予窗口剩余, win_out_max: 对端 max_packet,
//   win_in_granted: 我方授予窗口(2MB), win_in_used: 已送达未消费,
//   rxq: list（事件 dict 队列）, meta: dict（pty/exec 上下文） }
```

我方开 channel 一律提议 `initial_window = 2097152`（2MB）、`max_packet = 32768`（32KB）。

### 10.2 窗口背压算法（RFC 4254 §5.2）

发送方向（受对端窗口约束）：

```tabby
function chan_send_data(chan_id, data) :
{
    // 分片：n = min(剩余, win_out, win_out_max, 32768)
    // win_out == 0 → 不自旋等待：返回 `blocked`，由上层（如 SFTP 补发器）稍后重试；
    //               透传 shell 的按键场景数据量极小，实际不会触顶
    // 每发一片：CHANNEL_DATA(94, u32 recipient, string data)，win_out -= n
    // 收到 WINDOW_ADJUST(93, u32 recipient, u32 add) → win_out += add
}
```

接收方向（我方授予 2MB；**消费驱动 adjust**——应用层从 rxq 消费数据后回报）：

```tabby
function chan_consumed(chan_id, nbytes) :        // 应用层消费后调用
{
    win_in_used = win_in_used - nbytes
    // 不在此处直接发 adjust；累计到半窗（1MB）再一次性发送：
    if (win_in_granted - win_in_used <= 1048576) {
        发 WINDOW_ADJUST(93, recipient, win_in_granted - win_in_used - 1048576)
        win_in_granted = win_in_used + 2097152      // 目标维持 2MB 在途授权
    }
}
```

消费驱动意味着：应用不消费 → 窗口耗尽 → 对端停发（天然流控，内存上界 = 2MB/channel）。CHANNEL_DATA 单片超过我方 `max_packet` 提议 → 协议错误（RFC 4254 §5.2 容忍超发但允许断开；v1 选择容忍到 2MB 上限）。

### 10.3 pty-req 与终端模式位（RFC 4254 §8）

```
byte   SSH_MSG_CHANNEL_REQUEST(98)
u32    recipient
string `pty-req`
boolean want_reply = TRUE
string TERM = `xterm-256color`
u32    cols, rows             // 内容区尺寸（term_size() 总尺寸减去状态栏与 tab 栏
                              // 保留行，按 [02] §5.6 布局计算，如 ROWS-3——见下）
u32    xpix = 0, ypix = 0     // 不携带像素尺寸（内置 term_size() 仅给 cols/rows）
string terminal_modes         // byte opcode + u32 value 序列，TTY_OP_END(0) 结尾
```

**cols/rows 必须用内容区尺寸**（终端总行数减去框架保留行：tab 栏 + 状态栏等，布局计算见 [02](02-终端交互层设计.md) §5.6，如 `ROWS-3`）——远端全屏应用（vim/htop）按 pty 尺寸渲染，若按总尺寸渲染则框架保留行会被远端画面冲刷。框架侧另用 DECSTBM 滚动区域设置（[02](02-终端交互层设计.md) §6.1）作为**二级防护**——仅约束滚动类操作，无法阻止绝对光标定位写保留行；一级防护即 pty 尺寸本身（全屏应用按内容区高度渲染，状态栏天然不被冲刷）。

v1 发送的终端模式子集（默认 ON 的 canonical 模式组，全 1 值；数值为字符的 ASCII）：

| opcode | 含义 | 值 |
|---|---|---|
| 1（VINTR） | 中断字符 | 3（^C） |
| 3（VERASE） | 擦除字符 | 127（^?） |
| 4（VKILL） | 行删除 | 21（^U） |
| 5（VEOF） | EOF | 4（^D） |
| 10（VSUSP） | 挂起 | 26（^Z） |
| 50（ISIG） | 信号解释 | 1 |
| 51（ICANON） | 规范模式 | 1 |
| 53（ECHO） | 回显 | 1 |
| 59（IEXTEN） | 扩展输入处理 | 1 |
| 70（OPOST） | 输出后处理 | 1 |
| 72（ONLCR） | LF→CRLF | 1 |
| 0（TTY_OP_END） | 结束 | — |

（raw 终端语义由远端 PTY 的应用自行切换，如 vim 发 `smcup` 后内核行规则被应用置 raw；客户端不预设 raw。）

window-change：CHANNEL_REQUEST `window-change`、want_reply=FALSE、u32 cols/rows/xpix/ypix（cols/rows 同为**内容区尺寸**，与 pty-req 口径一致）——resize 轮询（[02](02-终端交互层设计.md) §6）检测变化时发送。

### 10.4 请求族与信号分发

| 消息 | 方向 | 语义 |
|---|---|---|
| CHANNEL_REQUEST `shell` | C→S | 开交互 shell（want_reply=TRUE） |
| CHANNEL_REQUEST `exec` + string cmd | C→S | 执行单条命令（agent/scp 用） |
| CHANNEL_REQUEST `subsystem` + string `sftp` | C→S | SFTP 子系统（§12） |
| CHANNEL_REQUEST `signal` + string name | C→S | 无 `SIG` 前缀（`TERM`/`INT`…） |
| CHANNEL_REQUEST `exit-status` + u32 | S→C | 命令退出码 → 记入 meta、通知 rxq |
| CHANNEL_REQUEST `exit-signal` + string/bool/string | S→C | 信号退出（name、core dumped、错误消息） |
| CHANNEL_EOF(96) / CHANNEL_CLOSE(97) | 双向 | eof=不再有数据；close=半关闭。收到 CLOSE 回发 CLOSE，状态置 closed，rxq 推终态事件 |
| CHANNEL_OPEN_FAILURE reason 常量 | — | 1=ADMINISTRATIVELY_PROHIBITED, 2=CONNECT_FAILED, 3=UNKNOWN_CHANNEL_TYPE, 4=RESOURCE_SHORTAGE → 映射中文 |

CHANNEL_DATA(94)：u32 recipient + string data；EXTENDED_DATA(95)：多一个 u32 data_type_code（1=stderr），stderr 独立入 rxq 事件（`kind: `stderr``，shell tab 与 tasks 日志均消费）。

## 11. `ssh_conn.tb` — 连接生命周期与多路复用

### 11.1 派发表

`pump_frames` 解出的 payload 按 msg type 分派（Tabby 无函数指针字典惯例，pgsql 先例为 if-else 链；分派函数集中在一个函数内便于审计）：

| msg type | 分派去向 |
|---|---|
| 1（DISCONNECT） | **连接级终止**：触发 conn_down（reason code + 描述透传 UI，[02](02-终端交互层设计.md) §11.3 `disconnect` 事件）→ 走 §11.3 断线流程；**不得**落入「未识别 type 回 UNIMPLEMENTED」兜底（RFC 4253 §11） |
| 2（IGNORE）/ 3（UNIMPLEMENTED）/ 4（DEBUG）/ 5/6（SERVICE 族） | 忽略（UNIMPLEMENTED 仅记录计数；SERVICE_ACCEPT 在 §9.1 状态机内消费） |
| 20/21/30/31（KEX 族） | ssh_transport KEX 状态机 |
| 50/51/52/60（USERAUTH 族） | ssh_auth 状态机 |
| 80/81/82（GLOBAL_REQUEST 族） | 本方发出的应答关联：keepalive 计数 / tcpip-forward 应答关联（§14.2）；**对端主动发起的 GLOBAL_REQUEST(80)**（如 `no-more-sessions@openssh.com`）：v1 一律回 REQUEST_FAILURE(82)（RFC 4253 §11.4）；`want_reply=FALSE` 时静默忽略（不回任何包） |
| 90/91/92（OPEN 族） | ssh_channel open 结果 / forwarded-tcpip 入站（§14.2） |
| 93/94/95/96/97/98/99/100（CHANNEL 族） | ssh_channel（含 WINDOW_ADJUST 调整 win_out；DATA 入 rxq） |
| 未识别 type（DISCONNECT 等已列 type 除外） | 按 RFC 4253 §11.4 实现要求：发 SSH_MSG_UNIMPLEMENTED(3) 并忽略 |

### 11.2 请求-响应关联表

- 全局请求：`GREQ[n] = {kind: `keepalive`|`tcpip-forward`|`cancel-tcpip-forward`, ts, port?}`，SUCCESS/FAILURE 到达按发出序匹配（SSH 全局请求响应严格按序）；
- channel 请求：`meta[chan].pending_req = `pty-req`...`，SUCCESS(99)/FAILURE(100) 按当前 pending 匹配（单 channel 同时只挂一个 want_reply 请求）；
- 断线时全部表清空、上层收到 `conn_down` 事件。

### 11.3 断线检测与自动重连

死线判定（三判据，任一命中即判死）：①读泵 `tcp_recv_bytes` 返回 `notfound`（§4.3——对端关闭/连接已断，立即判死，不等 keepalive）；②keepalive 连续 3 次无响应（§4.9）；③`tcp_send_bytes` 返回 -1（§4.4）。判定后：

1. 关闭 socket（`tcp_close`）、停读泵（TRANSPORT_ALIVE=0）、清 channel/请求表、上层收 `conn_down`；
2. 自动重连（v1 单连接策略）：退避 1s → 2s → 4s → … 上限 60s；每次重连完整重跑 banner→KEX→auth（初始 TCP 连接用 `tcp_connect(host, port, timeout_ms)` 带超时，避免黑洞地址卡在系统默认 connect 超时 Win~21s/Linux~127s，[05](05-Tabby需求说明.md) 第 14 条已解决）；成功后通知上层「会话已重建」（channel 全部失效，shell tab 提示重开；files/ports/agent 的任务标记为 `interrupted`）；
3. 用户任意按键可中止重连循环。

> **实现现状（M2，2026-10）**：`ssh_transport` 已验证单进程内建立**一条**连接完整可用（KEX→auth→channel/exec→10MB 无撕帧、publickey 免密登录均真机通过）。但**同进程内建立第二条连接必现失败**：第二次 `transport_connect` 的 KEX 能到 `ESTABLISHED`，而发出 NEWKEYS 后首个加密包（SERVICE_REQUEST）后服务端 EOF，reader 置 `peer_closed`、`alive=0`。已排除 publickey 逻辑、服务端限流、crypto 密钥残留（两次连接 seq/cipher/mac 完全一致、hostkey 验签成功证明 KEX 正确）；根因指向连接生命周期——旧 reader 事件与 socket fd 复用/未彻底释放。故本节的**自动重连（第 2 条）尚未可用**，须待 `ssh_conn` 落地时先修复：保证旧 reader 已退出且旧 fd 不被新连接复用后再 `connect`（并让 `transport_connect` 复位 `error_code` 等残留字段）。当前 publickey 真机验收（`testcase/test_keys_live.tb`）以**独立进程各建一条连接**（install / login 两阶段）规避此限制，契合真实 CLI 每次调用仅一条连接的形态。

> **修复现状（M7，2026-11）**：上述「同进程二次连接必现失败」的根因已定位为 `ssh_transport` 读泵的**生命周期缺陷**，与 SSH/加密/服务端无关，并已修复。三个成因：①`transport_reader` 在启动时把 `sock` 抓进局部变量、循环条件用**模块级共享**的 `CONN.alive`；②`transport_connect` 一进来就把 `alive` 重置为 1，而 `transport_close` 只置 `alive=0`+`tcp_close`、**不 join 旧 reader**；③`tcp_close` 后 socket 槽位(fd)会被下一次 `tcp_connect` 复用。于是二次连接时旧 reader 仍阻塞在旧 fd 上，`alive` 又被新连接置 1 → 旧 reader 被「复活」，与新 reader 同时读同一(复用后的) socket（违反单读者约定、撕碎字节流），或旧 reader 收到 `notfound` 反手把新连接的 `alive` 清 0 → 服务端首包后 EOF。**修法**（落在 `ssh_transport.tb`）：给 `CONN` 增 `gen`（连接代次，每次 connect/close 自增）与 `reader_gen`（在世 reader 服务的代次，-1 表示无 reader）；`transport_reader(mygen, sock)` 改由 emit **传参**固定 fd、循环守卫改为 `gen == mygen`、收 `notfound`/代次变化即 `break` 且**只在仍持有当代时**才动 `alive`/`rxbuf`；`transport_close` 与 `transport_connect` 均先自增 `gen` 再 `transport_join_reader()`（等 `reader_gen` 回到 -1，上限 2500ms）后才 `tcp_close`/`tcp_connect`，杜绝 fd 复用时旧 reader 仍在读。**验证**：`testcase/test_reconnect_race.tb` 用纯 TCP loopback（无 SSH）复刻该模式——buggy 组稳定复现丢包/双 reader（`MAX_ACTIVE>=2`），fixed 组（即生产采用的代次守卫+join）0 丢包、`MAX_ACTIVE` 恒为 1；离线全量回归 23 套 2249 项全绿。注：本节第 2 条的**自动重连退避循环**仍未在 `ssh_conn` 接线（连接失败进离线页由用户按 `r` 手动重试，`main_retry` 走同进程二次 `conn_connect`，现已可用）。

### 11.4 v1 单连接单实例

`ssh_conn` 模块级只维护一个 CONN dict（socket/状态/计数器）；连接表结构按多连接设计（conn_id 键），但 v1 恒为 conn_id=1——为 v2 多会话留出数据结构余量，不做 UI。

## 12. `sftp.tb` — SFTPv3（draft-ietf-secsh-filexfer-02）

> **实现现状（M4，2026-11）**：`sftp.tb` 已落地为纯 `.tb`（依赖 ssh_wire/ssh_channel/ssh_transport/tasks），§12.1–12.4 全部实现：包编解码/分帧器（一包跨多 DATA / 一 DATA 含多包）/同步 op（REALPATH/OPENDIR/READDIR/STAT/LSTAT/REMOVE/MKDIR/RMDIR/RENAME/CLOSE）+ READ/WRITE 流水线（PENDING 按 request_id 匹配、乱序 DATA 入 RCVPOOL 按 offset 重组、从 FLUSHED 起连续块按序 append、refill 维持 64 outstanding、chan_consumed 背压、句柄预算 ≤32 活跃超出排队、STATUS EOF → finish、短读补发剩余区间不判 EOF）。**缺口调整**：①无本地权限 stat → 上传 ATTRS **省略 PERMISSIONS 位**（服务器默认 umask，§12.2「PERMISSIONS 从本地 stat 取」调整为此）；②无 `file_rename` → 下载**直写目标名**（首块 `file_write_stream` 截断、后续 `file_append_stream`、取消/失败 `file_delete` 删半成品）；③无增量 sha256 句柄 → 传输完成后 `file_read_stream` 整读 + `sha256_bytes` 一次性校验（验收/收尾非热路径）。另加软暂停 `sftp_set_paused(task,flag)`（refill 守卫停止补发新请求、已发请求仍完成，支撑 view_files `p` 键）。发送原子性：`sftp_send_body` 预检对端窗口 < 整包则返回 -2 不发送（避免 chan_send_data 发半包破坏分帧）；上传在 `file_read_chunk` 前预检窗口。离线单测 `test_sftp` 180 项全绿（编解码往返/分帧边界/longname 回退解析/流水线状态机全 mock，含短读补发用例）；真机 `test_sftp_live`（100MB 双程哈希一致）已在测试服务器实跑通过（下载受链路带宽 ~100KB/s 限制约 17min、非程序问题）。**READ 短读修正**：原 `if (ds < len)` 一旦返回字节 < 请求长度即置 `eof=1` 并截断 `size`，但 SFTPv3 允许中途短读，会静默截断大文件致哈希不一致；改为 `sftp_reread(off+ds, len-ds)` 补发剩余区间、仅 `STATUS=SSH_FX_EOF` 为唯一终止信号。

### 12.1 包格式与子系统初始化

```
SFTP 包（作为 channel data 的 payload）：
u32 length      // 从 type 起到包尾（不含 length 自身）
byte type       // op 码
u32 id          // 请求 id（INIT/VERSION 除外）；响应按 id 关联
... op 相关字段
```

初始化：open channel(type=session) → CHANNEL_REQUEST `subsystem`=`sftp` → 发 INIT(1, version=3) → 收 VERSION(2)。**SFTP 响应与请求之间允许乱序完成**（OpenSSH sftp-server 流水线响应可乱序），必须按 request id 匹配（§12.3 的乱序匹配表）；**id 复用须先收到旧响应**（PENDING 表无空位时不发新请求——64 outstanding 上限即由此而来）。

### 12.2 op 请求/响应字段表（v1 实现集）

| type | op | 请求字段 | 响应 |
|---|---|---|---|
| 1 | INIT | u32 version=3 | VERSION(2)：u32 version |
| 3 | OPEN | string path, u32 pflags, ATTRS | HANDLE(102)：string handle；或 STATUS(101) |
| 4 | CLOSE | string handle | STATUS |
| 5 | READ | string handle, u64 offset, u32 len | DATA(103)：string data；或 STATUS(EOF) |
| 6 | WRITE | string handle, u64 offset, string data | STATUS |
| 7 | LSTAT | string path | ATTRS(105) |
| 10 | FSETSTAT | string handle, ATTRS | STATUS |
| 11 | OPENDIR | string path | HANDLE |
| 12 | READDIR | string handle | NAME(104)：u32 count, (string filename, string longname, ATTRS)*；EOF 用 STATUS |
| 13 | REMOVE | string path | STATUS |
| 14 | MKDIR | string path, ATTRS | STATUS |
| 15 | RMDIR | string path | STATUS |
| 16 | REALPATH | string path | NAME（一条） |
| 17 | STAT | string path | ATTRS |
| 18 | RENAME | string old, string new | STATUS |

pflags：READ=0x01、WRITE=0x02、APPEND=0x04、CREAT=0x08、TRUNC=0x10、EXCL=0x20。
ATTRS：u32 flags + 条件字段——SIZE(0x1:u64)、UIDGID(0x2:u32,u32)、PERMISSIONS(0x4:u32)、ACMODTIME(0x8:u32,u32)、EXTENDED(0x80000000)。上传保留权限位（PERMISSIONS 从本地 stat 取）。

STATUS(101)：u32 id, u32 code, string msg, string lang——错误码映射（filexfer-02 §7）：

| code | 名称 | myssh 提示 |
|---|---|---|
| 0 | OK | （成功） |
| 1 | EOF | 读到末尾（非错误的内部信号） |
| 2 | NO_SUCH_FILE | 文件或目录不存在 |
| 3 | PERMISSION_DENIED | 权限不足 |
| 4 | FAILURE | 服务器端操作失败（附远端 msg） |
| 5 | BAD_MESSAGE | 协议报文错误（v1 视为 bug，断子系统会话） |
| 6/7 | NO_CONNECTION / CONNECTION_LOST | 连接丢失（升级为断线处理） |
| 8 | OP_UNSUPPORTED | 操作不被支持 |

### 12.3 流水线 READ/WRITE（64 outstanding × 32KB = 2MB in-flight）

**乱序匹配表**：`PENDING[req_id] = {kind, offset, ts}`（dict + mutex，读写都在读泵派发路径，天然单线程访问）。

下载（READ 流水线 + 按序 flush）：

```tabby
// 读泵派发内联伪码（持 MX_RX；发送经 send_packet 取 MX_TX，锁序合法）
function sftp_on_response(pkt) :
{
    if (pkt.type == 103) {                        // DATA
        var any pend = dict_get(PENDING, pkt.id)
        dict_remove(PENDING, pkt.id)
        // 乱序到达不能直接 append（本地句柄只读、file_append_stream 仅顺序追加）
        // → 入重组池，按 offset 排序 flush：
        dict_set(RCVPOOL, pend.offset, pkt.data)
        sftp_flush_ordered(task_id)               // 从 FLUSHED 指针起连续块依次 append
        // 重组池内存上界 = in-flight 2MB（窗口即背压），永不整文件驻留内存
        sftp_refill_reads(task_id)                // 补发：维持 64 outstanding
        ssh_channel.chan_consumed(chan_id, pkt.size)
    } else if (pkt.type == 101 && pkt.code == 1) { // EOF
        sftp_finish(task_id)                       // 尾部 flush + CLOSE + 哈希校验
    }
}
```

上传（WRITE 流水线）：本地 `file_open` + `file_read_chunk(h, 32768)` 顺序读 → WRITE 请求流水线发出（在飞 ≤64 未确认）；STATUS 确认后推进确认游标；任一 WRITE 失败 → 任务失败（v1 不做单块重传，整体重试由用户发起——简化取舍）。传输完成发 CLOSE。

句柄预算注意：本地 `file_open` 句柄池 64（`builtins/filesystem.md`），**同时活跃的传输任务数上限 32**（每任务 1 本地句柄 + 余量留给日志/配置），超出排队。

### 12.4 目录浏览与 longname 解析

READDIR 的 NAME 响应含 `longname`（`drwxr-xr-x 1 root root 4096 Jan 1 12:00 name`）。files tab 显示列（名称/大小/权限/修改时间）从 **ATTRS**（结构化）取，longname 仅作 ATTRS 缺字段时的回退解析（`str_split` 按空白切，文件名含空格时按「最后 N 列是 size/date」逆向取——解析失败显示原名）。REALPATH(".") 取得规范当前目录。

## 13. `scp.tb`（可选，低优先）

exec 式协议（OpenSSH 历史行为，SFTP 之外的兜底）：

```
上传：exec `scp -t <remote_path>` → 收确认 0 → 发 `C<mode> <size> <name>\n` → 收确认 →
      流式发数据 → 发 `\0` → 收确认
下载：exec `scp -f <remote_path>` → 发确认 0 → 收 `C...` 头 → 发确认 → 收 size 字节 → 发确认
```

v1 里程碑原不排期；**按用户要求已纳入 M4 并实现**（`scp.tb`，依赖 ssh_channel/ssh_transport/tasks）。同步阻塞单传输（兜底路径，不做流水线；自有 SCP_RX 缓冲 + 单读者 transport_recv_msg）；发送按窗口预检分块避免半包。纯函数 `scp_build_c_header`/`scp_parse_c_header`（容错尾部 `\r`/`\n`、name 保留内部空格）+ `scp_parse_octal` + `scp_basename`；上传 mode 固定 `0644`（无本地权限 stat）；下载首块 `file_write_stream` 截断、后续 `file_append_stream`、失败 `file_delete`。离线单测 `test_scp` 40 项全绿（纯函数往返 + mock 确认时序 + 下载错误字节 `\1`）。**v1 单文件、不支持通配/递归**；真机 exec 传输属兜底可选跑。

### 13.1 `shfs.tb` — shell 兜底文件后端（无 SFTP / 无 scp 二进制）

**动机**：安卓 dropbear 既不带 `sftp-server` 子系统，其 `toybox`/`busybox` 通常也**没有 `scp` 二进制**，故 §12 的 SFTP 与 §13 的 scp 两条路径都失效。`shfs.tb` 只依赖远端 **POSIX-ish shell**（安卓 `/system/bin/sh`=mksh）的 `ls`/`cat`/`mkdir`/`rm`/`rmdir`/`mv` 与重定向、`cd&&pwd`——这些 dropbear shell 已验证可用。所有远端路径经 `shfs_quote`（POSIX 单引号包裹 + 内部 `'`→`'\''`）转义后拼进命令，**不经 pty**（exec 通道原始 stdout，字节透传，二进制安全）。

```
浏览：exec `ls -l -a '<dir>'`     → shfs_parse_ls 容错解析长格式
规范路径：exec `cd '<dir>' 2>/dev/null && pwd`（失败回退原 dir）
下载：exec `cat '<remote>'`        → 收原始 stdout，首块 file_write_stream 截断、后续 file_append_stream
上传：exec `cat > '<remote>'`      → 按窗口背压流式发 → 文件发完 chan_send_eof → 收 exit-status
建/删/移：exec `mkdir`/`rm`/`rmdir`/`mv '<a>' '<b>'`
```

**架构对齐**（严格套用单读者铁律）：同步 op（ls/mkdir/rm/mv/realpath）走 `chan_open_session + chan_request_exec + chan_send_eof + chan_collect` 短暂阻塞收集，与 sftp 同步 op 时序一致（协作式单线程互斥读取）；异步传输**不自己读 socket**，只由 `main.tb` 的 `tick_timers` 每帧调 `shfs_poll()` 排空自己 channel 的 `rxq`（与 `sftp_poll()` 同构，不冻结 TUI）。上传发送镜像 `scp_send_data` 的窗口预检分块（`n=min(total-off, SHFS_CHUNK)`，`win<n` 时截到 `win`）避免半包。

**ls -l 长格式解析**（`shfs_parse_ls_line`）：锚点 `field[0]`=权限串（首字符 `d`/`l`/`-` 判类型）、`field[4]`=size；日期兼容两种：GNU/OpenSSH 三 token（`Mon DD HH:MM`，name 从 `field[8]`）与 toybox 两 token（`YYYY-MM-DD HH:MM`，判据 `field[5]` 含 `-`，name 从 `field[7]`）；name 取剩余 token 拼接（保留空格）并剥去符号链接尾部 ` -> target`。**不复用 `sftp_parse_longname`**——其硬编码 3-token 日期，遇 toybox 2-token 会 `ok=0` 丢 size。

**传输收尾**：下载 `exit==0`→done（空文件也创建本地文件），否则 error + `file_delete` 半成品；上传 `exit==0`→done，否则 error（best-effort `rm -f` 远端半成品）。`shfs_cancel` 关 channel + 删下载半成品 + task 置 cancelled。**cat 单流不支持暂停/校验**（`shfs_set_paused` 恒返回 -1，files tab 给提示）；进度经同一 `tasks` 呈现。离线单测 `test_shfs` 全绿（quote / parse_ls_line GNU+toybox+symlink+空格名+噪声 / parse_ls total 跳过+点文件 / 命令构造 mock 捕获 / 下载多块+错误删半成品+空文件 / 上传分块+EOF / cancel）。**v1 单文件、不递归目录、上传 mode 由远端 umask 决定**。

## 14. `fwd.tb` — 端口转发

> **实现现状（M5，2026-11）**：`fwd.tb` 已实现（依赖 ssh_wire/ssh_channel/ssh_transport/ssh_conn/tasks，纯 `.tb` 零 extern），§14.1–14.4 全部落地。**§14.1 -L**：`chan_build_open_direct_tcpip`（通用 OPEN 头 + dest_host/port + orig_ip/port 四专有字段）+ `chan_open_direct_tcpip_async`（`chan_alloc` + 发 OPEN，state=opening，不等 CONFIRMATION）；本地 `tcp_accept`→建桥→每帧查 chan state（open→established+flush / closed(OPEN_FAILURE)→teardown）；local→channel 读 `win_out` 取 `min(win,maxpkt,32KB)` 分片 `chan_send_data`（规避其 blocked 半发不报进度），满窗余量存 `bridge.pending_out` 且**停读该 socket**（TCP 自然背压），下帧先 flush pending_out。**§14.2 -R**：`conn_send_global_request(tcpip-forward, want_reply=TRUE)`，port=0 由 REQUEST_SUCCESS(81) 回带实际端口（`fwd_on_global_reply` 回写 remote_port）；入站 `forwarded-tcpip` CHANNEL_OPEN(90) 由 `chan_dispatch` 解析通用头（type/sender/window/maxpkt）+ 专有剩余字节存 `meta.open_payload`、本地 id 入 `CHAN_INBOUND_OPEN` 队列，`fwd_poll` 取出→按 port_connected 匹配 -R 规则→客户端本地 `tcp_connect(host,hostport,10s)`→`chan_open_confirm`+建桥(R,established)，失败 `chan_open_fail(reason)`；`cancel-tcpip-forward` 于删除/断线清理同样发送（入站 OPEN 排空置于 `fwd_poll` fast-return 之前，无本地规则也能拒绝）。**§14.3 -D**：SOCKS5 逐字节状态机（S1 greeting→回 `05 00`；S2 request：CMD≠01→回 `07`、ATYP=04 IPv6→回 `08`；解析目标→开 direct-tcpip→state=socks5_opening **延迟应答**，chan open→回 `05 00 00 01 00000000 0000`+established / closed→回 `05 04`(HOST_UNREACHABLE)+teardown）；`pending_in` 缓冲粘包一帧推进（`fwd_pin_consume`）。**§14.4 记录在案偏离**：合并读泵改为**主线程内联 `io_wait(WATCH,0)`** 每帧非阻塞探测（`main.tick_timers` 内 `fwd_poll`，**非常驻 emit `fwd_loop`**）——规避 emit 的 `chan_send_data`（读 win_out→发送释放 GIL→写 win_out）与主线程 WINDOW_ADJUST 派发竞态破坏 ssh_channel「CHAN 仅由应用线程访问、无互斥」不变量；转发延迟受主循环 ~20ms 节拍约束（curl/浏览器无感）；channel→local 的 `tcp_send_bytes` v1 阻塞写（本地读者卡住会阻塞主循环，已知限制）。**v1 限制**：IPv4 only、转发规则上限 64、global_reply 单槽关联（同时只挂一个 want_reply 全局请求，到达即配对）。**tasks 集成**：规则注册为 tasks（type=`fwd`，title=`-L 127.0.0.1:8080 -> localhost:80`），bridge 流量经 `tasks_add_bytes` 累计，规则存在=active、删除=done。**计数**：test_channel 扩展（direct-tcpip 构造回解 / 入站 OPEN 派发→alloc+队列 / confirm/fail 报文）+ test_fwd 359 项（纯函数 spec/SOCKS5 解析 + FWD_MOCK 下 -L/-D/-R 全链路：accept→异步 open→双向桥接、窗口背压 pending_out、SOCKS5 握手延迟应答、入站 forwarded-tcpip→本地 connect→桥接、teardown）全绿；真机验收脚本 test_fwd_live.tb（-L 转发 HTTP GET / -D SOCKS5 CONNECT / -R roundtrip / ≥10 并发）。

### 14.1 本地转发 -L（direct-tcpip）

规则表 `FWD[id] = {kind: `L`, listen_host, listen_port, dest_host, dest_port, conns: dict}`。

```
本地 accept → 对每连接开 channel：
SSH_MSG_CHANNEL_OPEN(90)：
  string `direct-tcpip`
  u32 sender_chan(本地分配), u32 initial_window(2MB), u32 max_packet(32KB)
  string dest_host, u32 dest_port
  string originator_ip(`127.0.0.1`), u32 originator_port(本地连接源端口)
数据桥接：本地 socket → CHANNEL_DATA；CHANNEL_DATA → 本地 socket（合并读泵 §14.4）
```

### 14.2 远程转发 -R（tcpip-forward / forwarded-tcpip）

```
注册：SSH_MSG_GLOBAL_REQUEST(80)：
        string `tcpip-forward`, boolean TRUE, string bind_addr, u32 port
        （port=0 表示请求服务端分配，REQUEST_SUCCESS 响应携带实际 u32 端口）
      → REQUEST_SUCCESS(81)[u32 port] / REQUEST_FAILURE(82)
取消：GLOBAL_REQUEST `cancel-tcpip-forward`（断线清理时同样发送）
入站：服务端开 CHANNEL_OPEN `forwarded-tcpip`：
        string host_connected, u32 port, string originator_ip, u32 originator_port
      → CONFIRMATION 后数据桥接同 -L（方向相反）
```

-R 的数据流语义（OpenSSH 标准）：`-R listen_port:host:port` 中，**服务端**监听 `listen_port`；连接到达后服务端开 `forwarded-tcpip` channel 请求**客户端**桥接，客户端收到后向 `host:port` 建立**本地** TCP 连接（`tcp_connect(host, port, timeout_ms)`，带超时防黑洞地址卡死，[05](05-Tabby需求说明.md) 第 14 条），该连接注册进合并读泵，与 channel 双向桥接（与 -L 的已连接路径同一套桥接逻辑，仅数据方向相反）。

由此：-R 的入站 `CHANNEL_OPEN` 在 **SSH 读泵派发路径**处理（无需本地监听 socket，与 -L 的监听 accept 路径解耦）；派发路径负责创建本地连接并注册进合并读泵。控制面（tcpip-forward 注册/取消）经全局请求走发送队列。

### 14.3 动态转发 -D（本地 SOCKS5 服务端，纯 .tb 字节解析）

```
状态机（每连接 dict）：
S1 等 greeting：05 NMETHODS METHODS…
   → 回 05 00（NO AUTHENTICATION REQUIRED）
S2 等请求：05 CMD RSV(00) ATYP DST…
   CMD=01(CONNECT) 才支持；03/02 → 回 07 COMMAND NOT SUPPORTED 并关闭
   ATYP=01 IPv4(4B) / 03 域名(1B len + nB) / 04 IPv6(16B，v1 回 08 ADDR NOT SUPPORTED)
   解析目标 → 开 direct-tcpip channel：
     成功 → 回 05 00 00 01 00000000 0000（绑定地址/端口占位）→ S3
     失败 → 回 05 <01/03/04> 00 01 … → 关闭
S3 双向桥接（合并读泵通用数据流，与 -L 连接同一套）
```

SOCKS5 握手为逐字节级小状态机（报文 < 300B，逐字节成本可忽略——**热路径数据桥接仍全部走批量原语**，只有握手解析允许细粒度）。

### 14.4 合并读泵与线程预算

一个常驻 emit 任务用 `io_wait` 聚合等待**全部本地 socket**（监听 accept + 已连接 recv）：

```tabby
event fwd_loop() :
body:
{
    while (FWD_RUNNING == 1) {
        // io_wait(watch, timeout_ms) → 就绪子集（只通知不读；空 list 等满 timeout；不持锁）
        // watch = 全部监听 socket + 全部已连接本地 socket（[05](05-Tabby需求说明.md) 第 2 条已解决）
        var list ready = io_wait(fwd_watch_list(), 1000)
        fwd_drain(ready)                     // 仅对就绪 socket 做 accept/recv（单读者规则不变）
    }
}

function fwd_drain(ready) :
{
    // 1) ready 中的监听 socket：c = tcp_accept(srv, 0)；c > 0 → 建桥（SOCKS5 则入 S1），新连接加入 watch
    // 2) ready 中的已连接本地 socket：data = tcp_recv_bytes(id, 0)
    //    size > 0 → 按桥接方向：写对端 channel（send_packet）或 tcp_send_bytes 对端 socket
    //    对端是 channel 时同时 chan_consumed
    // 3) io_wait 只返回就绪子集，未就绪 socket 不触碰——避免了全量非阻塞轮询
}
```

聚合等待的 CPU 代价说明：`io_wait` 单次阻塞等待就绪子集（`builtins/networking.md`），仅对就绪 socket 做 recv/accept，无空转轮询；这消除了 `sock_poll` 聚合 API 缺失下的全量轮询绕行（[05](05-Tabby需求说明.md) 第 2 条**已解决**）。等待期间不持锁，主线程与其他 emit 正常运行。

**线程预算表**（1024 emit 上限下的分配，余量充裕）：

| 执行体 | 数量 | 说明 |
|---|---|---|
| SSH 读泵 | 1 | 常驻（连接期），单读者 |
| 转发合并读泵 | 1 | 常驻（存在转发规则/活动连接时） |
| TUI 主循环 | 主线程 | 常驻 |
| SFTP 补发/flush | 0 | 读泵派发内联执行（§12.3） |
| agent RPC 等待 | ≤2 | 短命 emit（秒级） |
| 重连退避等待 | ≤1 | 短命 |
| 预算余量 | ≥1000 | 应对突发（未来 v2 多连接）；上限 1024 令余量极宽裕 |

## 15. 性能预算表（回环预估基线，非承诺）

每环节解释器语句数估算（不含内置原语 C 内部耗时；加解密/哈希/签名均为单次内置调用，零拷贝、无 base64 桥）：

| 环节 | 操作序列 | 语句数量级 |
|---|---|---|
| 读泵收 1 包（32KB DATA） | recv 1 + extend 1 + peek len 1 + open_packet 1（内置 aes_256_gcm_decrypt/aes_ctr_crypt 直调）+ 派发分派 ~10 + rxq push ~5 | ~20 条/包 |
| SFTP 每 32KB 块（下载） | 上述 + PENDING 匹配 ~5 + 重组池 set ~3 + flush append（C）+ 补发 READ ~10 | ~40 条/32KB |
| SFTP 每 32KB 块（上传） | read_chunk（C）+ WRITE 组包 ~10（put 系列各 O(1) 次 C 调用）+ send | ~30 条/32KB |
| 发送 1 包 | seal（内置 aes_256_gcm_encrypt/aes_ctr_crypt 直调）+ send + 锁 | ~8 条 |
| KEX 全程 | 一次性，数百条（ECDH/签名/哈希均为内置纯 C，.tb 侧仅数次调用） | 无所谓 |
| TUI 渲染 1 帧 | 行 diff 比较（C 级 `==`）+ 变化行重绘 | O(变化行数)×~15 |

吞吐估算（回环、gcm/ctr 经内置纯 C 原语零拷贝批量消费 stream）：

- 100MB 下载 = 3200 块 × 40 条 ≈ 13 万条语句 ≈ **0.13 秒解释开销**（1 µs/条）；加解密在内置 C 原语内（C 速度），且内置批量消费 stream 零拷贝、无 base64 出入桥、无 extern 调用开销（单包 32KB 级别下为亚毫秒量级，回环远非瓶颈）→ 预期瓶颈为 recv 分块节拍与磁盘 I/O，**≥10 MB/s 量级可达**（验收基线，见 [00](00-总览与架构.md) §8.3.1）；
- 若实测显著低于此，先查：① in-flight 窗口是否真维持 64（补发逻辑 bug）；② chan_consumed 是否漏报导致对端停发；③ RXPOS 压缩阈值是否触发频繁重建；④ 是否将内置批量调用意外拆成多次小调用（应整包一次）——按本表逐项定位，不先怀疑解释器。

## 16. 测试要点（协议层特有）

除 [00](00-总览与架构.md) §8 通用策略外：

1. **wire 向量**：RFC 4251 §5 全部示例编码/解码往返；mpint32 边界（全零、最高位 set、33 字节输入拒收）；
2. **KDF 自测向量**：固定 (K, H, SID) 的六向推导 golden 值（实现期以 OpenSSH 调试输出对拍生成）；
3. **BPP 边界**：最小包（12B 整包）、padding 上下界、跨 chunk 到达的包（半包等待）、RXPOS 压缩触发点；
4. **MAC/tag 失败注入**：篡改 1 字节密文 → open_packet 必须拒收且连接断开（防解密 oracle）；
5. **状态机非法跃迁**：随机字节流灌入读泵（fuzz，上限 10 万包）不崩溃、不越界；
6. **断线矩阵**：对端 RST、对端优雅关、半开连接（keepalive 判死）、重连退避序列；
7. **窗口背压**：消费停滞后对端 DATA 应停在 ~2MB；恢复消费后 WINDOW_ADJUST 使流继续（用慢消费模拟器验证）。

（全部用例仅指向 `127.0.0.1:2222`，见 [00](00-总览与架构.md) §8.4 生产红线。）
