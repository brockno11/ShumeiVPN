# Phase 1 implementation status

更新日期：2026-07-10

## 已完成

- 锁定 OpenVPN Community 2.7.5 / Windows I001 / commit `b25bb2a8bda814edab39b4246d4e296330a7a29e`。
- 从官方 MSI 提取数美VPN 私有 runtime，并逐文件校验 SHA-256。
- 校验官方 MSI 的 OpenVPN Inc. Authenticode 签名。
- 放入 OpenVPN、openvpn-build、ovpn-dco-win 2.8.3、tap-windows6 9.27.0 完整源码。
- 放入实际链接依赖 OpenSSL 3.6.3、LZO 2.10、LZ4 1.10.0、pkcs11-helper 1.31.0 的完整源码。
- 保留未经修改且经过哈希校验的原始源码归档。
- 放入 DCO/TAP amd64 官方 Merge Module，供正式 MSI 使用。
- 放入 GPL-2.0、第三方 notices 和来源/哈希元数据。
- GUI 显示“数美VPN / 基于 OpenVPN Community 构建”。
- GUI 优先启动应用目录中的私有 `openvpn.exe`，不再优先控制官方 OpenVPNService。
- 新用户配置迁移到 `C:\ProgramData\ShumeiVPN\profiles`，日志迁移到 `C:\ProgramData\ShumeiVPN\logs`。
- 配置导入、修复和自检脚本已识别私有 runtime。
- 打包脚本会携带 runtime、完整源码、驱动模块、许可证和工程脚本。

## 当前过渡实现

Phase 1 由管理员权限 GUI 直接启动私有 `openvpn.exe`，PID 存放在 `C:\ProgramData\ShumeiVPN\run\openvpn.pid`。这是为了尽快解除对官方 OpenVPN 安装目录和服务的依赖。

## 尚未完成

- `ShumeiVPN.Service` Windows Service 与受 ACL 保护的 Named Pipe。
- OpenVPN management interface 的凭据、状态、流量和 challenge 事件处理。
- 正式 MSI/bootstrapper 对 DCO/TAP Merge Module 的安装、升级、修复与卸载。
- 明文 `.auth` 向 Credential Manager/DPAPI 的迁移。
- GUI 以普通用户权限运行；当前仍因直接控制引擎而提权。
- 干净 Windows 10/11 虚拟机安装测试。
- 代码签名、SBOM 和自动更新。

因此，当前产物已经是“源码与 runtime 自包含的数美VPN 目录”，但尚不能宣称正式安装器完成。下一阶段必须先实现 `ShumeiVPN.Service` 和 MSI 驱动安装，然后才能在没有任何 VPN 驱动的干净机器上交付。
