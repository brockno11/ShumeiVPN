[CmdletBinding()]
param([switch]$NoStart)

$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path -Parent $PSScriptRoot
$serviceName = 'ShumeiVPN.Service'
$serviceExe = Join-Path $repoRoot 'ShumeiVPN.Service.exe'
$sc = Join-Path $env:WINDIR 'System32\sc.exe'

$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
$principal = New-Object Security.Principal.WindowsPrincipal($identity)
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltinRole]::Administrator)) {
    throw 'Administrator privileges are required to install ShumeiVPN.Service.'
}
if (-not (Test-Path -LiteralPath $serviceExe)) { throw "Service executable missing: $serviceExe" }

$runtimeExe = Join-Path $repoRoot 'runtime\openvpn\2.7.5\bin\openvpn.exe'
if (-not (Test-Path -LiteralPath $runtimeExe)) { throw "Private OpenVPN engine missing: $runtimeExe" }

$dataRoot = Join-Path $env:ProgramData 'ShumeiVPN'
foreach ($directory in @($dataRoot, (Join-Path $dataRoot 'profiles'), (Join-Path $dataRoot 'logs'), (Join-Path $dataRoot 'run'), (Join-Path $dataRoot 'backups'))) {
    New-Item -ItemType Directory -Path $directory -Force | Out-Null
}

$existing = Get-Service -Name $serviceName -ErrorAction SilentlyContinue
if ($existing) {
    if ($existing.Status -ne 'Stopped') {
        Stop-Service -Name $serviceName -Force
        $existing.WaitForStatus('Stopped', [TimeSpan]::FromSeconds(20))
    }
    & $sc config $serviceName "binPath= `"$serviceExe`"" 'start= auto' 'DisplayName= 数美VPN 服务' | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'Failed to update ShumeiVPN.Service configuration.' }
} else {
    & $sc create $serviceName "binPath= `"$serviceExe`"" 'start= auto' 'DisplayName= 数美VPN 服务' | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'Failed to create ShumeiVPN.Service.' }
}

& $sc description $serviceName '数美VPN 的本机特权服务，负责管理内置 OpenVPN Community 引擎。' | Out-Null
& $sc sidtype $serviceName unrestricted | Out-Null
& $sc failure $serviceName 'reset= 86400' 'actions= restart/5000/restart/15000/none/0' | Out-Null

if (-not $NoStart) {
    Start-Service -Name $serviceName
    (Get-Service -Name $serviceName).WaitForStatus('Running', [TimeSpan]::FromSeconds(20))
}

$service = Get-CimInstance Win32_Service -Filter "Name='$serviceName'"
Write-Host 'ShumeiVPN.Service installation completed.' -ForegroundColor Green
Write-Host "State   : $($service.State)"
Write-Host "Start   : $($service.StartMode)"
Write-Host "Binary  : $($service.PathName)"
