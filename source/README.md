# ShumeiVPN source bundle

此目录用于随 ShumeiVPN 安装和发布的可审计源码。

- `openvpn/openvpn-2.7.5`：实际随产品发行的 OpenVPN 引擎对应源码，提交 `b25bb2a8bda814edab39b4246d4e296330a7a29e`。
- `openvpn/openvpn-build-I001`：官方 Windows I001 构建与 MSI 源码，提交 `615e4530a369fe0d4f68eb3543fb85585895837a`。
- `drivers/ovpn-dco-win-2.8.3`：DCO Windows 驱动源码，提交 `435b881caab4e4303a23eb00b373eee3caf37903`。
- `drivers/tap-windows6-9.27.0`：TAP-Windows6 驱动源码，提交 `0cad8664c2a51832df61f2e1853b6da317d1c129`。
- `dependencies/openssl-3.6.3`：OpenSSL 3.6.3 源码。
- `dependencies/lzo-2.10`：LZO 2.10 源码。
- `dependencies/lz4-1.10.0`：LZ4 1.10.0 源码。
- `dependencies/pkcs11-helper-1.31.0`：pkcs11-helper 1.31.0 源码；OpenVPN 自带的 vcpkg patches 位于 OpenVPN 源码树中。

版本、上游 URL 和 SHA-256 记录在 `eng/openvpn-dependencies.json`。运行 `eng/Sync-OpenVpn.ps1` 可重新获取、校验并展开这些源码，同时准备数美VPN 私有 runtime。

`archives` 保存经过 SHA-256 校验的原始上游源码包。`openvpn-build` 在 Windows 上无法直接还原 Linux 符号链接，因此可浏览目录使用固定 Git 提交展开，同时保留未经修改的原始 tar.gz 作为完整源码。

ShumeiVPN 自己的界面、安装器、脚本和后续 Windows Service 源码位于仓库根目录及后续 `src`/`installer` 目录；正式打包时也必须放入安装目录的 `source/ShumeiVPN` 快照。

`vcruntime140.dll` 是微软可再发行系统运行库，不提供公开对应源码；它被作为系统运行组件单独标识，不计入“可修改的开源源码”范围。
