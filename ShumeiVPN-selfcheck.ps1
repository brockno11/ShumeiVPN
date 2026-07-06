$ErrorActionPreference = 'Continue'

$appRoot = Split-Path -Parent $PSCommandPath
$sitesPath = Join-Path $appRoot 'company-vpn-sites.json'
$configPath = 'C:\Program Files\OpenVPN\config-auto\zhangshuo.ovpn'

$routes = Get-NetRoute -ErrorAction SilentlyContinue |
    Where-Object {
        $_.InterfaceAlias -match 'OpenVPN|TAP' -and
        $_.NextHop -match '^10\.8\.' -and
        $_.DestinationPrefix -notmatch '^(224\.|255\.|fe80|ff00)'
    } |
    Select-Object -ExpandProperty DestinationPrefix -Unique

$vpnIp = Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue |
    Where-Object { $_.InterfaceAlias -match 'OpenVPN|TAP' -and $_.IPAddress -like '10.8.*' -and $_.AddressState -eq 'Preferred' } |
    Select-Object -First 1

$svc = Get-Service OpenVPNService -ErrorAction SilentlyContinue
$sitesRaw = Get-Content -Raw -Encoding UTF8 $sitesPath | ConvertFrom-Json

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
Write-Host "App: $appRoot"
Write-Host "Service: $($svc.Status) / $($svc.StartType)"
Write-Host "VPN IP: $($vpnIp.IPAddress)"
Write-Host "VPN routes: $($routes.Count)"
Write-Host "Sites: $($sites.Count)"
Write-Host "Config exists: $(Test-Path $configPath)"
Write-Host ""

Write-Host "VPN endpoints:"
foreach ($line in Get-Content $configPath -ErrorAction SilentlyContinue) {
    if ($line -match '^remote\s+(\S+)\s+(\d+)') {
        $hostName = $matches[1]
        $port = [int]$matches[2]
        $ok = Test-TcpPort $hostName $port 2500
        Write-Host ("{0,-28} {1,-6} {2}" -f $hostName, $port, $(if ($ok) { 'OK' } else { 'FAIL/TIMEOUT' }))
    }
}
Write-Host ""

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
    Write-Host ("{0,-12} {1,-28} {2,-15} {3}" -f $site.name, $uri.Host, $dns.IPAddress, $via)
}
