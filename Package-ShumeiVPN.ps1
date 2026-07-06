$ErrorActionPreference = 'Stop'

$script:AppRoot = Split-Path -Parent $PSCommandPath
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$outputDir = Join-Path $script:AppRoot "dist\ShumeiVPN-$stamp"
$zipPath = Join-Path $script:AppRoot "dist\ShumeiVPN-$stamp.zip"

Write-Host "ShumeiVPN Package Builder" -ForegroundColor Cyan
Write-Host "========================="
Write-Host ""

$include = @(
    'ShumeiVPN.exe',
    'ShumeiVPN.ps1',
    'ShumeiVPN-lib.ps1',
    'ShumeiVPN-selfcheck.ps1',
    'ShumeiVPN.ico',
    'ShumeiVPN-mark.png',
    'ShumeiVPN-mark.ico',
    'ShumeiVPN-logo.png',
    'company-vpn-sites.json',
    'shumei-config.example.json',
    'Import-ShumeiConfig.ps1',
    'repair-company-openvpn.ps1',
    'Setup.bat',
    'Setup-ShumeiVPN.ps1',
    'README.md',
    'config\.ovpn',
    'config\backup\ca.crt',
    'config\backup\ta.key',
    'config\backup\backup.ovpn',
    'tools\README.txt'
)

$copyIfExists = @(
    'tools\openvpn-install.exe'
)

Write-Host "Creating output directory: $outputDir"
New-Item -ItemType Directory -Force -Path $outputDir | Out-Null

foreach ($pattern in $include) {
    $src = Join-Path $script:AppRoot $pattern
    $dst = Join-Path $outputDir $pattern
    $dstDir = Split-Path -Parent $dst
    if (-not (Test-Path $dstDir)) { New-Item -ItemType Directory -Force -Path $dstDir | Out-Null }
    if (Test-Path $src) {
        Copy-Item $src $dst -Recurse -Force
        Write-Host "  + $pattern"
    } else {
        Write-Host "  ! Missing: $pattern" -ForegroundColor Yellow
    }
}

foreach ($pattern in $copyIfExists) {
    $src = Join-Path $script:AppRoot $pattern
    if (Test-Path $src) {
        $dst = Join-Path $outputDir $pattern
        $dstDir = Split-Path -Parent $dst
        if (-not (Test-Path $dstDir)) { New-Item -ItemType Directory -Force -Path $dstDir | Out-Null }
        Copy-Item $src $dst -Force
        Write-Host "  + $pattern (OpenVPN installer bundled)" -ForegroundColor Green
    }
}

Copy-Item (Join-Path $script:AppRoot 'shumei-config.example.json') (Join-Path $outputDir 'shumei-config.example.json') -Force

Write-Host ""
Write-Host "Creating zip archive: $zipPath"

if (Test-Path $zipPath) { Remove-Item $zipPath -Force }
Add-Type -AssemblyName System.IO.Compression.FileSystem
[System.IO.Compression.ZipFile]::CreateFromDirectory($outputDir, $zipPath)

$zipSize = (Get-Item $zipPath).Length
Write-Host "Done!" -ForegroundColor Green
Write-Host ""
Write-Host "Package: $zipPath"
Write-Host "Size: $([Math]::Round($zipSize / 1MB, 1)) MB"
Write-Host ""
Write-Host "Contents ready in: $outputDir"
Write-Host ""
Write-Host "To share with colleagues:" -ForegroundColor Cyan
Write-Host "  1. Send them the zip file"
Write-Host "  2. They extract it anywhere"
Write-Host "  3. They double-click Setup.bat"
Write-Host "  4. (Optional) Place OpenVPN installer in tools\ before zipping"
