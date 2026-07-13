[CmdletBinding()]
param([string]$OutputPath)

$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path -Parent $PSScriptRoot
if (-not $OutputPath) { $OutputPath = Join-Path $repoRoot 'ShumeiVPN.exe' }
$csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
if (-not (Test-Path -LiteralPath $csc)) { throw "C# compiler not found: $csc" }
$framework = Split-Path -Parent $csc
$automationAssembly = [System.Management.Automation.PowerShell].Assembly.Location

$arguments = @(
    '/nologo', '/target:winexe', '/platform:anycpu', '/optimize+',
    "/out:$OutputPath",
    "/win32icon:$(Join-Path $repoRoot 'ShumeiVPN.ico')",
    "/reference:$(Join-Path $framework 'System.dll')",
    "/reference:$(Join-Path $framework 'System.Windows.Forms.dll')",
    "/reference:$automationAssembly",
    (Join-Path $repoRoot 'ShumeiVpnLauncher.cs')
)
& $csc $arguments
if ($LASTEXITCODE -ne 0) { throw "Launcher compilation failed with exit code $LASTEXITCODE" }
$item = Get-Item -LiteralPath $OutputPath
Write-Host "ShumeiVPN launcher built: $($item.FullName) ($($item.Length) bytes)" -ForegroundColor Green
