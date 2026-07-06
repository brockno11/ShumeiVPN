# ShumeiVPN 交接文档

ShumeiVPN（数美VPN）是一个 Windows 桌面工具，用于管理公司内网 VPN 连接。将连接控制、状态查看、站点检测、入口检测、日志查看和配置修复集中到一个中文图形界面中。底层基于 OpenVPN 引擎，通过 PowerShell + Windows Forms 实现图形界面，外层使用 C# 启动器实现一键提权启动。

**🆕 多用户支持**：软件已通用化，任何同事都可以通过导入向导（`Import-ShumeiConfig.ps1`）自助配置 VPN。不再需要手动编辑脚本或复制证书路径。

## 🚀 新员工配置流程

1. 新员工收到公司邮件（包含用户名、密码、OpenVPN 配置压缩包）
2. 解压配置压缩包到任意目录（包含 `ca.crt`、`ta.key`、`<用户名>.crt`、`<用户名>.key`）
3. 右键 → 使用 PowerShell 运行 `Import-ShumeiConfig.ps1`
4. 按照向导完成 4 步配置：选择目录 → 确认用户名密码 → 预览 → 安装
5. 双击 `ShumeiVPN.exe` 即可使用

配置信息保存在 `shumei-config.json` 中，所有脚本自动读取。如需修改密码或更换证书，重新运行导入向导即可。

## 启动链路

1. 用户双击 `ShumeiVPN.exe`。
2. `ShumeiVpnLauncher.cs` 编译出的启动器查找同目录的 `ShumeiVPN.ps1`。
3. 启动器用 `powershell.exe -STA -WindowStyle Hidden -NoProfile -ExecutionPolicy Bypass` 运行脚本，并通过 `Verb = runas` 触发管理员权限。
4. `ShumeiVPN.ps1` 加载 Windows Forms 界面，管理 `OpenVPNService`，读取 OpenVPN 配置、路由、日志和检测清单。

如果直接运行 `ShumeiVPN.ps1`，脚本也会先检查管理员权限；权限不足时会重新提权启动自身。

## 文件说明

- `ShumeiVPN.ps1`：主程序。负责 GUI、OpenVPN 服务控制、站点检测、VPN 入口检测、日志查看、路由展示、诊断报告导出。自动从 `shumei-config.json` 读取用户配置。
- `ShumeiVPN.exe`：C# 启动器编译产物，用于双击启动并提权。
- `ShumeiVpnLauncher.cs`：启动器源码。
- `ShumeiVPN-lib.ps1`：🆕 共享函数库。提供配置读写、证书检测、OVPN 生成、认证文件创建、路由清理等通用函数。被所有其他脚本 dot-source 引用。
- `shumei-config.json`：🆕 用户配置文件。存储用户名、OpenVPN 路径、VPN 入口、日志目录、路由清理规则。由导入向导自动生成。模板文件 `shumei-config.example.json` 在仓库中。
- `Import-ShumeiConfig.ps1`：🆕 配置导入向导。4 步 GUI 引导新员工完成 VPN 配置：选择证书目录 → 确认用户名密码 → 预览 → 安装。
- `config\.ovpn`：🆕 OpenVPN 配置模板。使用占位符 `__USERNAME__`、`__REMOTE1_HOST__` 等，由导入向导和修复脚本自动替换。
- `company-vpn-sites.json`：公司内网站点检测清单。
- `repair-company-openvpn.ps1`：OpenVPN 配置修复脚本。已重构为使用共享库和配置文件，支持多用户。
- `ShumeiVPN-selfcheck.ps1`：命令行自检脚本，用于快速检查服务、VPN IP、路由、站点和入口。已重构为使用共享库和配置文件。
- `ShumeiVPN.ico`、`ShumeiVPN-mark.png`、`ShumeiVPN-logo.png`：界面图标和品牌图片。

## OpenVPN 依赖

当前工具默认使用 Windows OpenVPN 服务模式：

- 核心服务：`OpenVPNService`
- 交互服务：`OpenVPNServiceInteractive`
- 主配置文件：`C:\Program Files\OpenVPN\config-auto\zhangshuo.ovpn`
- 远端入口来自 `.ovpn` 中的 `remote` 行，例如 `openv.fengkongcloud.cn 65001`。

主界面顶部的“启动连接”“重新连接”“断开”按钮本质上是在控制 `OpenVPNService`。启动和重新连接后，脚本会删除历史排障时产生的 `49.233.125.100` WLAN 临时路由覆盖，避免公司管理后台绕过 VPN。

## 公司网站检测

站点来源是 `company-vpn-sites.json`。每条记录包含：

```json
{
  "name": "Jira",
  "url": "http://jira.ishumei.com/secure/Dashboard.jspa"
}
```

检测流程：

1. 主界面读取 JSON 并规范化为逐条站点对象。
2. 点击“检测公司网站”时，主程序启动一个隐藏 PowerShell 子进程，避免长时间 HTTP 检测卡住 GUI。
3. 子进程逐个站点执行 DNS 解析、路由查询和 HTTP/TCP 可达性检测。
4. 子进程把事件写入临时 JSONL 文件，包括 `SiteStart`、`SiteDone`、`Complete`。
5. 主界面用 500ms 轮询读取 JSONL 文件，逐条更新活动流和站点表格。

可达性判定：

- HTTP 返回 `2xx` 或 `3xx`：结果为“通过”。
- HTTP 返回其他有效状态码，例如 `401`、`403`、`5xx`：结果为“可达”，说明网络通但服务端需要登录、权限或服务自身异常。
- HTTP 没有有效响应：回退 TCP 检测，HTTPS 默认测 443，HTTP 默认测 80。
- TCP 也失败：结果为“失败”。

注意：Windows PowerShell 5.1 对 `ConvertFrom-Json` 的数组展开行为容易把 JSON 数组合成一个对象传入管道，所以主程序和子进程都使用统一的站点规范化逻辑，确保 7 个站点逐条检测，而不是合成 1 条。

## VPN 入口检测

VPN 入口检测读取 `zhangshuo.ovpn` 里的 `remote` 行，然后逐个测试 TCP 端口连接。

界面会显示：

- 每个入口的 Host、Port、TCP 结果。
- 活动流中的逐条检测过程。
- “最近检测”中的汇总，例如 `16:53，1/2 可连接`。
- 顶部“连接入口”卡片中的 `x/y 可连`。

## 日志功能

日志页会自动查找本机最新 OpenVPN 日志，而不是只固定读取某一个旧文件。

当前扫描范围：

- `C:\ProgramData\OpenVPN\Log`
- `C:\Users\EDY\OpenVPN\log`
- `C:\Program Files\OpenVPN\log`
- `C:\Program Files\OpenVPN\logs`
- 脚本内置的候选日志路径

日志页顶部会显示日志来源、更新时间、文件大小，以及“最近有更新”或“当前日志未更新”。点击“刷新日志”会重新扫描最新日志并读取尾部内容。定时刷新状态时不会强制覆盖日志文本框，避免用户正在看日志时内容跳动。

如果日志停留在 `Need hold release from management interface`，通常说明看到的是 OpenVPN GUI/交互模式的旧日志，不一定是当前服务模式正在写入的日志。此时应优先看日志页顶部的“日志来源”和更新时间。

## 界面布局

主界面由三层组成：

1. 顶部状态区：Logo、连接状态、启动/断开/重连/刷新按钮。
2. 指标卡和主内容区：VPN 地址、VPN 路由、入口可达、代理旁路、连接入口，以及概览/站点/路由/日志/工具 Tab。
3. 活动流：实时显示检测和操作过程。

主内容区和活动流之间使用可拖拽分隔条。窗口拉高时可以给活动流更多空间，活动流最低保留 110px，默认约 180px。活动流标题、进度文字和进度条分开布局，避免文字遮挡。

## 配置修复脚本

`repair-company-openvpn.ps1` 用于恢复本机 OpenVPN 配置。它会：

1. 创建用户配置目录和服务配置目录。
2. 备份现有配置到 `C:\Users\EDY\OpenVPN\repair-backups`。
3. 从 WeMail 附件缓存目录复制 `ca.crt`、`ta.key`、`zhangshuo.crt`、`zhangshuo.key`。
4. 生成 `zhangshuo.ovpn`。
5. 设置 `OpenVPNService` 为自动启动。
6. 停止交互服务和 OpenVPN GUI，重启 OpenVPN 服务。

这个脚本包含个人化路径和证书文件名，交接给其他人前需要改成可配置项。

## 常见问题

### 公司网站检测显示 0/7

优先检查活动流是否逐条显示每个站点。如果又出现多个站点被合成一条，说明 JSON 数组展开逻辑被破坏。然后检查站点表格里的 DNS、路由和备注列。

### VPN 入口一个通一个不通

这是正常的排障信号。只要至少一个入口可连接，OpenVPN 仍可能成功连接；如果都失败，检查本地网络、公司入口、防火墙或运营商网络。

### 日志刷新后还是旧内容

看日志页顶部的更新时间。如果显示“当前日志未更新”，说明当前最新日志文件本身没有继续写入。需要确认 OpenVPN 服务是否真正重启，或者服务模式日志是否写到了其他目录。

### 页面大小不合适

可以拖动窗口大小，也可以拖动主内容和活动流之间的分隔条。站点表、路由表、日志框和活动流会跟随调整。

## 维护注意事项

- ✅ 项目已纳入 Git 版本管理。
- ✅ 软件已支持多用户，不再硬编码用户名和路径。所有个性化配置集中在 `shumei-config.json`。
- 不要把证书、私钥、账号密码或 `.auth` 文件提交到公开仓库（已通过 `.gitignore` 排除）。
- 如果要给其他同事使用，只需分享整个文件夹（或压缩包），他们运行导入向导即可完成配置。
- 如果要重新编译 `ShumeiVPN.exe`，需要使用 `ShumeiVpnLauncher.cs`，并确保输出文件和 `ShumeiVPN.ps1` 放在同一目录。
- 修改 `config\.ovpn` 模板会影响所有后续导入的用户，请谨慎测试后再提交。
- ⚠️ 所有 `.ps1` 文件必须用 UTF-8 with BOM 编码保存，否则 PowerShell 5.1 无法正确解析中文字符。

## 2026-07-06 改动完成记录

之前记录的所有未完成改动已全部完成并验证：

- ✅ **语法错误修复**：`ShumeiVPN.ps1` 第 281 行 `Sort-Object` 参数列表语法错误已修复，AST 解析通过。
- ✅ **多用户通用化**：创建了 `shumei-config.json` 配置系统、`ShumeiVPN-lib.ps1` 共享函数库、`Import-ShumeiConfig.ps1` 导入向导。
- ✅ **去除硬编码**：所有脚本不再包含 `zhangshuo`、`EDY` 等个人化路径，改为从配置文件动态读取。
- ✅ **路由清理配置化**：`49.233.125.100` 路由覆盖改为从 `route_cleanup` 配置项读取，可留空。
- ✅ **模板标准化**：`config\.ovpn` 使用显式占位符，包含完整的 `comp-lzo no`、`data-ciphers` 等现代配置。
- ✅ **修复脚本重构**：`repair-company-openvpn.ps1` 使用共享库，不再硬编码路径（WeMail 缓存路径作为备选源保留）。
- ✅ **自检脚本重构**：`ShumeiVPN-selfcheck.ps1` 使用共享库和配置文件，支持任意用户。
- ✅ **Git 仓库**：项目已纳入版本管理，`.gitignore` 排除敏感文件，提供 `shumei-config.example.json` 模板。
- ✅ **AST 验证**：全部 5 个 `.ps1` 文件通过 PowerShell AST 语法检查。
