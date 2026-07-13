$ErrorActionPreference = 'Stop'

$script:AppRoot = Split-Path -Parent $PSCommandPath
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$outputDir = Join-Path $script:AppRoot "dist\ShumeiVPN-$stamp"
$zipPath = Join-Path $script:AppRoot "dist\ShumeiVPN-$stamp.zip"

Write-Host "========================================" -ForegroundColor Cyan
Write-Host "  ShumeiVPN Distribution Builder" -ForegroundColor Cyan
Write-Host "========================================" -ForegroundColor Cyan
Write-Host ""

# ========== PRE-FLIGHT CHECK ==========
Write-Host "[1/5] Pre-flight checks..." -ForegroundColor Cyan

$required = @(
    'ShumeiVPN.exe',
    'ShumeiVPN.Service.exe',
    'ShumeiVPN.ps1',
    'ShumeiVPN-lib.ps1',
    'ShumeiVPN-selfcheck.ps1',
    'Uninstall-ShumeiVPN.ps1',
    'ShumeiVPN.ico',
    'ShumeiVPN-mark.png',
    'company-vpn-sites.json',
    'shumei-config.example.json',
    'Setup.bat',
    'Setup-ShumeiVPN.ps1',
    'Package-ShumeiVPN.ps1',
    'Import-ShumeiConfig.ps1',
    'repair-company-openvpn.ps1',
    'config\.ovpn',
    'runtime\openvpn\2.7.5\bin\openvpn.exe',
    'source\openvpn\openvpn-2.7.5\src\openvpn\openvpn.c',
    'source\openvpn\openvpn-build-I001\windows-msi\version.m4',
    'source\dependencies\openssl-3.6.3\VERSION.dat',
    'source\dependencies\lzo-2.10\README',
    'source\dependencies\lz4-1.10.0\README.md',
    'source\dependencies\pkcs11-helper-1.31.0\README',
    'drivers\amd64\ovpn-dco-amd64-2.8.3.msm',
    'drivers\amd64\tap-windows-9.27.0-I0-amd64.msm',
    'licenses\OpenVPN-2.7.5-license.txt',
    'eng\openvpn-dependencies.json'
    'src\ShumeiVPN.Service\EngineManager.cs'
)

$missing = @()
foreach ($f in $required) {
    if (-not (Test-Path (Join-Path $script:AppRoot $f))) {
        $missing += $f
    }
}

if ($missing.Count -gt 0) {
    Write-Host "  FAIL: Missing required files:" -ForegroundColor Red
    foreach ($m in $missing) { Write-Host "    - $m" -ForegroundColor Red }
    Write-Host ""
    Write-Host "  Please ensure all files are present before packaging." -ForegroundColor Yellow
    exit 1
}
Write-Host "  All required files present." -ForegroundColor Green

# ========== DISTRIBUTION FILES ==========
Write-Host "[2/5] Collecting distribution files..." -ForegroundColor Cyan

$distFiles = @(
    # Core runtime
    'ShumeiVPN.exe',
    'ShumeiVPN.Service.exe',
    'ShumeiVPN.ps1',
    'ShumeiVPN-lib.ps1',
    'ShumeiVPN-selfcheck.ps1',
    'Uninstall-ShumeiVPN.ps1',

    # Setup & import
    'Setup.bat',
    'Setup-ShumeiVPN.ps1',
    'Package-ShumeiVPN.ps1',
    'Import-ShumeiConfig.ps1',
    'repair-company-openvpn.ps1',

    # Configuration
    'company-vpn-sites.json',
    'shumei-config.example.json',
    'config\.ovpn',

    # Branding
    'ShumeiVPN.ico',
    'ShumeiVPN-mark.png',
    'ShumeiVPN-mark.ico',
    'ShumeiVPN-logo.png',

    # Documentation
    'README.md',
    'ShumeiVpnLauncher.cs',

    # Tools info
    'tools\README.txt'
)

$bundleDirectories = @(
    'runtime',
    'source',
    'drivers',
    'licenses',
    'eng',
    'docs',
    'src'
)

# ========== CREATE OUTPUT ==========
Write-Host "[3/5] Creating package directory..." -ForegroundColor Cyan
if (Test-Path $outputDir) { Remove-Item $outputDir -Recurse -Force }
New-Item -ItemType Directory -Force -Path $outputDir | Out-Null

$count = 0
foreach ($pattern in $distFiles) {
    $src = Join-Path $script:AppRoot $pattern
    $dst = Join-Path $outputDir $pattern
    $dstDir = Split-Path -Parent $dst
    if (-not (Test-Path $dstDir)) { New-Item -ItemType Directory -Force -Path $dstDir | Out-Null }
    Copy-Item $src $dst -Force
    Write-Host "  + $pattern"
    $count++
}

foreach ($directory in $bundleDirectories) {
    $src = Join-Path $script:AppRoot $directory
    $dst = Join-Path $outputDir $directory
    Copy-Item -LiteralPath $src -Destination $dst -Recurse -Force
    $dirCount = (Get-ChildItem -LiteralPath $src -File -Recurse -Force).Count
    Write-Host "  + $directory\ ($dirCount files)" -ForegroundColor Green
    $count += $dirCount
}

# Create first-run instructions
$readmeLines = @()
$readmeLines += '========================================'
$readmeLines += '  ShumeiVPN - Quick Start'
$readmeLines += '========================================'
$readmeLines += ''
$readmeLines += '[Setup Steps]'
$readmeLines += ''
$readmeLines += '1. Double-click Setup.bat'
$readmeLines += '   - Uses the OpenVPN engine bundled inside ShumeiVPN'
$readmeLines += '   - Does not require the official OpenVPN GUI or service'
$readmeLines += ''
$readmeLines += '2. On first launch, import your config:'
$readmeLines += '   - The import panel appears automatically'
$readmeLines += '   - Select cert files from company email'
$readmeLines += '   - Enter username and password (if provided)'
$readmeLines += '   - Click "Import"'
$readmeLines += ''
$readmeLines += '3. Done!'
$readmeLines += '   - Click "Connect" to join company network'
$readmeLines += '   - Use "Sites" tab to check intranet access'
$readmeLines += '   - Use "Logs" tab to view connection logs'
$readmeLines += ''
$readmeLines += '[Notes]'
$readmeLines += ''
$readmeLines += '- Administrator privileges required'
$readmeLines += '- ShumeiVPN is built on OpenVPN Community'
$readmeLines += '- Corresponding OpenVPN source is included under source\'
$readmeLines += '- Config files come from company email attachment'
$readmeLines += '- For help, see README.md or contact IT support'
$readmeLines += ''
$readmeLines += '[Key Files]'
$readmeLines += ''
$readmeLines += '  ShumeiVPN.exe         - Main program'
$readmeLines += '  Setup.bat             - One-click setup'
$readmeLines += '  company-vpn-sites.json - Site checklist'
$readmeLines += '  config\.ovpn           - VPN template'
Set-Content -Path (Join-Path $outputDir 'QuickStart.txt') -Value ($readmeLines -join [Environment]::NewLine) -Encoding UTF8
Write-Host "  + QuickStart.txt"

Write-Host "  Total: $count files" -ForegroundColor Green

# ========== INTEGRITY CHECK ==========
Write-Host "[4/5] Verifying package integrity..." -ForegroundColor Cyan

$checkFiles = @(
    'ShumeiVPN.exe',
    'ShumeiVPN.Service.exe',
    'ShumeiVPN.ps1',
    'Setup.bat',
    'Setup-ShumeiVPN.ps1',
    'QuickStart.txt'
)

$allOk = $true
foreach ($f in $checkFiles) {
    $p = Join-Path $outputDir $f
    if (Test-Path $p) {
        Write-Host "  OK: $f"
    } else {
        Write-Host "  MISSING: $f" -ForegroundColor Red
        $allOk = $false
    }
}

# Ensure no personal certs leaked
$sensitiveExtensions = @('.crt', '.key', '.auth')
$leaked = Get-ChildItem -LiteralPath $outputDir -Recurse -File -ErrorAction SilentlyContinue |
    Where-Object { $sensitiveExtensions -contains $_.Extension.ToLowerInvariant() } |
    Where-Object { $_.FullName -notlike ((Join-Path $outputDir 'source') + '\*') }
if ($leaked) {
    Write-Host "  WARNING: Sensitive files found in package!" -ForegroundColor Red
    foreach ($l in $leaked) { Write-Host "    $($l.FullName)" -ForegroundColor Red }
    $allOk = $false
} else {
    Write-Host "  No sensitive files (crt/key/auth) in package." -ForegroundColor Green
}

if (-not $allOk) {
    Write-Host "  Package integrity check FAILED." -ForegroundColor Red
    exit 1
}

# ========== CREATE ZIP ==========
Write-Host "[5/5] Creating zip archive..." -ForegroundColor Cyan

if (Test-Path $zipPath) { Remove-Item $zipPath -Force }
Add-Type -AssemblyName System.IO.Compression.FileSystem
[System.IO.Compression.ZipFile]::CreateFromDirectory($outputDir, $zipPath)

$zipSize = (Get-Item $zipPath).Length
$fileCount = (Get-ChildItem $outputDir -Recurse -File).Count

Write-Host ""
Write-Host "========================================" -ForegroundColor Green
Write-Host "  Package Complete!" -ForegroundColor Green
Write-Host "========================================" -ForegroundColor Green
Write-Host ""
Write-Host "  Output : $outputDir"
Write-Host "  Zip    : $zipPath"
Write-Host "  Size   : $([Math]::Round($zipSize / 1MB, 1)) MB"
Write-Host "  Files  : $fileCount"
Write-Host ""
Write-Host "  To share: send the .zip file to colleagues." -ForegroundColor Cyan
Write-Host "  They extract and double-click Setup.bat" -ForegroundColor Cyan
Write-Host ""
