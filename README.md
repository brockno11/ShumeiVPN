# ShumeiVPN 交接文档

ShumeiVPN 是一个 Windows 桌面小工具，用来把公司内网 OpenVPN 连接、状态查看、站点检测、入口检测、日志查看和配置修复集中到一个中文图形界面里。当前版本基于 PowerShell + Windows Forms 实现，外层用一个 C# 启动器申请管理员权限并隐藏 PowerShell 窗口。

## 启动链路

1. 用户双击 `ShumeiVPN.exe`。
2. `ShumeiVpnLauncher.cs` 编译出的启动器查找同目录的 `ShumeiVPN.ps1`。
3. 启动器用 `powershell.exe -STA -WindowStyle Hidden -NoProfile -ExecutionPolicy Bypass` 运行脚本，并通过 `Verb = runas` 触发管理员权限。
4. `ShumeiVPN.ps1` 加载 Windows Forms 界面，管理 `OpenVPNService`，读取 OpenVPN 配置、路由、日志和检测清单。

如果直接运行 `ShumeiVPN.ps1`，脚本也会先检查管理员权限；权限不足时会重新提权启动自身。

## 文件说明

- `ShumeiVPN.ps1`：主程序。负责 GUI、OpenVPN 服务控制、站点检测、VPN 入口检测、日志查看、路由展示、诊断报告导出。
- `ShumeiVPN.exe`：C# 启动器编译产物，用于双击启动并提权。
- `ShumeiVpnLauncher.cs`：启动器源码。
- `company-vpn-sites.json`：公司内网站点检测清单。
- `repair-company-openvpn.ps1`：OpenVPN 配置修复脚本，会复制证书/密钥、生成 `zhangshuo.ovpn`、设置服务自启动并重启服务。
- `ShumeiVPN-selfcheck.ps1`：命令行自检脚本，用于快速检查服务、VPN IP、路由、站点和入口。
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

- 当前项目不是 Git 仓库，建议后续纳入版本管理。
- 当前路径里包含 `EDY`、`zhangshuo`、WeMail 缓存路径和证书文件名，属于本机/个人化配置。
- 不要把证书、私钥、账号密码或 `.auth` 文件提交到公开仓库。
- 如果要给其他同事使用，建议把 OpenVPN 配置路径、用户名、证书来源、日志路径和站点清单做成配置项。
- 如果要重新编译 `ShumeiVPN.exe`，需要使用 `ShumeiVpnLauncher.cs`，并确保输出文件和 `ShumeiVPN.ps1` 放在同一目录。

## 2026-07-06 当前未完成改动记录

本节记录最近一次修改的进度，方便后续接手者继续处理。注意：当前 `ShumeiVPN.ps1` 在最后一轮修改后还没有通过 PowerShell AST 语法检查，因此不应直接视为稳定可运行版本。

### 已完成并写入脚本的改动

- 站点检测数组展开修复：
  - 增加了 `Get-SiteItems`，用于兼容 Windows PowerShell 5.1 对 `ConvertFrom-Json` 数组展开不稳定的问题。
  - 主进程 `Load-Sites` 和检测子进程中的 `$sites` 都改为通过 `Get-SiteItems` 规范化。
  - 公司网站检测成功数改为按 `SiteDone` 事件累计，不再只依赖 ListView 文本匹配。
  - 验证过 `company-vpn-sites.json` 可以展开为 7 条站点。

- 日志功能改造，部分完成：
  - 增加了 `Get-OpenVpnLogFiles`，扫描多个 OpenVPN 日志目录。
  - 增加了 `Refresh-LogList`，准备用于刷新日志下拉框。
  - 增加了 `Get-SelectedLogPath`，日志内容读取改为优先读取用户选择的日志。
  - 日志页新增了 `$logCombo` 下拉框。
  - 日志页按钮改为“刷新列表”“刷新内容”“打开日志文件”“打开日志目录”。
  - 定时刷新不再强制覆盖日志框，避免用户查看日志时内容跳动。

- UI/布局改造，部分完成：
  - 窗口 `MinimumSize` 从 `1060x800` 调整为 `920x650`。
  - 窗体和各个 Tab 页启用了 `AutoScroll`。
  - 主内容区和活动流区域已经使用 `SplitContainer`，活动流位于下方面板，理论上可以拖动调整高度。
  - 活动流标题、进度文字和进度条分离布局，避免互相遮挡。
  - 底部系统绿色 `ProgressBar` 替换为自绘 Panel 进度条，轨道为浅蓝，填充色使用 `$Colors.Blue`，与顶部主按钮配色一致。

### 当前卡住点

最后一次运行 PowerShell AST 解析时失败：

```powershell
$tokens = $null
$errors = $null
[System.Management.Automation.Language.Parser]::ParseFile((Resolve-Path .\ShumeiVPN.ps1), [ref]$tokens, [ref]$errors) | Out-Null
$errors | Select-Object Message, ErrorId, @{n='Line';e={$_.Extent.StartLineNumber}}, @{n='Column';e={$_.Extent.StartColumnNumber}}, @{n='Text';e={$_.Extent.Text}} | Format-List
```

错误信息：

```text
Message : Missing argument in parameter list.
ErrorId : MissingArgument
Line    : 281
Column  : 46
Text    : ,
```

后续接手者应先查看 `ShumeiVPN.ps1` 第 281 行附近。这个错误是在新增日志函数后出现的，优先检查 `Get-LogInfoText`、`Get-SelectedLogPath`、`Refresh-LogList`、`Refresh-LogView` 附近是否有 PowerShell 不接受的逗号参数写法、格式化表达式或括号问题。

### 建议继续步骤

1. 先修复 `ShumeiVPN.ps1` 第 281 行附近语法错误。
2. 再运行 AST 解析，直到输出 `AST Parse OK`。
3. 检查以下控件/函数引用是否全部存在并无拼写错误：
   - `$logCombo`
   - `$logInfoLabel`
   - `$progressTrack`
   - `$progressBar`
   - `Refresh-LogList`
   - `Refresh-LogView`
   - `Resize-ProgressFill`
   - `Apply-ResponsiveLayout`
4. 打开软件验证：
   - 窗口缩小时 Tab 页是否出现滚动条，按钮是否仍可点击。
   - 活动流区域是否可拖动调整高度。
   - 底部进度条是否变为蓝色。
   - 日志页是否能列出多个日志文件，并能刷新选中日志内容。
   - 公司网站检测是否逐条显示 7 个站点，并正确显示 `x/7 可达`。
