$ErrorActionPreference = 'Stop'

$script:AppRoot = Split-Path -Parent $PSCommandPath

. (Join-Path $script:AppRoot 'ShumeiVPN-lib.ps1')

$config = Load-ShumeiConfig (Join-Path $script:AppRoot 'shumei-config.json')
if (-not $config) {
    Write-Host "No shumei-config.json found. Please run Import-ShumeiConfig.ps1 first."
    exit 1
}

$username = $config.username
$configAutoDir = $config.openvpn.config_auto_dir
$templatePath = Join-Path $script:AppRoot $config.openvpn.template_ovpn
$serviceName = $config.openvpn.service_name
$interactiveServiceName = $config.openvpn.interactive_service_name

if ($username -eq 'your-username') {
    Write-Host "Config not personalized. Please run Import-ShumeiConfig.ps1 first."
    exit 1
}

$sourceConfigDir = 'C:\Users\EDY\AppData\Roaming\Tencent\WeMail\cache\attach\1447651232\b8717d9c4fa230c8\36b641162ab13c8f\packages\config\backup'
$userConfigDir = "$env:USERPROFILE\OpenVPN\config"
$backupRoot = "$env:USERPROFILE\OpenVPN\repair-backups"
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'

Write-Host "ShumeiVPN Repair Tool"
Write-Host "Username: $username"
Write-Host "Config Auto Dir: $configAutoDir"
Write-Host "Source Dir: $sourceConfigDir"
Write-Host ""

$sourceDirToUse = $sourceConfigDir
if (-not (Test-Path $sourceConfigDir)) {
    Write-Host "Default source directory not found: $sourceConfigDir"
    Write-Host "Trying config/ directory in app root..."
    $appConfigDir = Join-Path $script:AppRoot "config\$username"
    if (Test-Path $appConfigDir) {
        $sourceDirToUse = $appConfigDir
        Write-Host "Using: $sourceDirToUse"
    } else {
        $sourceDirToUse = Join-Path $script:AppRoot 'config\backup'
        if (Test-Path $sourceDirToUse) {
            Write-Host "Using: $sourceDirToUse"
        } else {
            Write-Host "No config source found. Please specify a valid config directory."
            exit 1
        }
    }
}

New-Item -ItemType Directory -Force -Path $userConfigDir, $configAutoDir, $backupRoot | Out-Null

$backupDir = Join-Path $backupRoot $stamp
New-Item -ItemType Directory -Force -Path $backupDir | Out-Null

foreach ($dir in @($userConfigDir, $configAutoDir)) {
    if (Test-Path $dir) {
        Copy-Item -Path (Join-Path $dir '*') -Destination $backupDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

try {
    Install-OpenVpnConfig `
        -SourceDir $sourceDirToUse `
        -TargetDir $configAutoDir `
        -Username $username `
        -Password '' `
        -Remotes $config.openvpn.remotes `
        -TemplatePath $templatePath

    Write-Host "Config files installed to $configAutoDir"
} catch {
    Write-Host "Install failed: $_"
    Write-Host "Trying alternative: copy from $sourceDirToUse to $configAutoDir"
    $requiredFiles = @('ca.crt', 'ta.key', "$username.crt", "$username.key")
    foreach ($file in $requiredFiles) {
        $src = Join-Path $sourceDirToUse $file
        if (Test-Path $src) {
            Copy-Item $src (Join-Path $configAutoDir $file) -Force
        } else {
            Write-Host "WARNING: Missing $src"
        }
    }
    Write-Host "Files copied. You may need to manually create $username.ovpn and $username.auth"
}

Set-Service $serviceName -StartupType Automatic

try {
    Stop-Service $interactiveServiceName -Force -ErrorAction SilentlyContinue
} catch {}

try {
    Get-Process openvpn-gui -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
} catch {}

Restart-Service $serviceName -Force

Start-Sleep -Seconds 8

Remove-AdminWlanOverrides $config.route_cleanup

Get-Service $serviceName, $interactiveServiceName -ErrorAction SilentlyContinue |
    Select-Object Name, Status, StartType |
    Format-Table -AutoSize

Get-NetIPAddress -AddressFamily IPv4 |
    Where-Object { $_.InterfaceAlias -match 'OpenVPN|TAP|WLAN|Wi-Fi|Ethernet' } |
    Select-Object InterfaceAlias, IPAddress, PrefixLength, AddressState |
    Format-Table -AutoSize

Write-Host "Repair complete. Backups saved to $backupDir"
