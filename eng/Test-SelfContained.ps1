[CmdletBinding()]
param([string]$Root = (Split-Path -Parent $PSScriptRoot))

$ErrorActionPreference = 'Stop'
$rootPath = [IO.Path]::GetFullPath($Root)
$manifestPath = Join-Path $rootPath 'eng\openvpn-dependencies.json'
$manifest = Get-Content -Raw -Encoding UTF8 -LiteralPath $manifestPath | ConvertFrom-Json
$runtimeRoot = Join-Path $rootPath ("runtime\openvpn\{0}" -f $manifest.openvpn.version)
$failures = New-Object System.Collections.Generic.List[string]

function Test-ExpectedHash {
    param([string]$Path, [string]$Expected, [string]$Label)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        $script:failures.Add("Missing $Label`: $Path")
        return
    }
    $actual = (Get-FileHash -Algorithm SHA256 -LiteralPath $Path).Hash
    if (-not $actual.Equals($Expected, [StringComparison]::OrdinalIgnoreCase)) {
        $script:failures.Add("Hash mismatch for $Label`: $Path")
    }
}

foreach ($file in $manifest.runtime_files) {
    Test-ExpectedHash -Path (Join-Path $runtimeRoot $file.path) -Expected $file.sha256 -Label $file.path
}

foreach ($artifact in $manifest.artifacts | Where-Object { $_.kind -eq 'driver' }) {
    Test-ExpectedHash -Path (Join-Path $rootPath ("drivers\amd64\{0}" -f $artifact.file)) -Expected $artifact.sha256 -Label $artifact.id
}

foreach ($artifact in $manifest.artifacts | Where-Object { $_.kind -match 'source' }) {
    Test-ExpectedHash -Path (Join-Path $rootPath ("source\archives\{0}" -f $artifact.file)) -Expected $artifact.sha256 -Label $artifact.id
}

$sourceMarkers = @(
    'source\openvpn\openvpn-2.7.5\src\openvpn\openvpn.c',
    'source\openvpn\openvpn-build-I001\windows-msi\version.m4',
    'source\drivers\ovpn-dco-win-2.8.3\Driver.cpp',
    'source\drivers\tap-windows6-9.27.0\src\tapdrvr.c',
    'source\dependencies\openssl-3.6.3\VERSION.dat',
    'source\dependencies\lzo-2.10\README',
    'source\dependencies\lz4-1.10.0\README.md',
    'source\dependencies\pkcs11-helper-1.31.0\README',
    'licenses\OpenVPN-2.7.5-license.txt',
    'licenses\OpenVPN-2.7.5-third-party-notices.txt',
    'src\ShumeiVPN.Service\EngineManager.cs',
    'ShumeiVPN.Service.exe'
    'Uninstall-ShumeiVPN.ps1'
)
foreach ($relative in $sourceMarkers) {
    if (-not (Test-Path -LiteralPath (Join-Path $rootPath $relative))) {
        $failures.Add("Missing source or license marker: $relative")
    }
}

$openVpnExe = Join-Path $runtimeRoot 'bin\openvpn.exe'
if (Test-Path -LiteralPath $openVpnExe) {
    $version = & $openVpnExe --version 2>&1 | Select-Object -First 1
    if ($version -notmatch '^OpenVPN 2\.7\.5\b' -or $version -notmatch 'b25bb2a') {
        $failures.Add("Unexpected private engine version: $version")
    }
}

$uiScript = Join-Path $rootPath 'ShumeiVPN.ps1'
if (-not (Test-Path -LiteralPath $uiScript) -or -not (Select-String -LiteralPath $uiScript -SimpleMatch '基于 OpenVPN Community' -Quiet)) {
    $failures.Add('The ShumeiVPN UI does not contain the required OpenVPN attribution.')
}

if ($failures.Count -gt 0) {
    Write-Host 'Self-contained verification FAILED:' -ForegroundColor Red
    foreach ($failure in $failures) { Write-Host " - $failure" -ForegroundColor Red }
    exit 1
}

$fileCount = (Get-ChildItem -LiteralPath $rootPath -File -Recurse -Force | Measure-Object).Count
Write-Host 'Self-contained verification passed.' -ForegroundColor Green
Write-Host "Root       : $rootPath"
Write-Host "OpenVPN    : 2.7.5 / b25bb2a / amd64"
Write-Host "Files      : $fileCount"
Write-Host 'Attribution: 数美VPN，基于 OpenVPN Community 构建'
