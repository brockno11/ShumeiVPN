$ErrorActionPreference = 'Continue'

function Load-ShumeiConfig {
    param([string]$ConfigPath)
    if (-not $ConfigPath) { $ConfigPath = Join-Path (Split-Path -Parent $PSCommandPath) 'shumei-config.json' }
    if (-not (Test-Path $ConfigPath)) { return $null }
    try {
        $cfg = Get-Content -Raw -Encoding UTF8 $ConfigPath | ConvertFrom-Json
        if ($cfg.username) { return $cfg }
    } catch {}
    return $null
}

function Save-ShumeiConfig {
    param($Config, [string]$ConfigPath)
    if (-not $ConfigPath) { $ConfigPath = Join-Path (Split-Path -Parent $PSCommandPath) 'shumei-config.json' }
    $Config | ConvertTo-Json -Depth 6 | Set-Content -Path $ConfigPath -Encoding UTF8
}

function Expand-ConfigTokens {
    param([string]$Value, [string]$Username, [string]$AppRoot)
    if (-not $Value) { return $Value }
    if (-not $AppRoot) { $AppRoot = Split-Path -Parent $PSCommandPath }
    $s = $Value.Replace('{username}', $Username).Replace('{userprofile}', $env:USERPROFILE).Replace('{programdata}', $env:ProgramData).Replace('{approot}', $AppRoot)
    $s = $s.Replace('__USERNAME__', $Username).Replace('__USERPROFILE__', $env:USERPROFILE)
    return $s
}

function Get-CertUsername {
    param([string]$Directory)
    $users = @{}
    $items = Get-ChildItem -Path $Directory -File -ErrorAction SilentlyContinue
    foreach ($item in $items) {
        $name = $item.Name.ToLower()
        if ($name.EndsWith('.crt') -and $name -ne 'ca.crt') {
            $userName = [IO.Path]::GetFileNameWithoutExtension($item.Name)
            if ($userName) {
                $users[$userName] = @{ CertPath = $item.FullName }
                $cn = Get-CertSubjectCN $item.FullName
                if ($cn) { $users[$userName]['CertCN'] = $cn }
            }
        }
        if ($name.EndsWith('.key') -and $name -ne 'ta.key') {
            $keyUser = [IO.Path]::GetFileNameWithoutExtension($item.Name)
            if ($keyUser -and $users.ContainsKey($keyUser)) {
                $users[$keyUser]['KeyPath'] = $item.FullName
            }
        }
    }
    return $users
}

function Get-CertSubjectCN {
    param([string]$CertPath)
    try {
        $cert = New-Object System.Security.Cryptography.X509Certificates.X509Certificate2($CertPath)
        $subject = $cert.Subject
        $cert.Dispose()
        if ($subject -match 'CN=([^,]+)') { return $matches[1].Trim() }
    } catch {}
    return $null
}

function New-OvpnConfigFromTemplate {
    param(
        [string]$TemplatePath,
        [string]$OutputPath,
        [string]$Username,
        [array]$Remotes
    )
    if (-not (Test-Path $TemplatePath)) { throw "Template not found: $TemplatePath" }

    $content = Get-Content -Raw -Path $TemplatePath
    $content = $content.Replace('__USERNAME__', $Username)

    for ($i = 0; $i -lt $Remotes.Count; $i++) {
        $num = $i + 1
        $content = $content.Replace("__REMOTE${num}_HOST__", $Remotes[$i].host)
        $content = $content.Replace("__REMOTE${num}_PORT__", [string]$Remotes[$i].port)
    }

    $content = $content -replace 'remote __REMOTE\d+_HOST__ __REMOTE\d+_PORT__\r?\n?', ''
    Set-Content -Path $OutputPath -Value $content -Encoding ASCII
}

function New-AuthFile {
    param([string]$Path, [string]$Username, [string]$Password)
    "$Username`n$Password" | Set-Content -Path $Path -Encoding ASCII
}

function Install-OpenVpnConfig {
    param(
        [string]$SourceDir,
        [string]$TargetDir,
        [string]$Username,
        [string]$Password,
        [array]$Remotes,
        [string]$TemplatePath
    )
    $required = @{
        'ca.crt' = Join-Path $SourceDir 'ca.crt'
        'ta.key' = Join-Path $SourceDir 'ta.key'
        'user.crt' = Join-Path $SourceDir "$Username.crt"
        'user.key' = Join-Path $SourceDir "$Username.key"
    }

    $missing = @()
    foreach ($kv in $required.GetEnumerator()) {
        if (-not (Test-Path $kv.Value)) { $missing += $kv.Key }
    }
    if ($missing.Count -gt 0) { throw "Missing files: $($missing -join ', ')" }

    New-Item -ItemType Directory -Force -Path $TargetDir | Out-Null

    Copy-Item $required['ca.crt'] (Join-Path $TargetDir 'ca.crt') -Force
    Copy-Item $required['ta.key'] (Join-Path $TargetDir 'ta.key') -Force
    Copy-Item $required['user.crt'] (Join-Path $TargetDir "$Username.crt") -Force
    Copy-Item $required['user.key'] (Join-Path $TargetDir "$Username.key") -Force

    $ovpnPath = Join-Path $TargetDir "$Username.ovpn"
    New-OvpnConfigFromTemplate -TemplatePath $TemplatePath -OutputPath $ovpnPath -Username $Username -Remotes $Remotes

    $authPath = Join-Path $TargetDir "$Username.auth"
    New-AuthFile -Path $authPath -Username $Username -Password $Password
}

function Remove-AdminWlanOverrides {
    param([array]$RouteCleanup)
    if (-not $RouteCleanup -or $RouteCleanup.Count -eq 0) { return }
    foreach ($entry in $RouteCleanup) {
        $dest = $entry.destination
        $mask = if ($entry.mask) { $entry.mask } else { '255.255.255.255' }
        & route.exe delete $dest mask $mask 2>$null | Out-Null
    }
}

function Get-RemoteEndpoints {
    param([string]$OvpnPath)
    if (-not (Test-Path $OvpnPath)) { return @() }
    $endpoints = @()
    foreach ($line in Get-Content $OvpnPath) {
        if ($line -match '^remote\s+(\S+)\s+(\d+)') {
            $endpoints += [pscustomobject]@{ Host = $matches[1]; Port = [int]$matches[2] }
        }
    }
    return $endpoints
}

function Get-VpnIPv4 {
    param(
        [string]$InterfacePattern = 'OpenVPN|TAP',
        [string]$IpPattern = '10.8.*'
    )
    Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue |
        Where-Object {
            $_.InterfaceAlias -match $InterfacePattern -and
            $_.IPAddress -like $IpPattern -and
            $_.AddressState -eq 'Preferred'
        } |
        Select-Object -First 1
}

function Get-VpnRoutes {
    param(
        [string]$InterfacePattern = 'OpenVPN|TAP',
        [string]$NextHopPattern = '^10\.8\.'
    )
    $routes = Get-NetRoute -ErrorAction SilentlyContinue |
        Where-Object {
            $_.InterfaceAlias -match $InterfacePattern -and
            $_.NextHop -match $NextHopPattern -and
            $_.DestinationPrefix -notmatch '^(224\.|255\.|fe80|ff00)'
        } |
        Sort-Object DestinationPrefix, RouteMetric, InterfaceMetric

    $unique = @{}
    foreach ($route in $routes) {
        if (-not $unique.ContainsKey($route.DestinationPrefix)) {
            $unique[$route.DestinationPrefix] = $route
        }
    }
    return $unique.Values | Sort-Object DestinationPrefix
}

function Get-LatestLogPath {
    param(
        [array]$LogCandidates,
        [array]$ScanDirs
    )
    $allLogs = New-Object System.Collections.Generic.List[string]
    if ($LogCandidates) {
        foreach ($c in $LogCandidates) { if (Test-Path $c) { [void]$allLogs.Add((Resolve-Path $c).Path) } }
    }
    if ($ScanDirs) {
        foreach ($dir in $ScanDirs) {
            if (Test-Path $dir) {
                Get-ChildItem -Path $dir -Filter '*.log' -File -ErrorAction SilentlyContinue |
                    ForEach-Object { if (-not $allLogs.Contains($_.FullName)) { [void]$allLogs.Add($_.FullName) } }
            }
        }
    }
    if ($allLogs.Count -eq 0) { return $null }
    $allLogs | ForEach-Object { Get-Item -LiteralPath $_ -ErrorAction SilentlyContinue } |
        Where-Object { $_ } |
        Sort-Object LastWriteTime -Descending |
        Select-Object -First 1 |
        ForEach-Object { $_.FullName }
}
