$ErrorActionPreference = 'Continue'

$script:AppRoot = Split-Path -Parent $PSCommandPath

. (Join-Path $script:AppRoot 'ShumeiVPN-lib.ps1')

$config = Load-ShumeiConfig (Join-Path $script:AppRoot 'shumei-config.json')
if (-not $config) {
    Write-Host "No shumei-config.json found. Run Import-ShumeiConfig.ps1 first."
    exit 1
}

$username = $config.username
$configDir = Expand-ConfigTokens $config.openvpn.config_auto_dir $username $script:AppRoot
$ovpnPath = Join-Path $configDir "$username.ovpn"
$enginePath = Join-Path $script:AppRoot 'runtime\openvpn\2.7.5\bin\openvpn.exe'
$pidPath = Join-Path $env:ProgramData 'ShumeiVPN\run\openvpn.pid'
$sitesPath = Join-Path $script:AppRoot $config.company.sites_file

$vpnIp = Get-VpnIPv4
$routes = @(Get-VpnRoutes)
$engineProcess = $null
if (Test-Path -LiteralPath $pidPath) {
    try {
        $enginePid = [int](Get-Content -LiteralPath $pidPath | Select-Object -First 1)
        $engineProcess = Get-Process -Id $enginePid -ErrorAction Stop
        if ($engineProcess.ProcessName -ne 'openvpn') { $engineProcess = $null }
    } catch { $engineProcess = $null }
}

$sitesRaw = Get-Content -Raw -Encoding UTF8 $sitesPath -ErrorAction SilentlyContinue | ConvertFrom-Json

function Get-SiteItems($items) {
    $result = @()
    if ($null -eq $items) { return $result }
    if ($items -is [System.Array]) {
        foreach ($item in $items) { $result += Get-SiteItems $item }
        return $result
    }
    if ($items.PSObject.Properties.Name -contains 'name' -and $items.PSObject.Properties.Name -contains 'url') {
        $result += $items
        return $result
    }
    foreach ($property in $items.PSObject.Properties) {
        if ($property.Value -and $property.Value -is [System.Array]) {
            foreach ($item in $property.Value) { $result += Get-SiteItems $item }
        }
    }
    return $result
}

$sites = @(Get-SiteItems $sitesRaw)

function Test-TcpPort($targetHost, $port, $timeoutMs = 2500) {
    $client = New-Object System.Net.Sockets.TcpClient
    try {
        $async = $client.BeginConnect($targetHost, [int]$port, $null, $null)
        $ok = $async.AsyncWaitHandle.WaitOne($timeoutMs, $false)
        if (-not $ok) { return $false }
        $client.EndConnect($async)
        return $client.Connected
    } catch {
        return $false
    } finally {
        $client.Close()
    }
}

Write-Host "ShumeiVPN Self Check"
Write-Host "App: $script:AppRoot"
Write-Host "Config: $ovpnPath"
Write-Host "Username: $username"
Write-Host "Engine: $(if (Test-Path -LiteralPath $enginePath) { 'OpenVPN Community 2.7.5 bundled' } else { 'MISSING' })"
Write-Host "Session: $(if ($engineProcess) { "RUNNING / PID $($engineProcess.Id)" } else { 'STOPPED' })"
Write-Host "VPN IP: $(if ($vpnIp) { $vpnIp.IPAddress } else { 'NOT ASSIGNED' })"
Write-Host "VPN Routes: $($routes.Count)"
Write-Host "Sites: $($sites.Count)"
Write-Host "Config exists: $(Test-Path $ovpnPath)"
Write-Host ""

Write-Host "VPN Endpoints:"
$remotes = @(Get-RemoteEndpoints $ovpnPath)
foreach ($ep in $remotes) {
    $ok = Test-TcpPort $ep.Host $ep.Port 2500
    Write-Host ("{0,-28} {1,-6} {2}" -f $ep.Host, $ep.Port, $(if ($ok) { 'OK' } else { 'FAIL/TIMEOUT' }))
}
Write-Host ""

Write-Host "Company Sites:"
foreach ($site in $sites) {
    $uri = [Uri]$site.url
    $dns = Resolve-DnsName $uri.Host -ErrorAction SilentlyContinue |
        Where-Object { $_.Type -eq 'A' } |
        Select-Object -First 1
    $route = $null
    if ($dns) {
        $route = Find-NetRoute -RemoteIPAddress $dns.IPAddress -ErrorAction SilentlyContinue |
            Where-Object { $_.NextHop } |
            Select-Object -First 1
    }
    $via = if ($route) { $route.InterfaceAlias } else { 'NO_ROUTE' }
    Write-Host ("{0,-12} {1,-28} {2,-15} {3}" -f $site.name, $uri.Host, $(if ($dns) { $dns.IPAddress } else { 'N/A' }), $via)
}

Write-Host ""
Write-Host "VPN Routes:"
foreach ($route in $routes) {
    Write-Host ("{0,-24} -> {1,-16} ({2})" -f $route.DestinationPrefix, $route.NextHop, $route.InterfaceAlias)
}
