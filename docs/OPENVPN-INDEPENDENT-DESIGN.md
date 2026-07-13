# ShumeiVPN 独立客户端设计

状态：设计草案 v0.1  
盘点日期：2026-07-10  
目标平台：Windows 10/11 x64（第一阶段）

## 1. 目标与结论

目标是让 ShumeiVPN 成为一个可独立安装、独立升级、独立运行的软件。目标机器不需要预先安装官方 OpenVPN GUI 或 OpenVPNService；ShumeiVPN 安装包自行携带 VPN 引擎、依赖库和经过签名的虚拟网卡驱动。

这里的“复制 OpenVPN 的所有功能”应实现为两层兼容：

1. 引擎兼容：随 ShumeiVPN 发行原版或可复现构建的 OpenVPN Community 引擎，使合法的 `.ovpn` 配置和 OpenVPN 2.7 客户端选项仍由原引擎执行。
2. 产品兼容：由 ShumeiVPN 自己实现安装、配置导入、连接控制、凭据交互、状态、日志、路由、DNS、代理、诊断、托盘和自动启动等用户功能。

不能把 `C:\Program Files\OpenVPN` 直接复制后改名作为最终方案，原因是：

- 安装目录没有 OpenVPN 源码，也没有完整的驱动安装包布局。
- Windows 驱动必须通过 Driver Store 安装并保留有效数字签名，不能随意改名或修改 INF/CAT/SYS。
- `OpenVPNService`、注册表路径、配置路径和官方 GUI 都会与机器上已有 OpenVPN 发生冲突。
- OpenVPN 引擎是 GPL-2.0，发行二进制时必须同时完成许可证、对应源码与第三方组件通知的合规工作。
- 配置、私钥、密码和日志不应放进可执行文件目录。

## 2. 已盘点的现状

### 2.1 当前 ShumeiVPN

当前产品是 PowerShell 5.1 + Windows Forms 管理界面，`ShumeiVPN.exe` 只是一个 C# 启动器。启动器以管理员权限运行 `ShumeiVPN.ps1`。

当前连接模型：

```text
ShumeiVPN.exe
  -> powershell.exe（管理员、STA）
     -> ShumeiVPN.ps1
        -> Start/Stop/Restart OpenVPNService
           -> C:\Program Files\OpenVPN\bin\openvpnserv2.exe
              -> openvpn.exe + config-auto\<username>.ovpn
```

当前已有能力：

- 用户证书、私钥和 `.ovpn` 文件导入。
- 用户名/密码认证文件生成。
- 启动、断开和重连。
- VPN 地址、路由、入口、公司站点、代理和日志检查。
- 诊断报告、修复脚本和自检脚本。
- 简单的压缩包构建与可选 OpenVPN 官方安装器调用。

当前关键问题：

- 强依赖 `C:\Program Files\OpenVPN`、`OpenVPNService` 和 `OpenVPNServiceInteractive`。
- 控制粒度是整个 Windows 服务，不是单个 VPN 会话。
- 主界面长期以管理员权限运行，攻击面过大。
- 密码被写入明文 `.auth` 文件。
- UI、业务逻辑、诊断逻辑和 OpenVPN 控制集中在一个约 82 KB 的 PowerShell 文件里。
- Setup 文案把 OpenVPN 依赖显示成“数美VPN 已安装”，产品边界不清晰。
- 项目目录含真实证书/私钥；这些文件不得进入源码提交或发布包。

### 2.2 本机 OpenVPN 安装

已安装版本：OpenVPN 2.7.5 x64，构建日期 2026-07-01。

主要组件：

| 组件 | 本机版本/文件 | 新产品处理方式 |
|---|---|---|
| VPN 引擎 | `openvpn.exe` 2.7.5 | 放入 ShumeiVPN 私有 runtime，保留文件名和版权信息 |
| OpenSSL | `libcrypto-3-x64.dll` / `libssl-3-x64.dll` 3.6.3 | 与引擎一起版本锁定和校验 |
| PKCS#11 | `libpkcs11-helper-1.dll` | 保留，支持智能卡/硬件令牌配置 |
| Legacy provider | `ssl\modules\legacy.dll` | 保留，用于需要旧算法的受控兼容场景 |
| 自动服务 | `openvpnserv2.exe` | 不直接采用；改为 ShumeiVPN 自有服务 |
| 交互服务 | `openvpnserv.exe` | 不直接采用；其提权职责由自有服务承担 |
| 官方 GUI | `openvpn-gui.exe` 11.64 | 不发行；由 ShumeiVPN UI 替代 |
| PLAP | `libopenvpn_plap.dll` 11.64 | 独立可选功能，第二阶段评估 |
| TAP 工具 | `tapctl.exe` | 安装/修复时可用，但优先通过安装器和 `pnputil` 管理 |
| DCO 驱动 | `ovpn-dco` 2.8.3 | 默认驱动，必须使用原始签名包 |
| TAP 驱动 | TAP-Windows 9.27.0 | 兼容回退，必须使用原始签名包 |
| Wintun 驱动 | Wintun 0.14.0 | 可选兼容，保留其独立许可证和签名 |

本机 `openvpn.exe --help` 暴露约 250 个顶层选项，覆盖客户端/服务端、TLS、路由、IPv4/IPv6、HTTP/SOCKS 代理、PKCS#11、脚本/插件、管理接口、DCO/TAP/Wintun、日志和诊断。ShumeiVPN 不应在 UI 中逐项重写这些协议能力，而应保持 `.ovpn` 透传兼容，并对高频选项提供结构化界面。

## 3. 目标架构

```text
普通用户会话
┌────────────────────────────────────────────────────────────┐
│ ShumeiVPN.exe / ShumeiVPN.UI                               │
│ 配置导入、连接按钮、托盘、状态、日志、诊断、设置           │
└───────────────────────┬────────────────────────────────────┘
                        │ Windows Named Pipe
                        │ JSON request/event + ACL + caller identity
管理员/系统边界          ▼
┌────────────────────────────────────────────────────────────┐
│ ShumeiVPN.Service（Windows Service, LocalSystem）           │
│ 会话状态机、权限检查、凭据代理、进程守护、日志与路由恢复   │
└───────────────┬─────────────────────┬──────────────────────┘
                │                     │
                │ management          │ Windows networking APIs
                │ 127.0.0.1 + secret  │ / signed drivers
                ▼                     ▼
┌────────────────────────────┐  ┌─────────────────────────────┐
│ private runtime/openvpn.exe│  │ ovpn-dco / TAP / Wintun     │
│ 每个 profile 一个受控进程  │  │ Driver Store 中的签名驱动  │
└────────────────────────────┘  └─────────────────────────────┘
```

### 3.1 进程职责

`ShumeiVPN.UI`：

- 以普通用户权限运行，不直接启动管理员 PowerShell。
- 显示配置、连接状态、实时流量、日志、站点检测和诊断。
- 将敏感操作请求发给服务，不直接写 ProgramData 的受保护目录。
- 监听服务推送事件；UI 退出不应导致 VPN 断开。

`ShumeiVPN.Service`：

- 只接受本机命名管道连接，并验证调用者 SID 和授权组。
- 每个 profile 维护一个明确的状态机。
- 生成临时运行配置、选择驱动、启动并守护 `openvpn.exe`。
- 通过 OpenVPN management interface 接收状态、字节数、日志、密码和证书提示。
- 将 OpenVPN 进程放进 Windows Job Object，避免服务异常后遗留孤儿进程。
- 实施单实例、并发连接、自动重连和崩溃退避策略。

`openvpn.exe`：

- 保持原始程序名称、版本信息和许可证，不做伪装式改名。
- 仅由服务启动，不从用户可写目录加载 DLL、脚本或插件。
- 默认使用 DCO；配置不兼容时按策略回退 Wintun 或 TAP。

### 3.2 会话状态机

```text
Disconnected
  -> Starting
  -> WaitingForCredentials / Connecting
  -> Connected
  -> Reconnecting
  -> Stopping
  -> Disconnected

任意运行状态 -> Failed（保留结构化错误码和最近日志）
Failed -> Starting（用户重试或自动退避重试）
```

状态不能只根据 Windows 服务是否运行判断。以 management interface 的 `>STATE` 事件为主，以进程退出码、虚拟网卡地址和路由作为交叉验证。

### 3.3 管理接口安全

每个 OpenVPN 会话使用独立的 loopback management 端口和随机高强度口令文件：

```text
--management 127.0.0.1 <dynamic-port> <protected-password-file>
--management-hold
--management-query-passwords
--management-up-down
--auth-nocache
--machine-readable-output
```

- 口令文件 ACL 仅允许 `SYSTEM` 和服务 SID，完成读取后立即删除。
- 防止端口复用竞态，服务必须先完成端口预留策略并验证首条 management banner。
- UI 永远不直接连接 management port。
- 服务日志不得记录 management 口令、用户密码或私钥内容。

## 4. 目录与数据边界

建议安装布局：

```text
C:\Program Files\ShumeiVPN\
  app\
    ShumeiVPN.exe
    ShumeiVPN.Service.exe
  runtime\openvpn\2.7.5\
    bin\openvpn.exe
    bin\libcrypto-3-x64.dll
    bin\libssl-3-x64.dll
    bin\libpkcs11-helper-1.dll
    ssl\modules\legacy.dll
  drivers\
    ovpn-dco\amd64\*.inf, *.cat, *.sys
    tap-windows6\amd64\*.inf, *.cat, *.sys
    wintun\amd64\*.inf, *.cat, *.sys
  licenses\
    OpenVPN-GPL-2.0.txt
    THIRD-PARTY-NOTICES.txt
    corresponding-source.txt
  resources\

C:\ProgramData\ShumeiVPN\
  profiles\<profile-id>\profile.ovpn
  credentials\
  logs\<profile-id>\
  run\
  backups\
  policy.json

%LOCALAPPDATA%\ShumeiVPN\
  ui-settings.json
  cache\
```

Program Files 只读；机器级配置放 ProgramData；个人界面设置放 LocalAppData。发布包和 Git 仓库不得包含真实 `.crt`、`.key`、`.auth` 或个人 `.ovpn`。

## 5. 功能兼容矩阵

| 功能域 | 兼容方式 | 第一阶段 |
|---|---|---|
| `.ovpn` 导入和 inline 证书 | 原样解析、验证、规范化后存储 | 必须 |
| UDP/TCP、IPv4/IPv6、多 remote | OpenVPN 引擎透传 | 必须 |
| TLS、`tls-auth`、`tls-crypt`、`tls-crypt-v2` | OpenVPN 引擎透传 | 必须 |
| 用户名/密码、静态挑战、动态挑战 | management credential events | 必须 |
| 私钥密码 | management password events | 必须 |
| DCO | 签名驱动 + 自动能力检测 | 必须 |
| Wintun/TAP | 不兼容配置的回退 | 必须 |
| 路由和 DNS | OpenVPN 执行，服务监控与诊断 | 必须 |
| HTTP/SOCKS 代理 | 配置透传 + 常用设置 UI | 必须 |
| 实时状态/日志/上下行流量 | management `state/log/bytecount` | 必须 |
| 断开、重连、暂停、切换 remote | management 命令与受控重启 | 必须 |
| 多 profile | 每个 profile 独立进程和状态 | 必须 |
| 自动连接/开机连接 | 服务策略 | 必须 |
| PKCS#11/智能卡 | 保留 helper DLL，增加设备选择 UI | 第二阶段 |
| Windows 预登录 PLAP | 单独评估凭据提供程序集成 | 第二阶段 |
| 脚本和插件 | 默认禁用；管理员策略白名单 | 第二阶段 |
| Server 模式 | 引擎仍支持，GUI 不默认暴露 | 专家/运维模式 |
| 原始 CLI 全选项 | 受控高级配置透传 | 必须 |

“全部功能”验收以 OpenVPN 2.7 配置兼容测试集为准，而不是要求 ShumeiVPN 为约 250 个参数分别制作一个控件。未知但合法的指令应保留；危险指令应被策略层标记并要求管理员批准，不能静默删除。

## 6. 配置与凭据设计

### 6.1 Profile 模型

每个 profile 使用不可变 ID，不再用用户名作为文件夹或进程主键：

```json
{
  "schema": 1,
  "id": "uuid",
  "displayName": "公司生产 VPN",
  "source": "imported",
  "openVpnVersion": "2.7",
  "autoConnect": false,
  "driverPreference": ["ovpn-dco", "wintun", "tap-windows6"],
  "credentialRef": "windows-credential-id",
  "policy": {
    "allowScripts": false,
    "allowPlugins": false
  }
}
```

### 6.2 凭据

- 不再持久化明文 `.auth` 文件。
- 默认通过 Windows Credential Manager 或 DPAPI 保存密码，绑定机器/用户和明确的访问 ACL。
- 运行时由服务响应 management 的 `>PASSWORD`/challenge 事件。
- 私钥文件 ACL 仅允许服务 SID 和获授权管理员。
- 导入前检查私钥、证书和 CA 是否匹配；导入后清理临时副本。

### 6.3 配置策略

导入时按三类处理：

- 安全透传：协议、remote、TLS、cipher、route、DNS 等常规选项。
- 需要提示：旧算法、压缩、明文 management、弱 TLS、外部路径引用。
- 管理员白名单：`script-security`、`up/down`、`plugin`、任意可执行命令。

所有外部相对路径在导入时解析并复制到 profile 沙箱，运行时禁止逃逸到沙箱外。

## 7. 安装、驱动和升级

### 7.1 安装器

最终产物应是签名的 MSI 或 Burn/bootstrapper，不再用 ZIP + `Setup.bat` 作为正式发行方式。安装器负责：

1. 校验系统版本和架构。
2. 安装应用文件并验证 SHA-256 清单。
3. 安装 DCO，按兼容需求安装 TAP/Wintun。
4. 创建 `ShumeiVPN.Service` 和专用 service SID。
5. 创建 ProgramData 目录和最小 ACL。
6. 写入卸载、修复、升级信息。
7. 安装 GPL/第三方许可证与对应源码获取说明。

不得从已安装机器的 Driver Store 直接拼装正式发布包。应从官方、可复现、已签名的发行工件中提取并锁定驱动包。

### 7.2 并存策略

- 服务名固定为 `ShumeiVPN.Service`，不占用 `OpenVPNService*`。
- 配置、日志和注册表不使用 `OpenVPN` 官方目录。
- 驱动按硬件 ID/版本检测；已有兼容签名驱动时复用，避免创建重复网卡。
- 不停止、不重配置、不卸载用户已有的官方 OpenVPN 服务或 GUI。

### 7.3 升级与回滚

- 应用、引擎和驱动分别版本化。
- 引擎升级前跑兼容测试集；失败时可回滚到上一个 runtime 目录。
- 服务升级时先进入 drain 状态；除非安全更新明确要求，不强制中断活动 VPN。
- 驱动升级单独处理重启需求，禁止在 UI 中假装“无需重启”。

## 8. 合规与品牌边界

- 产品名称和服务名称使用 ShumeiVPN；界面可以写“Powered by OpenVPN Community”。
- 保留 OpenVPN 商标声明，不暗示 ShumeiVPN 是 OpenVPN Inc 官方产品。
- 随二进制发行完整 GPL-2.0 文本、对应版本源码或有效书面源码提供方式、构建补丁和第三方许可证。
- 如果修改 OpenVPN 源码或把自有代码直接链接进 GPL 引擎，需要在发布前做专门法律审查。
- 优先保持“独立进程 + IPC”边界：Shumei UI/Service 与原 OpenVPN 引擎通过进程和管理协议交互。
- 本节是工程合规清单，不替代正式法律意见。

## 9. 迁移阶段

### Phase 0：基线与敏感信息清理

- 冻结当前可运行版本并补齐自动测试。
- 将真实证书、私钥、密码和个人配置移出仓库工作区。
- 建立脱敏的测试 profile 集和预期连接状态样本。
- 记录当前 OpenVPN 2.7.5 runtime、驱动和许可证的来源与 SHA-256。

退出条件：仓库和发布构建扫描不到真实凭据；当前 PowerShell 脚本 AST 测试通过。

### Phase 1：私有 runtime + 兼容层

- 增加 `runtime-manifest.json` 和可重复的依赖获取/校验脚本。
- 现有 UI 从配置中读取 runtime 路径，不再硬编码 `C:\Program Files\OpenVPN`。
- 临时使用独立的 runner 启动单个 `openvpn.exe`，验证现有公司 profile。
- 不更改用户机器上的官方 OpenVPN 服务。

退出条件：没有安装官方 OpenVPN 的干净虚拟机上，ShumeiVPN 能完成连接、断开、重连、DNS/路由和日志测试。

### Phase 2：ShumeiVPN.Service

- 实现 Windows 服务、命名管道协议、会话状态机和 management client。
- UI 降权为普通用户；移除常态管理员 PowerShell。
- 凭据迁移到 Credential Manager/DPAPI。
- 支持多 profile 和自动重连。

退出条件：UI 退出后连接保持；服务崩溃恢复；非授权用户不能控制或读取其他用户 profile。

### Phase 3：正式安装器与驱动

- 构建签名 MSI/bootstrapper。
- 集成 DCO/TAP/Wintun 签名包、修复和卸载流程。
- 完成许可证、源码对应关系和 SBOM。
- 在 Windows 10/11 干净虚拟机、升级机和与官方 OpenVPN 并存机器上测试。

退出条件：单一 ShumeiVPN 安装包能在干净机器完成安装和连接，卸载不破坏其他 VPN 产品。

### Phase 4：高级功能

- PKCS#11、静态/动态 challenge、PLAP 评估。
- 高级配置编辑器、服务器/运维模式和企业策略。
- 自动更新、崩溃转储、可脱敏支持包。

## 10. 第一批代码模块

建议在同一仓库逐步增加：

```text
src\ShumeiVPN.Contracts\      IPC DTO、错误码、事件模型
src\ShumeiVPN.Service\        Windows Service、ACL、会话管理
src\ShumeiVPN.OpenVpn\        参数生成、management client、日志解析
src\ShumeiVPN.Security\       凭据、路径沙箱、配置策略
src\ShumeiVPN.UI\             后续替换 PowerShell UI
installer\                     MSI/bootstrapper
eng\                           获取、校验、构建和测试脚本
tests\profiles\               仅含脱敏测试配置
third_party\licenses\         许可证和 notices
```

第一批接口：

```text
ListProfiles
ImportProfile
ValidateProfile
Connect(profileId)
Disconnect(profileId)
Reconnect(profileId)
ProvideCredential(sessionId, requestId, secret)
GetSession(profileId)
SubscribeEvents
CollectDiagnostics(profileId, redact=true)
```

## 11. 验收标准

独立软件的最低验收标准：

- 在未安装官方 OpenVPN 的 Windows 10/11 x64 干净虚拟机上安装成功。
- 应用目录之外没有依赖 `C:\Program Files\OpenVPN` 的路径。
- 官方 OpenVPN 与 ShumeiVPN 可以同时安装和分别连接，不互相停止服务或覆盖配置。
- 当前公司 `.ovpn` 能连接，DCO 不兼容时能解释原因并正确回退。
- 连接、断开、重连、开机自动连接、凭据重试、网络切换和睡眠恢复通过。
- DNS、IPv4/IPv6、路由、代理和 kill/reconnect 行为符合 profile。
- UI 不需要管理员权限；只有安装、驱动和服务运维需要提权。
- 密码不落入明文配置、日志、诊断包或进程命令行。
- 卸载后删除 Shumei 自有服务/数据，且不破坏共享或其他产品使用的驱动。
- 发布包带签名、哈希、SBOM、许可证和对应源码说明。

## 12. 当前设计决策

已决定：

- 使用原 OpenVPN 引擎保证协议与配置兼容，不重写 VPN 协议栈。
- 不复用官方 `OpenVPNService` 作为最终控制面。
- 新建 ShumeiVPN 自有 Windows 服务，以 management interface 控制单会话。
- 第一阶段仅支持 Windows x64，ARM64/x86 后续以独立 runtime 清单扩展。
- DCO 优先，Wintun/TAP 回退。
- 正式产品用安装器，不以复制 Program Files 或 ZIP 脚本作为最终交付。

待产品/IT 确认但不阻塞 Phase 0/1：

- 是否必须支持多条 VPN 同时连接。
- 是否需要 Windows 登录前连接（PLAP）。
- 是否允许管理员批准的 `up/down` 脚本和第三方插件。
- 是否需要把 OpenVPN server 模式暴露给最终用户。
- 正式代码签名证书、安装器技术和企业更新渠道。

## 13. 官方技术依据

- OpenVPN 2.7 manual：https://openvpn.net/community-docs/community-articles/openvpn-2-7-manual.html
- OpenVPN management interface：https://openvpn.net/community-docs/management-interface.html
- OpenVPN Community 下载与 Windows 发行组件：https://openvpn.net/community/
- OpenVPN 源码与 GPL-2.0 许可证：https://github.com/OpenVPN/openvpn
- TAP-Windows 签名驱动安装说明：https://community.openvpn.net/Pages/Managing%20TAP-Windows%20drivers
