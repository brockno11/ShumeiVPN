# ShumeiVPN.Service

`ShumeiVPN.Service` 是数美VPN 的特权控制面。它以 Windows Service 运行，负责校验并启动应用目录内固定版本的 OpenVPN Community 引擎。

当前 IPC：本机命名管道 `ShumeiVPN.Service.v1`，UTF-8 单行 JSON，一次连接一个请求/响应。

支持命令：

- `ping`
- `status`
- `list-profiles`
- `connect`（需要 `profile`）
- `reconnect`（需要 `profile`）
- `disconnect`

安全边界：

- 拒绝网络登录 SID，只允许本机 SYSTEM、管理员和已认证用户访问管道。
- OpenVPN 引擎必须匹配固定 SHA-256。
- profile 名称只能是安全文件名，配置只能来自 `C:\ProgramData\ShumeiVPN\profiles`。
- 服务模式拒绝脚本、插件、自定义 management、日志/PID 覆盖以及外部代码提供程序指令。
- 密码不得进入 IPC、命令行或服务日志。凭据事件将在 management interface 阶段实现。
