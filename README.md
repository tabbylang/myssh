# myssh — 纯 Tabby 实现的 TUI SSH 客户端

> **当前状态：设计阶段（未实现）。** 本仓库目前仅包含设计文档（`README.md` + `docs/00`–`docs/05`）；`.tb` 源码将按里程碑 M0–M7 陆续交付。文档中的代码片段均为示意（函数签名、帧格式、常量、状态机伪码），不是实现。

myssh 是一个用自研语言 **Tabby** 编写的全屏 TUI SSH 客户端，命令行形态：

```
myssh user@server
```

连接后在终端内呈现五 tab 界面：

```
┌──────────────────────────────────────────────┐
│ server: ubuntu                                │
├──────────────────────────────────────────────┤
│                                               │
│ $ npm run build                               │
│                                               │
│ > build started...                            │
│ > webpack ...                                 │
│                                               │
├──────────────────────────────────────────────┤
│ [shell] [files] [tasks] [ports] [agent]       │
└──────────────────────────────────────────────┘
```

## 核心特性（对应五个 tab）

- **shell** — PTY 透传交互（pty-req + shell），完整支持 vim/htop 等全屏应用与 resize；Ctrl+Space 前导键逃逸切 tab。
- **files** — SFTPv3 远程文件浏览、上传/下载（64 路流水线传输、进度条、速度快照、取消）。
- **tasks** — 本地与远端后台任务注册表：任务列表、日志尾随查看、终止。
- **ports** — 端口转发规则管理：本地转发（-L）、远程转发（-R）、动态 SOCKS5 转发（-D），实时连接与字节统计。
- **agent** — 经 SSH 会话承载的扩展协议层：零依赖 POSIX sh agent、目录双向同步、远端后台任务、RPC 控制台。

## 实现边界声明

- **客户端 100% 纯 Tabby（`.tb` 源码），零 C 代码、零插件**：SSH 协议栈（RFC 4251/4253/4254/5656/8731/8709、SFTPv3、端口转发）、TUI 与扩展协议层全部用 Tabby 编写；不使用 Python/Node/Go 等任何其他语言，不包装系统 `ssh` 二进制，不编写任何 C 插件。
- **语言能力缺口全部经 extern 直调系统库 + mem_* 内存桥补齐**：
  - **`crypto_shim.tb`** — 加密原语适配层（extern 直调系统加密库）：Windows 用 CNG（bcrypt.dll，经 `BCryptGenRandom` / `BCryptEncrypt`-GCM / `BCryptHash`-SHA512 / `BCryptSecretAgreement`；crypt32.dll 用于 base64 解码），Linux 用系统 OpenSSL libcrypto（经 `EVP_*` 系列）。二进制（可含 NUL）双向经 base64 桥过桥：进方向内置 `base64_encode` + `mem_write_string` + 原生侧解码，出方向系统库 base64 编码 + `mem_read_string` + 内置 `base64_decode`——密钥/密文完整往返系统加密 API。
  - **`term_io.tb`** — 终端控制适配层（extern 直调系统终端 API）：Windows kernel32.dll（`GetStdHandle` / `SetConsoleMode` / `ReadConsoleInputW` / `GetConsoleScreenBufferInfo`），Linux libc.so.6（`tcgetattr` / `tcsetattr` / `read` / `ioctl(TIOCGWINSZ)`）。
- **为何 extern 可行**：Tabby 的 extern 支持 Windows x64（汇编桥）与 Linux x86-64（libffi）；mem_* 内存桥（`mem_alloc` / `mem_write_string` / `mem_read_string` / `mem_free`）配合 base64 编解码构成**双向二进制桥**——含 NUL 二进制经内置 `base64_encode` 转为无 NUL 文本后过 `mem_write_string`（strlen 语义）传递、原生侧解码，出方向系统库 base64 编码 + `mem_read_string` 读回 + 内置解码还原，使句柄型系统库 API（CNG/EVP）与含 NUL 二进制（密钥/密文）都能以纯 .tb 驱动。详见 [docs/04-插件规格.md](docs/04-插件规格.md)（系统库适配层设计）。
- extern 与 mem_* 仍无法解决的能力缺口（TCP_NODELAY、socket 就绪聚合、毫秒时间戳、bcrypt_pbkdf 有口令私钥等）汇总于 [docs/05-Tabby需求说明.md](docs/05-Tabby需求说明.md)。

## 平台支持（v1）

| 平台 | extern 通道 | 系统加密库 | 系统终端 API |
|---|---|---|---|
| Windows x64 | 汇编桥（官方支持） | CNG（bcrypt.dll，系统必带，extern 自动 LoadLibraryA 加载） | kernel32.dll（系统必带） |
| Linux x86-64 | libffi（官方支持） | OpenSSL libcrypto（SONAME 候选 `libcrypto.so.3` / `libcrypto.so.1.1`，extern dlopen 按序探测，兼容 1.1.1 与 3.x） | libc.so.6（系统必带） |
| macOS | **暂不支持**（extern 官方未支持，extern.md「其他平台不支持」） | — | — |

注：macOS 列入 [docs/05-Tabby需求说明.md](docs/05-Tabby需求说明.md)（extern macOS 支持，P0 级需求）；用户已确认 Tabby 后续会支持 macOS extern，届时 myssh 增补 LibreSSL/libSystem 适配分支即可经平台分支逐步纳入三平台目标（前提：macOS 12+ 系统 LibreSSL ≥3——老版本无 raw-key EVP，X25519/Ed25519 不可用，见 docs/05 第 12/13 条）。**零 C 代码、零插件分发**：两端均无需随 myssh 分发任何二进制——系统库由 OS 自带（Linux 的 libcrypto 为 SONAME 运行库，随系统 openssl 分发），extern 运行时自动加载。

## 文档导航

| 文档 | 内容 |
|---|---|
| [docs/00-总览与架构.md](docs/00-总览与架构.md) | 目标与非目标、可行性矩阵、四层架构、模块布局、算法套件、里程碑 M0–M7、测试策略、风险登记、被否决路线 |
| [docs/01-SSH协议层设计.md](docs/01-SSH协议层设计.md) | L1 协议层：wire 编解码、传输/KEX/密钥推导、认证、channel 多路复用、SFTPv3、端口转发（函数签名级） |
| [docs/02-终端交互层设计.md](docs/02-终端交互层设计.md) | L2 交互层：term_io 封装、帧缓冲与行级 diff 渲染、五 tab 视图、主循环架构、降级路径 |
| [docs/03-扩展协议层设计.md](docs/03-扩展协议层设计.md) | L3 扩展协议：agent.sh、canonical TLV 帧与 b64lines 信封、文件同步、远端任务、RPC、安全边界 |
| [docs/04-插件规格.md](docs/04-插件规格.md) | 系统库适配层设计（extern 直调）：crypto_shim.tb / term_io.tb 函数表、extern 声明块、mem_* 内存桥、base64 双向出入桥、M0 验证点 V1–V11、性能预估与已知限制 |
| [docs/05-Tabby需求说明.md](docs/05-Tabby需求说明.md) | 提交给 Tabby 语言维护方的能力需求（P0/P1/P2 分级，四段式） |

## 快速开始（未来形态，当前未实现）

```
# 直连
myssh user@server

# 指定端口与私钥
myssh user@server -p 2222 -i ~/.ssh/id_ed25519

# 端口转发（与 OpenSSH 语义一致）
myssh user@server -L 8080:localhost:80 -R 9000:localhost:9000 -D 1080

# 使用 ~/.myssh/config.json 中注册的服务器别名
myssh ubuntu
```

## 里程碑

M0 骨架与地基 → M1 传输层 → M2 认证与连接 → M3 TUI 框架与 shell tab → M4 SFTP 与 files tab → M5 端口转发与 ports tab → M6 扩展协议层与 agent tab → M7 整合与分发。每阶段验收标准详见 [docs/00-总览与架构.md](docs/00-总览与架构.md)。

## 测试红线

所有集成与 E2E 测试仅连接**本地自建 sshd**（WSL2 或容器 openssh-server，监听 `127.0.0.1:2222`，专建测试用户与临时密钥，测试后销毁），**绝不连接任何生产服务器**。
