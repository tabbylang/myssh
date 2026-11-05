# myssh — 终端里的全能 SSH 客户端

> **当前状态：M0–M7 全部里程碑已交付；agent 已下沉为底层技术架构（Mirror / Command / Tasks n 重构）。** 客户端全部以 `.tb` 源码编写，经 `cl.exe → mk.exe → vm.exe` 三段式工具链构建为**单 `.t` 产物**（零 C 代码、零插件、零 extern、零二进制附件）。离线单测 20 套 2026 项全绿；真机 E2E 需在有凭据环境跑 `testcase/test_*_live.tb`。

myssh 是一个全屏 TUI SSH 客户端，命令行形态 myssh user@server。连接后在终端内呈现六 tab 界面（Ctrl+] 逃逸切换）：shell PTY 透传，完整支持 vim/htop 与窗口 resize；files SFTP 远程浏览与上传下载（流水线传输、进度、sha256 校验）；tasks 本地/远端后台任务统一管理；支持无sftp无scp的ssh服务器（如精简版的dropbear）；ports 端口转发（-L/-R/-D SOCKS5）；mirror 本地⇄远端目录镜像同步；command 可保存命令控制台。SSH 协议栈、加密与 TUI 全部自研实现，构建为单 .t 产物，跨平台一致、零第三方依赖。

```
myssh user@server
```

连接后在终端内呈现六 tab 界面（`Ctrl+]` 前导逃逸键 + 首字母 `s`/`f`/`t`/`p`/`m`/`c` 切换、`q` 退出）：

```
┌──────────────────────────────────────────────┐
│ server: ubuntu  [已连接] · 12ms               │
├──────────────────────────────────────────────┤
│                                               │
│ $ npm run build                               │
│                                               │
│ > build started...                            │
│ > webpack ...                                 │
│                                               │
├──────────────────────────────────────────────┤
│ [shell][files][tasks][ports][mirror][command]│
└──────────────────────────────────────────────┘
```

## 核心特性（对应六个 tab）

- **shell** — PTY 透传交互（pty-req + shell），完整支持 vim/htop 等全屏应用与 resize；`Ctrl+]` 前导键逃逸切 tab。
- **files** — SFTPv3 远程文件浏览、上传/下载（64 路流水线传输、进度条、速度快照、取消、完成后整读 sha256 校验）。
- **tasks** — 本地与远端后台任务统一注册表：任务列表、日志尾随查看、终止（本地传输/转发置 stop_flag，远端 agent 任务发 TASK_STOP）；`n` 新建远端命令（经 agent 后台执行，即时入列表）。
- **ports** — 端口转发规则管理：本地转发（-L）、远程转发（-R）、动态 SOCKS5 转发（-D），实时连接与字节统计。
- **mirror** — 本地 ⇄ 远端目录镜像/同步：选目录、diff 预览（新增/修改/删除/冲突）、切模式（双向/镜像上传/镜像下载）、确认应用（分块传输 + 断点续传）。
- **command** — 命令控制台：可保存的命令列表（预设 + 用户自定义，存于 `~/.myssh/commands.json`）。`↑↓` 选、`⏎`/`x` 把选中命令填入输入区（可补充参数）、`a` 添加、`d` 删除；回车经 SSH exec 通道（`shfs_run`）同步执行任意 shell 命令，exit code + stdout/stderr 尾随显示，**每次执行前清空上一次响应缓冲区**。不依赖 agent，SSH 已连接即可用。

> **agent 已下沉为底层技术架构（非用户可见功能）**：`agent_client` / `agent_proto` / `agent.sh` 作为基础设施，为 Mirror（目录同步）、Tasks `n`（远端后台命令）两处提供能力；**SSH 连接建立即自动后台部署/连接 agent**（无需打开 Mirror tab），连接延迟（ping）常驻标题栏 `[已连接]` 后、每 5 秒自动刷新。agent 缺席时 Mirror tab 优雅降级为部署指引页（`b` 一键部署 / `r` 重试），其余 tab 完全不受影响。**Command tab 自 M7.4 起不再经 agent/RPC**——改为经 SSH exec 通道直接执行命令列表中保存的任意命令，故不随 agent 缺席而降级。

## 实现边界声明

- **客户端全部以 `.tb` 源码编写，零 C 代码、零插件、零 extern**：SSH 协议栈（RFC 4251/4253/4254/5656/8731/8709、SFTPv3、端口转发）、TUI 与扩展协议层全部自研实现；不使用 Python/Node/Go 等任何其他语言，不包装系统 `ssh` 二进制，不编写任何 C 插件，不引入任何第三方动态库。
- **加密与终端控制全走运行时内置纯 C 原语**（跨平台一致，无平台分支）：
  - 加密：`crypto_random_bytes` / `ec_p256_*` / `x25519_*` / `ed25519_*` / `aes_256_gcm_*` / `aes_ctr_*` / `sha512` / `hmac_sha256_bytes` / `hmac_sha512_bytes` / `hkdf_sha256` / `rsa_verify` / `bcrypt_pbkdf`（有口令私钥 KDF）/ `zlib_*`。
  - 终端：内置 `term_*`（raw mode / 按键 / 尺寸 / 原始字节写）。
  - 二进制（可含 NUL）直接以 `stream` / byte list 传入内置批量消费者，无 strlen 截断、无 base64 转码开销。
- **架构修订说明**：原「系统库适配层（`crypto_shim.tb` / `term_io.tb`）+ extern C 桥 + base64 内存桥」方案经 `testcase/probe.tb` 实测确认运行时已内置全部所需原语后**整层废除**（见 [docs/04-插件规格.md](docs/04-插件规格.md) 顶部归档说明）。
- 内置原语仍无法解决的残余缺口（通用 bigint/DH-group、真 HMAC-SHA1 用于 hashed known_hosts、TCP_NODELAY/SO_KEEPALIVE）逐条登记于 [docs/05-Tabby需求说明.md](docs/05-Tabby需求说明.md)，本项目内采用已声明的绕行方案。

## 平台支持（v1）

| 平台 | 状态 | 说明 |
|---|---|---|
| Windows x64 | **主验证平台** | 加密/终端均为跨平台内置原语，无平台分支；`.t` 构建 + 离线单测 + live 脚本（M4 sftp_live 等）已在 Windows 客户端跑通 |
| Linux x86-64 | 构建路径就绪 | 提供 `build.sh`（WSL2）；纯 `.tb` 无平台分支，运行面 = 内置 VM；双平台 live E2E 为 M7 验收目标，待有凭据环境实跑 |
| macOS | 待工具链就绪 | 加密障碍已随内置原语消失，仅待构建工具链在 macOS 就绪即可加入（见 [docs/05](docs/05-Tabby需求说明.md) macOS 条目） |

> **agent 扩展协议**要求远端服务器具备 POSIX sh（`agent.sh` 为纯 POSIX sh 哑执行器）。Windows 服务器无 POSIX sh → Mirror tab 优雅降级为部署指引页；Command tab 经 SSH exec 通道由服务器登录 shell 执行命令（不需部署 agent.sh），其余 tab 完全可用。

## 构建与安装

### 前置条件

- 先安装 Tabby 语言工具链：https://tabby.org 
- 无需任何 C 编译器、无需任何第三方库——系统加密/终端能力由运行时 VM 内置提供。

### 构建（产出单 `.t` 产物）

**Windows：**

```bat
build.bat
```

**Linux / WSL2：**

```bash
./build.sh
```

两个脚本执行同一三段式流程：① 清理旧 `.tbc` → ② `cl.exe` 逐模块编译（24 个 `.tb`）→ ③ `mk.exe main.manifest` 打包，产出：

```
myssh_com.tabbyprojects.myssh_1.0.t
```

该 `.t` 为**自包含单文件产物**（全部业务代码，零二进制附件），即 myssh 的分发物。

### 运行

```bash
# 用 VM 直接运行 .t 产物
vm.exe myssh_com.tabbyprojects.myssh_1.0.t user@server

# 查看版本 / 帮助 / 内置自检
vm.exe myssh_com.tabbyprojects.myssh_1.0.t --version
vm.exe myssh_com.tabbyprojects.myssh_1.0.t --help
vm.exe myssh_com.tabbyprojects.myssh_1.0.t --selftest
```

> 需要交互式终端（stdin 为 tty）才能进入全屏 TUI；非 tty 环境仅可跑 `--version` / `--help` / `--selftest`。

## 使用

```bash
# 直连
myssh user@server

# 指定端口与私钥
myssh user@server -p 2222 -i ~/.ssh/id_ed25519

# 端口转发（与 OpenSSH 语义一致）
myssh user@server -L 8080:localhost:80 -R 9000:localhost:9000 -D 1080

# 使用 ~/.myssh/config.json 中注册的服务器别名
myssh ubuntu

# 指定配置文件、verbose
myssh user@server --config ~/myconfig.json -v
```

- **认证**：优先 publickey（`-i` 或 config `identity`，默认 `~/.ssh/id_ed25519`）；无私钥时启动交互口令提示（不回显）。口令不经 CLI 传递。
- **逃逸键**：默认 `Ctrl+]`（config `escape_key` 可配 `ctrl+space` / `ctrl+^` / `ctrl+]` / `ctrl+\`），其后按首字母 `s`/`f`/`t`/`p`/`m`/`c` 切 tab（Shell/Files/Tasks/Ports/Mirror/Command）、`q` 退出。

### 配置文件 `~/.myssh/config.json`

首次运行自动写出示例文件。优先级：**CLI 显式参数 > 命中别名条目 > defaults**。

```json
{
  "servers": {
    "ubuntu": {
      "host": "192.168.1.10",
      "user": "deploy",
      "port": 22,
      "identity": "~/.ssh/id_ed25519"
    }
  },
  "defaults": {
    "port": 22,
    "identity": "~/.ssh/id_ed25519",
    "escape_key": "ctrl+]",
    "ssh_keepalive_sec": 30,
    "agent_heartbeat_sec": 15,
    "transfer_pipeline": 64,
    "part_suffix": ".part"
  }
}
```

未知字段忽略并警告；`escape_key` 非法回退默认；`servers` 条目缺 `host` 报配置错误。

## 文档导航

| 文档 | 内容 |
|---|---|
| [docs/00-总览与架构.md](docs/00-总览与架构.md) | 目标与非目标、可行性矩阵、三层架构、模块布局、算法套件、里程碑 M0–M7、测试策略、风险登记、被否决路线 |
| [docs/01-SSH协议层设计.md](docs/01-SSH协议层设计.md) | L1 协议层：wire 编解码、传输/KEX/密钥推导、认证、channel 多路复用、SFTPv3、端口转发（函数签名级） |
| [docs/02-终端交互层设计.md](docs/02-终端交互层设计.md) | L2 交互层：term_* 封装、帧缓冲与行级 diff 渲染、六 tab 视图、主循环架构、降级路径 |
| [docs/03-扩展协议层设计.md](docs/03-扩展协议层设计.md) | L3 扩展协议：agent.sh、canonical TLV 帧与 b64lines 信封、文件同步、远端任务、RPC、能力协商、安全边界 |
| [docs/04-插件规格.md](docs/04-插件规格.md) | **已归档**——原「系统库适配层（extern/crypto_shim）」整层废除，仅存顶部归档说明与退役存档 |
| [docs/05-Tabby需求说明.md](docs/05-Tabby需求说明.md) | 提交给语言维护方的能力需求（P0/P1/P2 分级，四段式） |

## 里程碑

M0 骨架与地基 → M1 传输层 → M2 认证与连接 → M3 TUI 框架与 shell tab → M4 SFTP 与 files tab → M5 端口转发与 ports tab → M6 扩展协议层与 agent tab → **M7 整合与分发（当前）**。M7 后将 agent 下沉为底层技术架构：原 agent tab 的同步/RPC 子面板升为顶级 **Mirror** / **Command** tab，远端「新建命令」并入 **Tasks** `n`，ping 移入标题栏（5 秒自刷）。各阶段验收标准与交付状态详见 [docs/00-总览与架构.md](docs/00-总览与架构.md) §7。

## 测试

离线单测（20 套 2026 项，无需 sshd/网络，经 `AGENT_MOCK` / 内存 seam 覆盖）：

```powershell
# Windows PowerShell（语句分隔用 ; 而非 &&）
$env:TABBY_PATH="D:\GitHub\Tabby-Projects\Shell"; D:\GitHub\Tabby\bin\vm.exe testcase\test_<name>.tb
```

真机 E2E（`testcase/test_*_live.tb`：conn / auth / channel / keys / sftp / fwd / agent）需在有凭据环境经 CLI 传入目标与凭据实跑。

## 测试红线

所有集成与 E2E 测试仅连接**本地自建 sshd**（WSL2 或容器 openssh-server，监听 `127.0.0.1:2222`，专建测试用户与临时密钥，测试后销毁），**绝不连接任何生产服务器**。
