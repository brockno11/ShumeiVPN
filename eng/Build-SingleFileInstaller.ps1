[CmdletBinding()]
param(
    [string]$PayloadRoot,
    [string]$OutputPath
)

$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path -Parent $PSScriptRoot
$sourceRoot = Join-Path $repoRoot 'src\ShumeiVPN.Setup'
$csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
if (-not (Test-Path -LiteralPath $csc)) { throw "C# compiler not found: $csc" }

if (-not $PayloadRoot) {
    $PayloadRoot = Get-ChildItem -LiteralPath (Join-Path $repoRoot 'dist') -Directory -Filter 'ShumeiVPN-*' |
        Sort-Object LastWriteTime -Descending |
        Select-Object -First 1 -ExpandProperty FullName
}
if (-not $PayloadRoot -or -not (Test-Path -LiteralPath $PayloadRoot -PathType Container)) {
    throw 'No ShumeiVPN payload directory was found. Run Package-ShumeiVPN.ps1 first or pass -PayloadRoot.'
}
$PayloadRoot = [IO.Path]::GetFullPath($PayloadRoot)

$required = @(
    'ShumeiVPN.exe',
    'ShumeiVPN.ps1',
    'Uninstall-ShumeiVPN.ps1',
    'runtime\openvpn\2.7.5\bin\openvpn.exe',
    'source\openvpn\openvpn-2.7.5\src\openvpn\openvpn.c',
    'src\ShumeiVPN.Service\EngineManager.cs'
)
foreach ($relative in $required) {
    if (-not (Test-Path -LiteralPath (Join-Path $PayloadRoot $relative))) { throw "Payload is missing: $relative" }
}

$sensitiveExtensions = @('.crt', '.key', '.auth')
$leaked = Get-ChildItem -LiteralPath $PayloadRoot -Recurse -File -ErrorAction SilentlyContinue |
    Where-Object { $sensitiveExtensions -contains $_.Extension.ToLowerInvariant() } |
    Where-Object { $_.FullName -notlike ((Join-Path $PayloadRoot 'source') + '\*') }
if ($leaked) { throw "Sensitive user material found in payload: $($leaked[0].FullName)" }

if (-not $OutputPath) {
    # Keep this script Windows PowerShell 5.1 compatible even when the host ANSI code page is GB2312.
    $defaultInstallerName = '{0}{1}VPN-Setup.exe' -f [char]0x6570, [char]0x7F8E
    $OutputPath = Join-Path $repoRoot (Join-Path 'dist' $defaultInstallerName)
}
$OutputPath = [IO.Path]::GetFullPath($OutputPath)
$outputDir = Split-Path -Parent $OutputPath
if (-not (Test-Path -LiteralPath $outputDir)) { New-Item -ItemType Directory -Path $outputDir -Force | Out-Null }

$tempRoot = Join-Path $env:TEMP ("ShumeiVPN-Setup-{0}" -f [Guid]::NewGuid().ToString('N'))
$payloadZip = Join-Path $tempRoot 'payload.zip'
New-Item -ItemType Directory -Path $tempRoot -Force | Out-Null

try {
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    [IO.Compression.ZipFile]::CreateFromDirectory($PayloadRoot, $payloadZip, [IO.Compression.CompressionLevel]::Optimal, $false)

    $framework = Split-Path -Parent $csc
    $arguments = @(
        '/nologo',
        '/target:winexe',
        '/platform:anycpu',
        '/optimize+',
        "/out:$OutputPath",
        "/win32icon:$(Join-Path $repoRoot 'ShumeiVPN.ico')",
        "/win32manifest:$(Join-Path $sourceRoot 'app.manifest')",
        "/reference:$(Join-Path $framework 'System.dll')",
        "/reference:$(Join-Path $framework 'System.Core.dll')",
        "/reference:$(Join-Path $framework 'System.Drawing.dll')",
        "/reference:$(Join-Path $framework 'System.Windows.Forms.dll')",
        "/reference:$(Join-Path $framework 'System.IO.Compression.dll')",
        "/reference:$(Join-Path $framework 'System.IO.Compression.FileSystem.dll')",
        "/resource:$payloadZip,ShumeiVPN.Payload.zip",
        "/resource:$(Join-Path $repoRoot 'ShumeiVPN-mark.png'),ShumeiVPN.Setup.Mark.png",
        (Join-Path $sourceRoot 'AssemblyInfo.cs'),
        (Join-Path $sourceRoot 'Program.cs')
    )
    & $csc $arguments
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $OutputPath)) { throw "Installer compilation failed with exit code $LASTEXITCODE" }

    $item = Get-Item -LiteralPath $OutputPath
    $hash = (Get-FileHash -Algorithm SHA256 -LiteralPath $OutputPath).Hash
    Write-Host 'Single-file installer build completed.' -ForegroundColor Green
    Write-Host "Payload : $PayloadRoot"
    Write-Host "Output  : $OutputPath"
    Write-Host "Size    : $([Math]::Round($item.Length / 1MB, 1)) MB"
    Write-Host "SHA256  : $hash"
} finally {
    if (Test-Path -LiteralPath $tempRoot) { Remove-Item -LiteralPath $tempRoot -Recurse -Force }
}
