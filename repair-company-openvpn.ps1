param([string]$SourceDir)

$ErrorActionPreference = 'Stop'

$script:AppRoot = Split-Path -Parent $PSCommandPath

. (Join-Path $script:AppRoot 'ShumeiVPN-lib.ps1')

$config = Load-ShumeiConfig (Join-Path $script:AppRoot 'shumei-config.json')
if (-not $config) {
    Write-Host "No shumei-config.json found. Please run Import-ShumeiConfig.ps1 first."
    exit 1
}

$username = $config.username
$configAutoDir = Expand-ConfigTokens $config.openvpn.config_auto_dir $username $script:AppRoot
$templatePath = Join-Path $script:AppRoot $config.openvpn.template_ovpn
$privateEngine = Join-Path $script:AppRoot 'runtime\openvpn\2.7.5\bin\openvpn.exe'

if ($username -eq 'your-username') {
    Write-Host "Config not personalized. Please run Import-ShumeiConfig.ps1 first."
    exit 1
}

$backupRoot = Join-Path $env:ProgramData 'ShumeiVPN\backups'
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'

Write-Host "ShumeiVPN Repair Tool"
Write-Host "Username: $username"
Write-Host "Config Auto Dir: $configAutoDir"
Write-Host "Engine: $privateEngine"
Write-Host ""

$sourceDirToUse = $SourceDir
if (-not $sourceDirToUse -or -not (Test-Path -LiteralPath $sourceDirToUse)) {
    Write-Host "No valid -SourceDir supplied. Trying config/ directory in app root..."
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

if (-not (Test-Path -LiteralPath $privateEngine)) {
    Write-Host "Private OpenVPN engine is missing: $privateEngine"
    exit 1
}

New-Item -ItemType Directory -Force -Path $configAutoDir, $backupRoot | Out-Null

$backupDir = Join-Path $backupRoot $stamp
New-Item -ItemType Directory -Force -Path $backupDir | Out-Null

foreach ($dir in @($configAutoDir)) {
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

Remove-AdminWlanOverrides $config.route_cleanup

Get-NetIPAddress -AddressFamily IPv4 |
    Where-Object { $_.InterfaceAlias -match 'OpenVPN|TAP|WLAN|Wi-Fi|Ethernet' } |
    Select-Object InterfaceAlias, IPAddress, PrefixLength, AddressState |
    Format-Table -AutoSize

Write-Host "Repair complete. Backups saved to $backupDir"
Write-Host "Open 数美VPN and click 启动连接 to start the private OpenVPN engine."
