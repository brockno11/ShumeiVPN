$ErrorActionPreference = 'Stop'

$sourceConfigDir = 'C:\Users\EDY\AppData\Roaming\Tencent\WeMail\cache\attach\1447651232\b8717d9c4fa230c8\36b641162ab13c8f\packages\config\backup'
$userConfigDir = 'C:\Users\EDY\OpenVPN\config'
$autoConfigDir = 'C:\Program Files\OpenVPN\config-auto'
$backupRoot = 'C:\Users\EDY\OpenVPN\repair-backups'
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'

New-Item -ItemType Directory -Force -Path $userConfigDir, $autoConfigDir, $backupRoot | Out-Null

$backupDir = Join-Path $backupRoot $stamp
New-Item -ItemType Directory -Force -Path $backupDir | Out-Null

foreach ($dir in @($userConfigDir, $autoConfigDir)) {
    if (Test-Path $dir) {
        Copy-Item -Path (Join-Path $dir '*') -Destination $backupDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

$requiredFiles = @('ca.crt', 'ta.key', 'zhangshuo.crt', 'zhangshuo.key')
foreach ($file in $requiredFiles) {
    $src = Join-Path $sourceConfigDir $file
    if (-not (Test-Path $src)) {
        throw "Missing source file: $src"
    }
    Copy-Item $src (Join-Path $userConfigDir $file) -Force
    Copy-Item $src (Join-Path $autoConfigDir $file) -Force
}

foreach ($dir in @($userConfigDir, $autoConfigDir)) {
    $authPath = Join-Path $dir 'zhangshuo.auth'
    if (-not (Test-Path $authPath)) {
        throw "Missing auth file: $authPath"
    }
}

$ovpn = @'
client
dev tun
proto tcp
resolv-retry infinite
nobind
remote openv.fengkongcloud.cn 65001
remote 111.204.21.153 65001
comp-lzo no
allow-compression asym
ca ca.crt
cert zhangshuo.crt
key zhangshuo.key
tls-auth ta.key 1
keepalive 10 120
persist-key
persist-tun
verb 5
cipher AES-256-CBC
data-ciphers AES-256-CBC
data-ciphers-fallback AES-256-CBC
;redirect-gateway
route-method exe
route-delay 2
auth-user-pass zhangshuo.auth
'@

Set-Content -Path (Join-Path $userConfigDir 'zhangshuo.ovpn') -Value $ovpn -Encoding ASCII
Set-Content -Path (Join-Path $autoConfigDir 'zhangshuo.ovpn') -Value $ovpn -Encoding ASCII

Set-Service OpenVPNService -StartupType Automatic

try {
    Stop-Service OpenVPNServiceInteractive -Force -ErrorAction SilentlyContinue
} catch {}

try {
    Get-Process openvpn-gui -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
} catch {}

Restart-Service OpenVPNService -Force

Start-Sleep -Seconds 8

# admin.ishumei.com must use the VPN route. Remove the temporary WLAN override
# if it was created during earlier troubleshooting.
& route.exe delete 49.233.125.100 mask 255.255.255.255 2>$null | Out-Null

Get-Service OpenVPNService, OpenVPNServiceInteractive -ErrorAction SilentlyContinue |
    Select-Object Name, Status, StartType |
    Format-Table -AutoSize

Get-NetIPAddress -AddressFamily IPv4 |
    Where-Object { $_.InterfaceAlias -match 'OpenVPN|TAP|WLAN|Wi-Fi|Ethernet' } |
    Select-Object InterfaceAlias, IPAddress, PrefixLength, AddressState |
    Format-Table -AutoSize

Write-Host "Repair complete. Backups saved to $backupDir"
