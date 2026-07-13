[CmdletBinding()]
param([string]$OutputPath)

$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path -Parent $PSScriptRoot
$sourceRoot = Join-Path $repoRoot 'src\ShumeiVPN.Service'
if (-not $OutputPath) { $OutputPath = Join-Path $repoRoot 'ShumeiVPN.Service.exe' }
$csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
if (-not (Test-Path -LiteralPath $csc)) { throw "C# compiler not found: $csc" }

$sources = @(
    'AssemblyInfo.cs',
    'Protocol.cs',
    'ServiceLog.cs',
    'EngineManager.cs',
    'PipeServer.cs',
    'ShumeiVpnWindowsService.cs',
    'Program.cs'
) | ForEach-Object { Join-Path $sourceRoot $_ }

foreach ($source in $sources) {
    if (-not (Test-Path -LiteralPath $source)) { throw "Service source missing: $source" }
}

$outputDirectory = Split-Path -Parent ([IO.Path]::GetFullPath($OutputPath))
New-Item -ItemType Directory -Path $outputDirectory -Force | Out-Null

$arguments = @(
    '/nologo',
    '/target:exe',
    '/platform:x64',
    '/optimize+',
    '/warn:4',
    '/reference:System.dll',
    '/reference:System.Core.dll',
    '/reference:System.ServiceProcess.dll',
    '/reference:System.Web.Extensions.dll',
    "/win32icon:$repoRoot\ShumeiVPN.ico",
    "/out:$OutputPath"
) + $sources

& $csc $arguments
if ($LASTEXITCODE -ne 0) { throw "Service compilation failed with exit code $LASTEXITCODE" }

$version = & $OutputPath --version
if ($LASTEXITCODE -ne 0 -or $version -notmatch '^ShumeiVPN\.Service 1\.0\.2') {
    throw "Unexpected service build output: $version"
}

$item = Get-Item -LiteralPath $OutputPath
Write-Host 'ShumeiVPN.Service build completed.' -ForegroundColor Green
Write-Host "Output  : $($item.FullName)"
Write-Host "Size    : $($item.Length) bytes"
Write-Host "Version : $version"
