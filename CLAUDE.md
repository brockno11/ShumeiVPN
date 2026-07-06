# CLAUDE.md

ShumeiVPN（数美VPN）是一个 Windows 桌面工具，用 PowerShell + Windows Forms 实现公司内网 VPN 连接管理。支持多用户，通过内置导入面板自动配置。底层使用 OpenVPN 作为 VPN 引擎。

## 项目架构

```
ShumeiVPN.exe          ← 双击入口 (C# 启动器, 提权+隐藏窗口)
  └─ ShumeiVPN.ps1     ← 主 GUI 程序 (PowerShell + Windows Forms)
       ├─ shumei-config.json      ← 用户配置 (用户名, 路径, remotes, 日志目录)
       ├─ ShumeiVPN-lib.ps1       ← 共享函数库 (被所有脚本 dot-source)
       ├─ company-vpn-sites.json  ← 公司内网站点清单
       └─ config\.ovpn            ← OpenVPN 配置模板 (含占位符)

Import-ShumeiConfig.ps1  ← 新员工导入向导 (GUI, 4 步引导)
repair-company-openvpn.ps1 ← 配置修复脚本 (使用共享库)
ShumeiVPN-selfcheck.ps1    ← 命令行自检 (使用共享库)
ShumeiVpnLauncher.cs       ← C# 启动器源码
```

## 新员工上手流程

1. 员工收到邮件：用户名 + 密码 + 配置压缩包 (ca.crt, ta.key, `<username>.crt`, `<username>.key`)
2. 解压压缩包到任意目录
3. 运行 `Import-ShumeiConfig.ps1`（右键 → 使用 PowerShell 运行）
4. 向导自动检测用户名 → 输入密码 → 一键安装
5. 安装完成，双击 `ShumeiVPN.exe` 即可使用

## 技术栈

- **PowerShell 5.1** (Windows 内置，不支持 7.x 语法)
- **Windows Forms** (.NET Framework)
- **C#** (仅启动器)
- **OpenVPN** (服务模式)

## 关键限制

1. **PowerShell 5.1 语法限制**:
   - 无 `??`、`?.`、三元运算符
   - `ConvertFrom-Json` 数组展开不稳定 → 所有 JSON 站点读取必须经过 `Get-SiteItems` 规范化
   - `-STA` 模式必须用于 Windows Forms
   - 脚本文件必须使用 **UTF-8 with BOM** 编码

2. **OpenVPN 依赖**:
   - 服务名: `OpenVPNService` / `OpenVPNServiceInteractive`
   - 配置路径: `C:\Program Files\OpenVPN\config-auto\<username>.ovpn`
   - VPN 网段: `10.8.x.x`
   - 认证文件: `<username>.auth` (用户名\n密码)

3. **配置模板**: `config\.ovpn` 使用占位符 `__USERNAME__`, `__REMOTE1_HOST__`, `__REMOTE1_PORT__` 等

## 共享函数库 (`ShumeiVPN-lib.ps1`)

| 函数 | 用途 |
|------|------|
| `Load-ShumeiConfig` | 读取并验证 shumei-config.json |
| `Save-ShumeiConfig` | 保存配置到文件 |
| `Expand-ConfigTokens` | 展开配置中的 `{username}`, `{userprofile}` 占位符 |
| `Get-CertUsername` | 从证书文件名/CN 自动检测用户名 |
| `Get-CertSubjectCN` | 解析 X.509 证书的 Subject CN |
| `New-OvpnConfigFromTemplate` | 从模板生成 .ovpn 文件 |
| `New-AuthFile` | 创建 OpenVPN 认证文件 |
| `Install-OpenVpnConfig` | 一键安装：复制证书 → 生成 .ovpn → 创建 .auth |
| `Remove-AdminWlanOverrides` | 清理配置中指定的 WLAN 路由覆盖 |
| `Get-RemoteEndpoints` | 解析 .ovpn 中的 remote 行 |
| `Get-VpnIPv4` | 获取 VPN 虚拟网卡 IPv4 地址 |
| `Get-VpnRoutes` | 获取 VPN 路由表 |
| `Get-LatestLogPath` | 扫描多目录获取最新日志文件 |

## shumei-config.json 结构

```json
{
  "version": "1.0",
  "username": "zhangshuo",
  "openvpn": {
    "install_path": "C:\\Program Files\\OpenVPN",
    "config_auto_dir": "C:\\Program Files\\OpenVPN\\config-auto",
    "template_ovpn": "config\\.ovpn",
    "service_name": "OpenVPNService",
    "remotes": [{"host": "...", "port": 65001}, ...],
    "log_dirs": ["C:\\ProgramData\\OpenVPN\\Log", "{userprofile}\\OpenVPN\\log", ...]
  },
  "company": {"sites_file": "company-vpn-sites.json"},
  "route_cleanup": [{"destination": "49.233.125.100", "mask": "255.255.255.255"}]
}
```

**占位符**: `{username}` → 用户名, `{userprofile}` → `$env:USERPROFILE`

## 文件安全

- `.gitignore` 排除: `*.crt`, `*.key`, `*.auth`, `*.ovpn`, `ShumeiVPN.exe`, `shumei-config.json`
- `shumei-config.example.json` 作为模板存在于仓库中
- 不要在脚本中硬编码 IP 地址、证书文件名、用户名等敏感信息

## 修改注意事项

1. 修改任何 `.ps1` 后必须运行 AST 验证:
   ```powershell
   $errors = $null
   [System.Management.Automation.Language.Parser]::ParseFile(
     (Resolve-Path .\Script.ps1), [ref]$null, [ref]$errors) | Out-Null
   $errors.Count  # 应为 0
   ```
2. 检测子进程的脚本模板在 `$job` here-string 中动态生成，修改检测逻辑需主进程和子进程两处同步
3. 所有 JSON 站点读取必须使用 `Get-SiteItems` 规范化
4. 新增脚本文件必须用 UTF-8 with BOM 编码保存
5. 共享函数应放入 `ShumeiVPN-lib.ps1`，避免在多处重复实现
