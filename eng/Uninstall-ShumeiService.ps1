[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$serviceName = 'ShumeiVPN.Service'
$sc = Join-Path $env:WINDIR 'System32\sc.exe'
$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
$principal = New-Object Security.Principal.WindowsPrincipal($identity)
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltinRole]::Administrator)) {
    throw 'Administrator privileges are required to uninstall ShumeiVPN.Service.'
}

$service = Get-Service -Name $serviceName -ErrorAction SilentlyContinue
if (-not $service) {
    Write-Host 'ShumeiVPN.Service is not installed.'
    exit 0
}
if ($service.Status -ne 'Stopped') {
    Stop-Service -Name $serviceName -Force
    $service.WaitForStatus('Stopped', [TimeSpan]::FromSeconds(20))
}
& $sc delete $serviceName | Out-Null
if ($LASTEXITCODE -ne 0) { throw 'Failed to delete ShumeiVPN.Service.' }
Write-Host 'ShumeiVPN.Service was removed. ProgramData profiles and logs were preserved.' -ForegroundColor Green
