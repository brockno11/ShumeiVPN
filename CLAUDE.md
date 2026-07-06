# CLAUDE.md

ShumeiVPN 是一个 Windows 桌面工具，用 PowerShell + Windows Forms 实现对 OpenVPN 公司内网连接的管理。

## 项目架构

- **入口点**: `ShumeiVPN.exe` (C# 启动器) → `ShumeiVPN.ps1` (主脚本)
- **启动器**: `ShumeiVpnLauncher.cs` — 编译为 exe，申请管理员权限并隐藏启动 PowerShell
- **主脚本**: `ShumeiVPN.ps1` — GUI + 服务控制 + 站点检测 + 日志查看 + 诊断
- **配置**: `company-vpn-sites.json` — 公司内网站点清单
- **工具**: `ShumeiVPN-selfcheck.ps1` — 命令行自检
- **修复**: `repair-company-openvpn.ps1` — 一键恢复 OpenVPN 配置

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

2. **路径硬编码**: 当前包含 `EDY` 用户名、`zhangshuo` 证书名、WeMail 缓存路径等个人化路径

3. **OpenVPN 依赖**:
   - 服务名: `OpenVPNService` / `OpenVPNServiceInteractive`
   - 配置路径: `C:\Program Files\OpenVPN\config-auto\zhangshuo.ovpn`
   - VPN 网段: `10.8.x.x`

## 构建/运行

- **运行**: 双击 `ShumeiVPN.exe`（需要管理员权限）
- **调试**: 直接运行 `ShumeiVPN.ps1`
- **重新编译启动器**: `csc ShumeiVpnLauncher.cs` (需要 .NET Framework SDK)
- **自检**: `powershell -File ShumeiVPN-selfcheck.ps1`

## 关键函数

| 函数 | 用途 |
|------|------|
| `Get-SiteItems` | JSON 站点数组规范化（必须用于所有 ConvertFrom-Json 站点读取） |
| `Test-Sites` | 后台子进程执行站点 HTTP/TCP 检测 |
| `Test-Remotes` | 后台子进程执行 VPN 入口 TCP 检测 |
| `Poll-Checks` | 500ms 轮询子进程 JSONL 输出 |
| `Get-OpenVpnLogFiles` | 扫描多目录获取最新日志文件 |
| `Refresh-LogList` | 刷新日志下拉框 |
| `Refresh-LogView` | 读取并显示日志内容 |
| `Apply-ResponsiveLayout` | 响应式布局调整 |
| `Resize-ProgressFill` | 自绘进度条宽度计算 |

## 文件安全

- `.gitignore` 已配置排除证书、密钥、`.auth`、`.ovpn`、`.exe` 等敏感文件
- `repair-company-openvpn.ps1` 包含证书来源路径，谨慎分享

## 修改注意事项

1. 修改 `ShumeiVPN.ps1` 后必须运行 AST 解析验证:
   ```powershell
   $tokens = $null; $errors = $null
   [System.Management.Automation.Language.Parser]::ParseFile(
     (Resolve-Path .\ShumeiVPN.ps1), [ref]$tokens, [ref]$errors) | Out-Null
   $errors.Count  # 应为 0
   ```
2. 检测子进程的脚本模板是动态生成的（在 `$job` here-string 中），修改检测逻辑需要在主进程和子进程两处同步
3. Windows PowerShell 5.1 对 JSON 数组处理不稳定，必须使用 `Get-SiteItems` 函数
4. 不要在脚本中硬编码 IP 地址、证书文件名、用户名等敏感信息
