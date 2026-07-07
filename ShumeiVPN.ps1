$ErrorActionPreference = 'Continue'

function Test-IsAdmin {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    return $principal.IsInRole([Security.Principal.WindowsBuiltinRole]::Administrator)
}

if (-not (Test-IsAdmin)) {
    Start-Process powershell.exe `
        -ArgumentList "-STA -WindowStyle Hidden -NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`"" `
        -Verb RunAs `
        -WindowStyle Hidden
    exit
}

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[Windows.Forms.Application]::EnableVisualStyles()

$script:AppRoot = Split-Path -Parent $PSCommandPath
$script:UserConfigPath = Join-Path $script:AppRoot 'shumei-config.json'
$script:ConfigReady = $false

function Load-ShumeiConfig {
    $cfg = $null
    if (Test-Path $script:UserConfigPath) {
        try {
            $cfg = Get-Content -Raw -Encoding UTF8 $script:UserConfigPath | ConvertFrom-Json
            if ($cfg.username -and $cfg.username -ne 'your-username') { return $cfg }
        } catch {}
    }
    return $null
}

function Reload-Config {
    $cfg = Load-ShumeiConfig
    if (-not $cfg) { return $false }
    $script:UserConfig = $cfg
    $script:UserName = $cfg.username
    $script:ServiceName = if ($cfg.openvpn.service_name) { $cfg.openvpn.service_name } else { 'OpenVPNService' }
    $script:InteractiveServiceName = if ($cfg.openvpn.interactive_service_name) { $cfg.openvpn.interactive_service_name } else { 'OpenVPNServiceInteractive' }
    $script:ConfigPath = Build-OvpnPath
    $script:LogCandidates = Build-LogCandidates
    $script:ConfigReady = $true
    return $true
}

function Expand-ConfigPath($pattern) {
    if (-not $script:ConfigReady) { return $pattern }
    return $pattern.Replace('{username}', $script:UserName).Replace('{userprofile}', $env:USERPROFILE)
}

function Build-OvpnPath {
    if ($script:ConfigReady -and $script:UserConfig.openvpn.config_auto_dir) {
        return Join-Path $script:UserConfig.openvpn.config_auto_dir "$($script:UserName).ovpn"
    }
    return "C:\Program Files\OpenVPN\config-auto\unknown.ovpn"
}

function Build-AuthPath {
    if ($script:ConfigReady -and $script:UserConfig.openvpn.config_auto_dir) {
        return Join-Path $script:UserConfig.openvpn.config_auto_dir "$($script:UserName).auth"
    }
    return "C:\Program Files\OpenVPN\config-auto\unknown.auth"
}

function Build-LogCandidates {
    $candidates = New-Object System.Collections.Generic.List[string]
    $cfgDirs = if ($script:ConfigReady) { $script:UserConfig.openvpn.log_dirs } else { $null }
    if ($cfgDirs) {
        foreach ($dir in $cfgDirs) {
            $expanded = $dir.Replace('{username}', $script:UserName).Replace('{userprofile}', $env:USERPROFILE)
            $candidates.Add((Join-Path $expanded "$($script:UserName).log"))
        }
    } else {
        $candidates.Add("C:\ProgramData\OpenVPN\Log\unknown.log")
        $candidates.Add("$env:USERPROFILE\OpenVPN\log\unknown.log")
    }
    return $candidates.ToArray()
}

function Set-DefaultConfigVars {
    $script:UserConfig = $null
    $script:UserName = ''
    $script:ServiceName = 'OpenVPNService'
    $script:InteractiveServiceName = 'OpenVPNServiceInteractive'
    $script:ConfigPath = ''
    $script:LogCandidates = @()
    $script:ConfigReady = $false
}

$script:UserConfig = Load-ShumeiConfig
if ($script:UserConfig) {
    $script:UserName = $script:UserConfig.username
    $script:ConfigReady = $true
} else {
    Set-DefaultConfigVars
}

$script:ServiceName = if ($script:ConfigReady -and $script:UserConfig.openvpn.service_name) { $script:UserConfig.openvpn.service_name } else { 'OpenVPNService' }
$script:InteractiveServiceName = if ($script:ConfigReady -and $script:UserConfig.openvpn.interactive_service_name) { $script:UserConfig.openvpn.interactive_service_name } else { 'OpenVPNServiceInteractive' }
$script:ConfigPath = Build-OvpnPath
$script:RepairScript = Join-Path $script:AppRoot 'repair-company-openvpn.ps1'
$script:SitesPath = Join-Path $script:AppRoot 'company-vpn-sites.json'
$script:IconPath = Join-Path $script:AppRoot 'ShumeiVPN.ico'
$script:LogoPath = Join-Path $script:AppRoot 'ShumeiVPN-mark.png'
$script:LogCandidates = Build-LogCandidates
$script:LastSiteTest = '尚未检测'
$script:LastRemoteTest = '尚未检测'
$script:SiteOkCount = 0
$script:SiteDoneCount = 0
$script:SiteTotalCount = 0
$script:RemoteOkCount = 0
$script:RemoteTotalCount = 0
$script:SiteCheckRunning = $false
$script:RemoteCheckRunning = $false
$script:SiteJobFile = $null
$script:SiteJobProcess = $null
$script:SiteJobLines = 0
$script:RemoteJobFile = $null
$script:RemoteJobProcess = $null
$script:RemoteJobLines = 0
$script:CurrentLogPath = $null
$script:CurrentLogStamp = $null
$script:LogWatcher = $null
$script:LogLastPosition = 0
$script:ActivityLayoutInitialized = $false
$script:ProgressValue = 0
$script:ProgressMaximum = 1

$Colors = @{
    Bg = [Drawing.Color]::FromArgb(248, 250, 252)
    Card = [Drawing.Color]::White
    CardBorder = [Drawing.Color]::FromArgb(226, 232, 240)
    Ink = [Drawing.Color]::FromArgb(15, 23, 42)
    Muted = [Drawing.Color]::FromArgb(100, 116, 139)
    Line = [Drawing.Color]::FromArgb(226, 232, 240)
    Blue = [Drawing.Color]::FromArgb(42, 120, 214)
    BlueHover = [Drawing.Color]::FromArgb(30, 100, 190)
    Green = [Drawing.Color]::FromArgb(12, 163, 12)
    GreenBg = [Drawing.Color]::FromArgb(220, 252, 231)
    Amber = [Drawing.Color]::FromArgb(217, 119, 6)
    AmberBg = [Drawing.Color]::FromArgb(254, 243, 199)
    Red = [Drawing.Color]::FromArgb(208, 59, 59)
    RedBg = [Drawing.Color]::FromArgb(254, 226, 226)
    SoftBlue = [Drawing.Color]::FromArgb(239, 246, 255)
}

function New-Font($size, $bold = $false) {
    $style = if ($bold) { [Drawing.FontStyle]::Bold } else { [Drawing.FontStyle]::Regular }
    New-Object Drawing.Font('Microsoft YaHei UI', $size, $style)
}

function New-Label($text, $x, $y, $w, $h, $size = 9, $bold = $false, $color = $null) {
    $label = New-Object Windows.Forms.Label
    $label.Text = $text
    $label.Location = New-Object Drawing.Point($x, $y)
    $label.Size = New-Object Drawing.Size($w, $h)
    $label.Font = New-Font $size $bold
    $label.ForeColor = if ($color) { $color } else { $Colors.Ink }
    $label.BackColor = [Drawing.Color]::Transparent
    $label.AutoEllipsis = $true
    return $label
}

function New-Card($x, $y, $w, $h) {
    $panel = New-Object Windows.Forms.Panel
    $panel.Location = New-Object Drawing.Point($x, $y)
    $panel.Size = New-Object Drawing.Size($w, $h)
    $panel.BackColor = $Colors.Card
    $panel.BorderStyle = 'None'
    return $panel
}

function New-Button($text, $w, $handler, $primary = $false) {
    $button = New-Object Windows.Forms.Button
    $button.Text = $text
    $button.Size = New-Object Drawing.Size($w, 32)
    $button.Font = New-Font 9 $false
    $button.FlatStyle = 'Flat'
    $button.FlatAppearance.BorderSize = 1
    $button.FlatAppearance.BorderColor = if ($primary) { $Colors.Blue } else { $Colors.Line }
    $button.BackColor = if ($primary) { $Colors.Blue } else { [Drawing.Color]::White }
    $button.ForeColor = if ($primary) { [Drawing.Color]::White } else { $Colors.Ink }
    $button.TextAlign = 'MiddleCenter'
    $button.Tag = [pscustomobject]@{
        Normal = $button.BackColor
        Hover = if ($primary) { $Colors.BlueHover } else { $Colors.SoftBlue }
        Border = $button.FlatAppearance.BorderColor
        IsPrimary = $primary
    }
    $button.Cursor = [Windows.Forms.Cursors]::Hand
    $button.Add_MouseEnter({
        $this.BackColor = $this.Tag.Hover
        if (-not $this.Tag.IsPrimary) { $this.FlatAppearance.BorderColor = $Colors.Blue }
    })
    $button.Add_MouseLeave({
        $this.BackColor = $this.Tag.Normal
        $this.FlatAppearance.BorderColor = $this.Tag.Border
    })
    $button.Add_Click($handler)
    return $button
}

function Add-Activity($message) {
    $line = "[{0}] {1}" -f (Get-Date -Format 'HH:mm:ss'), $message
    if ($activityBox) {
        $activityBox.AppendText($line + [Environment]::NewLine)
        $activityBox.SelectionStart = $activityBox.TextLength
        $activityBox.ScrollToCaret()
    }
}

function Set-Progress($value, $maximum, $text) {
    $script:ProgressValue = [Math]::Min([Math]::Max(0, [int]$value), [Math]::Max(1, [int]$maximum))
    $script:ProgressMaximum = [Math]::Max(1, [int]$maximum)
    if ($progressBar) {
        if ($progressBar -is [Windows.Forms.ProgressBar]) {
            $progressBar.Maximum = $script:ProgressMaximum
            $progressBar.Value = $script:ProgressValue
        } else {
            Resize-ProgressFill
        }
    }
    if ($progressLabel) { $progressLabel.Text = $text }
}

function Get-DefaultSites {
    @(
        @{ Name = '管理后台'; Url = 'https://admin.ishumei.com/' },
        @{ Name = 'Jira'; Url = 'http://jira.ishumei.com/secure/Dashboard.jspa' },
        @{ Name = 'Confluence'; Url = 'http://cf.ishumei.com/' },
        @{ Name = 'GitLab'; Url = 'https://gitlab.ishumei.com/' },
        @{ Name = 'Jenkins'; Url = 'https://jenkins.ishumei.com/' },
        @{ Name = 'Grafana'; Url = 'https://grafana.ishumei.com/' },
        @{ Name = 'BI'; Url = 'http://bi.ishumei.com/' }
    )
}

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

function Load-Sites {
    if (Test-Path $script:SitesPath) {
        try {
            $items = Get-Content -Raw -Encoding UTF8 $script:SitesPath | ConvertFrom-Json
            $loaded = @()
            foreach ($item in @(Get-SiteItems $items)) {
                if ($item.name -and $item.url) {
                    $loaded += @{ Name = [string]$item.name; Url = [string]$item.url }
                }
            }
            if ($loaded.Count -gt 0) { return $loaded }
        } catch {}
    }
    return Get-DefaultSites
}

function Convert-ServiceStatus($status) {
    switch ($status.ToString()) {
        'Running' { '运行中' }
        'Stopped' { '已停止' }
        'StartPending' { '正在启动' }
        'StopPending' { '正在停止' }
        'Paused' { '已暂停' }
        default { $status.ToString() }
    }
}

function Convert-StartType($startType) {
    switch ($startType.ToString()) {
        'Automatic' { '开机自动' }
        'Manual' { '手动' }
        'Disabled' { '已禁用' }
        default { $startType.ToString() }
    }
}

function Get-VpnIPv4 {
    Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue |
        Where-Object { $_.InterfaceAlias -match 'OpenVPN|TAP' -and $_.IPAddress -like '10.8.*' -and $_.AddressState -eq 'Preferred' } |
        Select-Object -First 1
}

function Get-VpnRoutes {
    $routes = Get-NetRoute -ErrorAction SilentlyContinue |
        Where-Object {
            $_.InterfaceAlias -match 'OpenVPN|TAP' -and
            $_.NextHop -match '^10\.8\.' -and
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

function Get-RemoteEndpoints {
    if (-not (Test-Path $script:ConfigPath)) { return @() }
    $endpoints = @()
    foreach ($line in Get-Content $script:ConfigPath) {
        if ($line -match '^remote\s+(\S+)\s+(\d+)') {
            $endpoints += [pscustomobject]@{ Host = $matches[1]; Port = [int]$matches[2] }
        }
    }
    return $endpoints
}

function Get-RemoteSummary {
    $remotes = @(Get-RemoteEndpoints)
    if ($remotes.Count -eq 0) { return '未找到 remote' }
    return (($remotes | ForEach-Object { "$($_.Host):$($_.Port)" }) -join '  |  ')
}

function Get-UriPort($uri) {
    if ($uri.Port -gt 0) { return [int]$uri.Port }
    if ($uri.Scheme -eq 'https') { return 443 }
    return 80
}

function Get-LatestLogPath {
    $logs = @(Get-OpenVpnLogFiles)
    if ($logs.Count -eq 0) { return $null }
    return $logs[0].FullName
}

function Get-OpenVpnLogFiles {
    $paths = New-Object System.Collections.Generic.List[string]
    foreach ($candidate in $script:LogCandidates) {
        if (Test-Path $candidate) { [void]$paths.Add((Resolve-Path $candidate).Path) }
    }
    $scanDirs = New-Object System.Collections.Generic.List[string]
    $cfgDirs = $script:UserConfig.openvpn.log_dirs
    if ($cfgDirs) {
        foreach ($d in $cfgDirs) { [void]$scanDirs.Add((Expand-ConfigPath $d)) }
    } else {
        [void]$scanDirs.Add('C:\ProgramData\OpenVPN\Log')
        [void]$scanDirs.Add("$env:USERPROFILE\OpenVPN\log")
        [void]$scanDirs.Add('C:\Program Files\OpenVPN\log')
        [void]$scanDirs.Add('C:\Program Files\OpenVPN\logs')
    }
    foreach ($dir in $scanDirs) {
        if (Test-Path $dir) {
            Get-ChildItem -Path $dir -Filter '*.log' -File -ErrorAction SilentlyContinue |
                ForEach-Object {
                    if (-not $paths.Contains($_.FullName)) { [void]$paths.Add($_.FullName) }
                }
        }
    }

    $paths |
        Where-Object { Test-Path $_ } |
        ForEach-Object { Get-Item -LiteralPath $_ } |
        Sort-Object @{Expression='LastWriteTime'; Descending=$true}, FullName
}

function Get-LogInfoText($logPath) {
    if (-not $logPath -or -not (Test-Path $logPath)) { return '日志来源：未找到 数美VPN 日志文件' }
    $item = Get-Item -LiteralPath $logPath
    $age = (Get-Date) - $item.LastWriteTime
    $state = if ($age.TotalMinutes -gt 15) { '当前日志未更新' } else { '最近有更新' }
    "日志来源：{0} | 更新时间：{1} | 大小：{2:N0} KB | {3}" -f $item.FullName, $item.LastWriteTime.ToString('yyyy-MM-dd HH:mm:ss'), ($item.Length / 1KB), $state
}

function Get-SelectedLogPath {
    if ($logCombo -and $logCombo.SelectedItem) {
        $selected = [string]$logCombo.SelectedItem
        if ($selected -match '^\[(.*?)\]\s+(.*)$') {
            $path = $matches[2]
            if (Test-Path $path) { return $path }
        }
    }
    return Get-LatestLogPath
}

function Get-LogTail {
    $logPath = Get-SelectedLogPath
    if (-not $logPath) { return '暂时没有找到 数美VPN 日志文件。' }
    $tail = Get-Content -Path $logPath -Tail 80 -ErrorAction SilentlyContinue
    return ("{0}{1}{2}" -f $logPath, [Environment]::NewLine, ($tail -join [Environment]::NewLine))
}

function Refresh-LogList($selectLatest = $false) {
    if (-not $logCombo) { return }
    $previous = $script:CurrentLogPath
    $logs = @(Get-OpenVpnLogFiles)
    $logCombo.BeginUpdate()
    $logCombo.Items.Clear()
    foreach ($log in $logs) {
        $age = (Get-Date) - $log.LastWriteTime
        $state = if ($age.TotalMinutes -gt 15) { '旧' } else { '新' }
        [void]$logCombo.Items.Add(("[{0}] {1}" -f $state, $log.FullName))
    }
    $logCombo.EndUpdate()

    if ($logCombo.Items.Count -eq 0) { return }
    $selectedIndex = 0
    if (-not $selectLatest -and $previous) {
        for ($i = 0; $i -lt $logCombo.Items.Count; $i++) {
            if ([string]$logCombo.Items[$i] -like "*$previous") {
                $selectedIndex = $i
                break
            }
        }
    }
    $logCombo.SelectedIndex = $selectedIndex
}

function Refresh-LogView($force = $false) {
    if ($logCombo -and $logCombo.Items.Count -eq 0) { Refresh-LogList $true }
    $logPath = Get-SelectedLogPath
    if ($logInfoLabel) { $logInfoLabel.Text = Get-LogInfoText $logPath }
    if (-not $logPath) {
        if ($force -or -not $script:CurrentLogPath) { $logBox.Text = '暂时没有找到 数美VPN 日志文件。' }
        return
    }

    $item = Get-Item -LiteralPath $logPath
    $stamp = "{0}|{1}|{2}" -f $item.FullName, $item.LastWriteTimeUtc.Ticks, $item.Length
    if ($force -or $stamp -ne $script:CurrentLogStamp) {
        $script:CurrentLogPath = $item.FullName
        $script:CurrentLogStamp = $stamp
        $tail = Get-Content -Path $item.FullName -Tail 120 -ErrorAction SilentlyContinue
        $logBox.Text = ("{0}{1}{2}" -f $item.FullName, [Environment]::NewLine, ($tail -join [Environment]::NewLine))
        $script:LogLastPosition = $item.Length
    }
}

function Start-LogWatcher {
    $logPath = Get-SelectedLogPath
    if (-not $logPath -or -not (Test-Path $logPath)) { return }
    Stop-LogWatcher
    $script:LogLastPosition = (Get-Item -LiteralPath $logPath).Length
    $script:LogWatcher = [pscustomobject]@{ Path = $logPath; Active = $true }
}

function Stop-LogWatcher {
    if ($script:LogWatcher) {
        $script:LogWatcher.Active = $false
        $script:LogWatcher = $null
    }
}

function Poll-LogUpdate {
    if (-not $script:LogWatcher -or -not $script:LogWatcher.Active) { return }
    $logPath = $script:LogWatcher.Path
    if (-not $logPath -or -not (Test-Path $logPath)) { return }
    if (-not $logBox) { return }

    try {
        $currentPath = Get-SelectedLogPath
        if ($currentPath -ne $logPath) {
            Stop-LogWatcher
            if ($currentPath) { Start-LogWatcher }
            return
        }

        $fs = [System.IO.File]::Open($logPath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
        if ($fs.Length -gt $script:LogLastPosition) {
            $fs.Seek($script:LogLastPosition, [System.IO.SeekOrigin]::Begin) | Out-Null
            $reader = New-Object System.IO.StreamReader($fs)
            $newContent = $reader.ReadToEnd()
            $reader.Close()
            $script:LogLastPosition = $fs.Length
            if ($newContent) {
                if ($logBox.TextLength -gt 50000) {
                    $logBox.Text = $logBox.Text.Substring($logBox.TextLength - 30000)
                }
                $logBox.AppendText($newContent)
                $logBox.SelectionStart = $logBox.TextLength
                $logBox.ScrollToCaret()
            }
        }
        $fs.Close()
    } catch {}
}

function Remove-AdminWlanOverride {
    $entries = $script:UserConfig.route_cleanup
    if (-not $entries -or $entries.Count -eq 0) { return }
    foreach ($entry in $entries) {
        $mask = if ($entry.mask) { $entry.mask } else { '255.255.255.255' }
        & route.exe delete $entry.destination mask $mask 2>$null | Out-Null
    }
}

function Invoke-ServiceAction($action) {
    $routeCmds = ''
    $entries = $script:UserConfig.route_cleanup
    if ($entries -and $entries.Count -gt 0) {
        foreach ($entry in $entries) {
            $mask = if ($entry.mask) { $entry.mask } else { '255.255.255.255' }
            $routeCmds += "; route.exe delete $($entry.destination) mask $mask 2>`$null | Out-Null"
        }
    }
    $scriptText = if ($action -eq 'restart') {
        "Restart-Service OpenVPNService -Force -ErrorAction SilentlyContinue$routeCmds"
    } else {
        "Set-Service OpenVPNService -StartupType Automatic; Start-Service OpenVPNService -ErrorAction SilentlyContinue$routeCmds"
    }
    Start-Process powershell.exe -ArgumentList "-NoProfile -ExecutionPolicy Bypass -Command `"$scriptText`"" -WindowStyle Hidden | Out-Null
}

function Get-ProxyInfo {
    $reg = Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings' -ErrorAction SilentlyContinue
    if (-not $reg) {
        return [pscustomobject]@{ Summary = '未读取到系统代理'; Detail = ''; Healthy = $false }
    }
    $enabled = [int]$reg.ProxyEnable -eq 1
    $server = [string]$reg.ProxyServer
    $override = [string]$reg.ProxyOverride
    $hasIshumei = $override -match '\*\.ishumei\.com|ishumei\.com'
    $summary = if ($enabled) { "已开启: $server" } else { '未开启' }
    $detail = if ($hasIshumei) { 'ishumei 域名已在旁路' } else { 'ishumei 旁路缺失' }
    return [pscustomobject]@{ Summary = $summary; Detail = $detail; Healthy = (-not $enabled) -or $hasIshumei }
}

function Get-SiteDiagnostic($site, $runHttp = $true) {
    $uri = [Uri]$site.Url
    $dns = Resolve-DnsName $uri.Host -ErrorAction SilentlyContinue |
        Where-Object { $_.Type -eq 'A' } |
        Select-Object -First 1
    $ip = if ($dns) { $dns.IPAddress } else { '' }
    $route = $null
    if ($ip) {
        $route = Find-NetRoute -RemoteIPAddress $ip -ErrorAction SilentlyContinue |
            Where-Object { $_.NextHop } |
            Select-Object -First 1
    }
    $via = if ($route) {
        if ($route.InterfaceAlias -match 'OpenVPN|TAP') { 'VPN' } else { $route.InterfaceAlias }
    } else {
        '未找到'
    }

    $httpCode = ''
    $result = '未测试'
    $note = ''
    if ($runHttp) {
        $port = Get-UriPort $uri
        $output = & curl.exe --noproxy '*' -k -sS -I -L --connect-timeout 5 --max-time 15 $site.Url 2>$null
        $exit = $LASTEXITCODE
        $statusLines = @($output | Select-String -Pattern '^HTTP/' | ForEach-Object { $_.ToString() })
        if ($statusLines.Count -gt 0) {
            $codes = @()
            foreach ($line in $statusLines) {
                if ($line -match 'HTTP/\S+\s+(\d{3})') { $codes += $matches[1] }
            }
            $httpCode = ($codes -join ' -> ')
            $final = if ($codes.Count -gt 0) { [int]$codes[-1] } else { 0 }
            if ($final -ge 200 -and $final -lt 400) {
                $result = '通过'
                $note = 'HTTP 正常'
            } elseif ($final -in 401, 403) {
                $result = '可达'
                $note = '需要登录/权限'
            } elseif ($final -ge 100 -and $final -lt 600) {
                $result = '可达'
                $note = "HTTP $final"
            } else {
                $result = '异常'
                $note = "HTTP $final"
            }
        } else {
            $tcpOk = Test-TcpPort $uri.Host $port 3000
            if ($tcpOk) {
                $result = '可达'
                $note = "TCP $port 可连接，curl exit=$exit"
            } else {
                $result = '失败'
                $note = "TCP $port 失败，curl exit=$exit"
            }
        }
    }

    [pscustomobject]@{
        Name = $site.Name
        Url = $site.Url
        Host = $uri.Host
        IP = $ip
        Via = $via
        Http = $httpCode
        Result = $result
        Note = $note
    }
}

function Fill-ListView($listView, $rows, $columns) {
    $listView.BeginUpdate()
    $listView.Items.Clear()
    foreach ($row in $rows) {
        $first = [string]$row.($columns[0])
        $item = New-Object Windows.Forms.ListViewItem -ArgumentList $first
        for ($i = 1; $i -lt $columns.Count; $i++) {
            [void]$item.SubItems.Add([string]$row.($columns[$i]))
        }
        if ($row.Result -eq '通过' -or $row.Result -eq '可达') {
            $item.ForeColor = $Colors.Green
        } elseif ($row.Result -eq '失败' -or $row.Result -eq '异常') {
            $item.ForeColor = $Colors.Red
        }
        [void]$listView.Items.Add($item)
    }
    $listView.EndUpdate()
}

function Refresh-RoutesTable {
    $routes = @(Get-VpnRoutes)
    $routeList.BeginUpdate()
    $routeList.Items.Clear()
    foreach ($route in $routes) {
        $item = New-Object Windows.Forms.ListViewItem -ArgumentList $route.DestinationPrefix
        [void]$item.SubItems.Add($route.NextHop)
        [void]$item.SubItems.Add($route.InterfaceAlias)
        [void]$item.SubItems.Add([string]$route.RouteMetric)
        [void]$routeList.Items.Add($item)
    }
    $routeList.EndUpdate()
}

function Refresh-SitesTable($runHttp = $false) {
    $script:Sites = @(Load-Sites)
    $rows = @()
    $ok = 0
    foreach ($site in $script:Sites) {
        $diag = Get-SiteDiagnostic $site $runHttp
        if ($diag.Result -eq '通过' -or $diag.Result -eq '可达') { $ok += 1 }
        $rows += $diag
    }
    if ($runHttp) {
        $script:SiteOkCount = $ok
        $script:LastSiteTest = "{0}，{1}/{2} 可达" -f (Get-Date -Format 'HH:mm:ss'), $ok, $script:Sites.Count
    }
    Fill-ListView $siteList $rows @('Name', 'Host', 'IP', 'Via', 'Http', 'Result', 'Note')
}

function Refresh-Status {
    $script:Sites = @(Load-Sites)
    $svc = Get-Service $script:ServiceName -ErrorAction SilentlyContinue
    $interactive = Get-Service $script:InteractiveServiceName -ErrorAction SilentlyContinue
    $ip = Get-VpnIPv4
    $routes = @(Get-VpnRoutes)
    $proxy = Get-ProxyInfo
    $remotes = Get-RemoteSummary

    $serviceText = if ($svc) { "{0} / {1}" -f (Convert-ServiceStatus $svc.Status), (Convert-StartType $svc.StartType) } else { '未安装' }
    $interactiveText = if ($interactive) { "{0} / {1}" -f (Convert-ServiceStatus $interactive.Status), (Convert-StartType $interactive.StartType) } else { '未安装' }
    $ipText = if ($ip) { $ip.IPAddress } else { '未获取' }

    $cardIpValue.Text = $ipText
    $cardRouteValue.Text = [string]$routes.Count
    $cardSiteValue.Text = if ($script:LastSiteTest -eq '尚未检测') { "未测/$($script:Sites.Count)" } else { "{0}/{1}" -f $script:SiteOkCount, $script:Sites.Count }
    $cardProxyValue.Text = if ($proxy.Healthy) { '正常' } else { '需检查' }
    if ($script:LastRemoteTest -ne '尚未检测' -and $script:RemoteTotalCount -gt 0) {
        $cardRemoteValue.Text = "{0}/{1} 可连" -f $script:RemoteOkCount, $script:RemoteTotalCount
    } else {
        $cardRemoteValue.Text = if ($remotes.Length -gt 36) { $remotes.Substring(0, 36) + '...' } else { $remotes }
    }

    $serviceValue.Text = $serviceText
    $interactiveValue.Text = $interactiveText
    $remoteValue.Text = $remotes
    $proxyValue.Text = "$($proxy.Summary) / $($proxy.Detail)"
    $lastTestValue.Text = $script:LastSiteTest
    $lastRemoteValue.Text = $script:LastRemoteTest

    if ($svc -and $svc.Status -eq 'Running' -and $ip) {
        $statusPill.BackColor = $Colors.GreenBg
        $statusText.Text = '已连接'
        $statusText.ForeColor = $Colors.Green
        $heroTitle.Text = '公司内网已挂载'
        $heroSubtitle.Text = "VPN IP $($ip.IPAddress) · $($routes.Count) 条路由 · $($script:Sites.Count) 个检测入口"
    } elseif ($svc -and $svc.Status -eq 'Running') {
        $statusPill.BackColor = $Colors.AmberBg
        $statusText.Text = '正在连接'
        $statusText.ForeColor = $Colors.Amber
        $heroTitle.Text = '正在等待 VPN 地址'
        $heroSubtitle.Text = '服务已启动，正在等待 数美VPN 分配 10.8.x.x 地址'
    } else {
        $statusPill.BackColor = $Colors.RedBg
        $statusText.Text = '未连接'
        $statusText.ForeColor = $Colors.Red
        $heroTitle.Text = '公司内网未连接'
        $heroSubtitle.Text = '点击启动连接或重新连接'
    }
}

function Test-Sites {
    if ($script:SiteCheckRunning) { return }
    $script:SiteCheckRunning = $true
    foreach ($button in @($siteCheckButton, $siteCheckButton2)) {
        if ($button) {
            $button.Enabled = $false
            $button.Text = '检测中...'
        }
    }

    $script:Sites = @(Load-Sites)
    $siteList.BeginUpdate()
    $siteList.Items.Clear()
    foreach ($site in $script:Sites) {
        $uri = [Uri]$site.Url
        $item = New-Object Windows.Forms.ListViewItem -ArgumentList $site.Name
        [void]$item.SubItems.Add($uri.Host)
        [void]$item.SubItems.Add('')
        [void]$item.SubItems.Add('等待')
        [void]$item.SubItems.Add('')
        [void]$item.SubItems.Add('等待中')
        [void]$item.SubItems.Add('排队')
        $item.ForeColor = $Colors.Muted
        [void]$siteList.Items.Add($item)
    }
    $siteList.EndUpdate()

    Add-Activity "开始检测公司网站，共 $($script:Sites.Count) 个入口。"
    Set-Progress 0 $script:Sites.Count '公司网站检测中...'
    $script:SiteOkCount = 0
    $script:SiteDoneCount = 0
    $script:SiteTotalCount = $script:Sites.Count
    $script:SiteJobLines = 0
    $script:SiteJobFile = Join-Path $env:TEMP ("ShumeiVPN-sites-{0}.jsonl" -f ([Guid]::NewGuid().ToString('N')))
    $jobScript = Join-Path $env:TEMP ("ShumeiVPN-sites-{0}.ps1" -f ([Guid]::NewGuid().ToString('N')))
    $sitesPathEsc = $script:SitesPath.Replace("'", "''")
    $outPathEsc = $script:SiteJobFile.Replace("'", "''")
    $job = @"
`$OutPath = '$outPathEsc'
`$SitesPath = '$sitesPathEsc'
function Emit(`$o) { (`$o | ConvertTo-Json -Compress -Depth 6) | Add-Content -Path `$OutPath -Encoding UTF8 }
function Get-SiteItems(`$items) {
    `$result = @()
    if (`$null -eq `$items) { return `$result }
    if (`$items -is [System.Array]) {
        foreach (`$item in `$items) { `$result += Get-SiteItems `$item }
        return `$result
    }
    if (`$items.PSObject.Properties.Name -contains 'name' -and `$items.PSObject.Properties.Name -contains 'url') {
        `$result += `$items
        return `$result
    }
    foreach (`$property in `$items.PSObject.Properties) {
        if (`$property.Value -and `$property.Value -is [System.Array]) {
            foreach (`$item in `$property.Value) { `$result += Get-SiteItems `$item }
        }
    }
    return `$result
}
function Get-UriPort(`$uri) {
    if (`$uri.Port -gt 0) { return [int]`$uri.Port }
    if (`$uri.Scheme -eq 'https') { return 443 }
    return 80
}
function Test-TcpPort(`$targetHost, `$port, `$timeoutMs = 3000) {
    `$client = New-Object System.Net.Sockets.TcpClient
    try {
        `$async = `$client.BeginConnect(`$targetHost, [int]`$port, `$null, `$null)
        `$ok = `$async.AsyncWaitHandle.WaitOne(`$timeoutMs, `$false)
        if (-not `$ok) { return `$false }
        `$client.EndConnect(`$async)
        return `$client.Connected
    } catch {
        return `$false
    } finally {
        `$client.Close()
    }
}
function Get-Diag(`$site) {
    `$uri = [Uri]`$site.url
    `$dns = Resolve-DnsName `$uri.Host -ErrorAction SilentlyContinue | Where-Object { `$_.Type -eq 'A' } | Select-Object -First 1
    `$ip = if (`$dns) { `$dns.IPAddress } else { '' }
    `$route = `$null
    if (`$ip) { `$route = Find-NetRoute -RemoteIPAddress `$ip -ErrorAction SilentlyContinue | Where-Object { `$_.NextHop } | Select-Object -First 1 }
    `$via = if (`$route) { if (`$route.InterfaceAlias -match 'OpenVPN|TAP') { 'VPN' } else { `$route.InterfaceAlias } } else { '未找到' }
    `$port = Get-UriPort `$uri
    `$output = & curl.exe --noproxy '*' -k -sS -I -L --connect-timeout 5 --max-time 15 `$site.url 2>`$null
    `$exit = `$LASTEXITCODE
    `$statusLines = @(`$output | Select-String -Pattern '^HTTP/' | ForEach-Object { `$_.ToString() })
    `$httpCode = ''
    `$result = '失败'
    `$note = "curl exit=`$exit"
    if (`$statusLines.Count -gt 0) {
        `$codes = @()
        foreach (`$line in `$statusLines) { if (`$line -match 'HTTP/\S+\s+(\d{3})') { `$codes += `$matches[1] } }
        `$httpCode = (`$codes -join ' -> ')
        `$final = if (`$codes.Count -gt 0) { [int]`$codes[-1] } else { 0 }
        if (`$final -ge 200 -and `$final -lt 400) { `$result = '通过'; `$note = 'HTTP 正常' }
        elseif (`$final -in 401,403) { `$result = '可达'; `$note = '需要登录/权限' }
        elseif (`$final -ge 100 -and `$final -lt 600) { `$result = '可达'; `$note = "HTTP `$final" }
        else { `$result = '异常'; `$note = "HTTP `$final" }
    } else {
        `$tcpOk = Test-TcpPort `$uri.Host `$port 3000
        if (`$tcpOk) { `$result = '可达'; `$note = "TCP `$port 可连接，curl exit=`$exit" }
        else { `$result = '失败'; `$note = "TCP `$port 失败，curl exit=`$exit" }
    }
    [pscustomobject]@{ Kind='SiteDone'; Name=[string]`$site.name; Url=[string]`$site.url; Host=`$uri.Host; IP=`$ip; Via=`$via; Http=`$httpCode; Result=`$result; Note=`$note }
}
`$sites = @(Get-SiteItems (Get-Content -Raw -Encoding UTF8 `$SitesPath | ConvertFrom-Json))
Emit ([pscustomobject]@{ Kind='Started'; Total=`$sites.Count })
`$i = 0
foreach (`$site in `$sites) {
    `$i += 1
    Emit ([pscustomobject]@{ Kind='SiteStart'; Name=[string]`$site.name; Url=[string]`$site.url; Index=`$i; Total=`$sites.Count })
    `$diag = Get-Diag `$site
    `$diag | Add-Member -NotePropertyName Index -NotePropertyValue `$i -Force
    `$diag | Add-Member -NotePropertyName Total -NotePropertyValue `$sites.Count -Force
    Emit `$diag
}
Emit ([pscustomobject]@{ Kind='Complete'; Total=`$sites.Count })
"@
    Set-Content -Path $jobScript -Value $job -Encoding UTF8
    $script:SiteJobProcess = Start-Process powershell.exe -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$jobScript`"" -WindowStyle Hidden -PassThru
}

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

function Test-Remotes {
    if ($script:RemoteCheckRunning) { return }
    $script:RemoteCheckRunning = $true
    foreach ($button in @($remoteCheckButton, $remoteCheckButton2)) {
        if ($button) {
            $button.Enabled = $false
            $button.Text = '检测中...'
        }
    }
    $remoteList.BeginUpdate()
    $remoteList.Items.Clear()
    $endpoints = @(Get-RemoteEndpoints)
    $script:RemoteOkCount = 0
    $script:RemoteTotalCount = $endpoints.Count
    foreach ($endpoint in $endpoints) {
        $item = New-Object Windows.Forms.ListViewItem -ArgumentList $endpoint.Host
        [void]$item.SubItems.Add([string]$endpoint.Port)
        [void]$item.SubItems.Add('等待中')
        $item.ForeColor = $Colors.Muted
        [void]$remoteList.Items.Add($item)
    }
    $remoteList.EndUpdate()
    Add-Activity "开始检测 VPN 入口 TCP，共 $($endpoints.Count) 个入口。"
    Set-Progress 0 $endpoints.Count 'VPN 入口检测中...'
    $script:RemoteJobLines = 0
    $script:RemoteJobFile = Join-Path $env:TEMP ("ShumeiVPN-remotes-{0}.jsonl" -f ([Guid]::NewGuid().ToString('N')))
    $jobScript = Join-Path $env:TEMP ("ShumeiVPN-remotes-{0}.ps1" -f ([Guid]::NewGuid().ToString('N')))
    $configEsc = $script:ConfigPath.Replace("'", "''")
    $outPathEsc = $script:RemoteJobFile.Replace("'", "''")
    $job = @"
`$OutPath = '$outPathEsc'
`$ConfigPath = '$configEsc'
function Emit(`$o) { (`$o | ConvertTo-Json -Compress -Depth 5) | Add-Content -Path `$OutPath -Encoding UTF8 }
function Test-TcpPort(`$targetHost, `$port, `$timeoutMs = 2500) {
    `$client = New-Object System.Net.Sockets.TcpClient
    try {
        `$async = `$client.BeginConnect(`$targetHost, [int]`$port, `$null, `$null)
        `$ok = `$async.AsyncWaitHandle.WaitOne(`$timeoutMs, `$false)
        if (-not `$ok) { return `$false }
        `$client.EndConnect(`$async)
        return `$client.Connected
    } catch {
        return `$false
    } finally {
        `$client.Close()
    }
}
`$endpoints = @()
foreach (`$line in Get-Content `$ConfigPath -ErrorAction SilentlyContinue) {
    if (`$line -match '^remote\s+(\S+)\s+(\d+)') { `$endpoints += [pscustomobject]@{ Host=`$matches[1]; Port=[int]`$matches[2] } }
}
Emit ([pscustomobject]@{ Kind='Started'; Total=`$endpoints.Count })
`$i = 0
foreach (`$endpoint in `$endpoints) {
    `$i += 1
    Emit ([pscustomobject]@{ Kind='RemoteStart'; Host=`$endpoint.Host; Port=`$endpoint.Port; Index=`$i; Total=`$endpoints.Count })
    `$ok = Test-TcpPort `$endpoint.Host `$endpoint.Port 2500
    Emit ([pscustomobject]@{ Kind='RemoteDone'; Host=`$endpoint.Host; Port=`$endpoint.Port; Ok=`$ok; Index=`$i; Total=`$endpoints.Count })
}
Emit ([pscustomobject]@{ Kind='Complete'; Total=`$endpoints.Count })
"@
    Set-Content -Path $jobScript -Value $job -Encoding UTF8
    $script:RemoteJobProcess = Start-Process powershell.exe -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$jobScript`"" -WindowStyle Hidden -PassThru
}

function Export-DiagnosticReport {
    $path = Join-Path $script:AppRoot ("ShumeiVPN-diagnostic-{0}.txt" -f (Get-Date -Format 'yyyyMMdd-HHmmss'))
    $svc = Get-Service $script:ServiceName -ErrorAction SilentlyContinue
    $ip = Get-VpnIPv4
    $routes = @(Get-VpnRoutes)
    $proxy = Get-ProxyInfo
    $lines = New-Object System.Collections.Generic.List[string]
    $lines.Add("ShumeiVPN Diagnostic")
    $lines.Add("Time: $(Get-Date)")
    $lines.Add("Service: $($svc.Status) / $($svc.StartType)")
    $lines.Add("VPN IP: $($ip.IPAddress)")
    $lines.Add("Routes: $($routes.Count)")
    $lines.Add("Proxy: $($proxy.Summary) / $($proxy.Detail)")
    $lines.Add("Remotes: $(Get-RemoteSummary)")
    $lines.Add("")
    $lines.Add("Sites:")
    foreach ($site in @(Load-Sites)) {
        $diag = Get-SiteDiagnostic $site $false
        $lines.Add(" - $($diag.Name) $($diag.Host) $($diag.IP) via $($diag.Via)")
    }
    $lines.Add("")
    $lines.Add("Routes:")
    foreach ($route in $routes) {
        $lines.Add(" - $($route.DestinationPrefix) -> $($route.NextHop) metric $($route.RouteMetric)")
    }
    Set-Content -Path $path -Value ($lines -join [Environment]::NewLine) -Encoding UTF8
    [Windows.Forms.MessageBox]::Show("诊断报告已导出:`n$path", 'ShumeiVPN')
}

function Process-SiteEvent($data) {
    if ($data.Kind -eq 'SiteStart') {
        Add-Activity "正在检测 $($data.Name): $($data.Url)"
        Set-Progress ([int]$data.Index - 1) ([int]$data.Total) "正在检测 $($data.Name)..."
        return
    }
    if ($data.Kind -eq 'SiteDone') {
        $script:SiteDoneCount += 1
        if ($data.Result -eq '通过' -or $data.Result -eq '可达') {
            $script:SiteOkCount += 1
        }
        foreach ($item in $siteList.Items) {
            if ($item.Text -eq $data.Name -and $item.SubItems[1].Text -eq $data.Host) {
                $item.SubItems[2].Text = [string]$data.IP
                $item.SubItems[3].Text = [string]$data.Via
                $item.SubItems[4].Text = [string]$data.Http
                $item.SubItems[5].Text = [string]$data.Result
                $item.SubItems[6].Text = [string]$data.Note
                if ($data.Result -eq '通过' -or $data.Result -eq '可达') {
                    $item.ForeColor = $Colors.Green
                } elseif ($data.Result -eq '失败' -or $data.Result -eq '异常') {
                    $item.ForeColor = $Colors.Red
                } else {
                    $item.ForeColor = $Colors.Muted
                }
                break
            }
        }
        Add-Activity "$($data.Name) 检测完成：$($data.Result) $($data.Http) $($data.Note)"
        Set-Progress ([int]$data.Index) ([int]$data.Total) "公司网站检测 $($data.Index)/$($data.Total)"
        return
    }
    if ($data.Kind -eq 'Complete') {
        $ok = $script:SiteOkCount
        $total = if ($script:SiteTotalCount -gt 0) { $script:SiteTotalCount } else { [int]$data.Total }
        $script:SiteOkCount = $ok
        $script:LastSiteTest = "{0}，{1}/{2} 可达" -f (Get-Date -Format 'HH:mm:ss'), $ok, $total
        $script:SiteCheckRunning = $false
        foreach ($button in @($siteCheckButton, $siteCheckButton2)) {
            if ($button) {
                $button.Enabled = $true
                $button.Text = if ($button -eq $siteCheckButton) { '检测公司网站' } else { '立即检测' }
            }
        }
        Add-Activity "公司网站检测完成：$ok/$total 可达。"
        Set-Progress $total $total '检测完成'
        Refresh-Status
    }
}

function Process-RemoteEvent($data) {
    if ($data.Kind -eq 'RemoteStart') {
        Add-Activity "正在检测 VPN 入口 $($data.Host):$($data.Port)"
        Set-Progress ([int]$data.Index - 1) ([int]$data.Total) "VPN 入口检测 $($data.Index)/$($data.Total)"
        return
    }
    if ($data.Kind -eq 'RemoteDone') {
        foreach ($item in $remoteList.Items) {
            if ($item.Text -eq $data.Host -and $item.SubItems[1].Text -eq [string]$data.Port) {
                $item.SubItems[2].Text = if ($data.Ok) { '可连接' } else { '失败/超时' }
                $item.ForeColor = if ($data.Ok) { $Colors.Green } else { $Colors.Red }
                break
            }
        }
        Add-Activity "VPN 入口 $($data.Host):$($data.Port) -> $(if ($data.Ok) { '可连接' } else { '失败/超时' })"
        Set-Progress ([int]$data.Index) ([int]$data.Total) "VPN 入口检测 $($data.Index)/$($data.Total)"
        return
    }
    if ($data.Kind -eq 'Complete') {
        $ok = 0
        foreach ($item in $remoteList.Items) {
            if ($item.SubItems[2].Text -eq '可连接') { $ok += 1 }
        }
        $total = $remoteList.Items.Count
        $script:RemoteOkCount = $ok
        $script:RemoteTotalCount = $total
        $script:LastRemoteTest = "{0}，{1}/{2} 可连接" -f (Get-Date -Format 'HH:mm:ss'), $ok, $total
        $script:RemoteCheckRunning = $false
        foreach ($button in @($remoteCheckButton, $remoteCheckButton2)) {
            if ($button) {
                $button.Enabled = $true
                $button.Text = if ($button -eq $remoteCheckButton2) { '检测 VPN 入口' } else { '检测入口 TCP' }
            }
        }
        Add-Activity "VPN 入口 TCP 检测完成：$ok/$total 可连接。"
        $total = [Math]::Max(1, $remoteList.Items.Count)
        Set-Progress $total $total 'VPN 入口检测完成'
        Refresh-Status
    }
}

function Poll-JobFile($path, [ref]$lineCount, $handler) {
    if (-not $path -or -not (Test-Path $path)) { return }
    $lines = @(Get-Content -Path $path -Encoding UTF8 -ErrorAction SilentlyContinue)
    if ($lines.Count -le $lineCount.Value) { return }
    for ($i = $lineCount.Value; $i -lt $lines.Count; $i++) {
        $line = $lines[$i]
        if ([string]::IsNullOrWhiteSpace($line)) { continue }
        try {
            $data = $line | ConvertFrom-Json
            & $handler $data
        } catch {}
    }
    $lineCount.Value = $lines.Count
}

function Poll-Checks {
    Poll-JobFile $script:SiteJobFile ([ref]$script:SiteJobLines) ${function:Process-SiteEvent}
    Poll-JobFile $script:RemoteJobFile ([ref]$script:RemoteJobLines) ${function:Process-RemoteEvent}

    if ($script:SiteCheckRunning -and $script:SiteJobProcess -and $script:SiteJobProcess.HasExited) {
        $hasComplete = $false
        if ($script:SiteJobFile -and (Test-Path $script:SiteJobFile)) {
            $hasComplete = @(Get-Content $script:SiteJobFile -Encoding UTF8 -ErrorAction SilentlyContinue | Select-String '"Kind":"Complete"').Count -gt 0
        }
        if (-not $hasComplete) {
            $script:SiteCheckRunning = $false
            foreach ($button in @($siteCheckButton, $siteCheckButton2)) {
                if ($button) {
                    $button.Enabled = $true
                    $button.Text = if ($button -eq $siteCheckButton) { '检测公司网站' } else { '立即检测' }
                }
            }
            Add-Activity '公司网站检测异常结束，界面已恢复。'
            Set-Progress 0 1 '检测异常结束'
        }
    }

    if ($script:RemoteCheckRunning -and $script:RemoteJobProcess -and $script:RemoteJobProcess.HasExited) {
        $hasComplete = $false
        if ($script:RemoteJobFile -and (Test-Path $script:RemoteJobFile)) {
            $hasComplete = @(Get-Content $script:RemoteJobFile -Encoding UTF8 -ErrorAction SilentlyContinue | Select-String '"Kind":"Complete"').Count -gt 0
        }
        if (-not $hasComplete) {
            $script:RemoteCheckRunning = $false
            foreach ($button in @($remoteCheckButton, $remoteCheckButton2)) {
                if ($button) {
                    $button.Enabled = $true
                    $button.Text = if ($button -eq $remoteCheckButton2) { '检测 VPN 入口' } else { '检测入口 TCP' }
                }
            }
            Add-Activity 'VPN 入口检测异常结束，界面已恢复。'
            Set-Progress 0 1 '检测异常结束'
        }
    }
}

$form = New-Object Windows.Forms.Form
$form.Text = 'ShumeiVPN'
$form.Size = New-Object Drawing.Size(1020, 720)
$form.MinimumSize = New-Object Drawing.Size(860, 560)
$form.StartPosition = 'CenterScreen'
$form.Font = New-Font 9 $false
$form.BackColor = $Colors.Bg
$form.AutoScroll = $true
if (Test-Path $script:IconPath) { $form.Icon = New-Object Drawing.Icon($script:IconPath) }

$header = New-Card 14 12 974 64
$header.BackColor = [Drawing.Color]::White
$form.Controls.Add($header)

if (Test-Path $script:LogoPath) {
    $logo = New-Object Windows.Forms.PictureBox
    $logo.Image = [Drawing.Image]::FromFile($script:LogoPath)
    $logo.SizeMode = 'Zoom'
    $logo.Location = New-Object Drawing.Point(18, 14)
    $logo.Size = New-Object Drawing.Size(36, 36)
    $header.Controls.Add($logo)
}

$appName = New-Label 'ShumeiVPN' 64 10 160 24 14 $true $Colors.Ink
$header.Controls.Add($appName)
$heroTitle = New-Label '正在读取状态' 64 34 360 20 9 $false $Colors.Muted
$header.Controls.Add($heroTitle)
$heroSubtitle = New-Label '服务、路由、代理和检测入口会自动刷新' 64 50 0 0 0 $false $null
$heroSubtitle.Visible = $false

$statusPill = New-Object Windows.Forms.Panel
$statusPill.Location = New-Object Drawing.Point(720, 14)
$statusPill.Size = New-Object Drawing.Size(110, 36)
$statusPill.BackColor = $Colors.AmberBg
$header.Controls.Add($statusPill)
$statusText = New-Label '加载中' 0 6 108 24 11 $true $Colors.Amber
$statusText.TextAlign = 'MiddleCenter'
$statusPill.Controls.Add($statusText)

$buttonStrip = New-Object Windows.Forms.FlowLayoutPanel
$buttonStrip.Location = New-Object Drawing.Point(340, 22)
$buttonStrip.Size = New-Object Drawing.Size(370, 34)
$buttonStrip.FlowDirection = 'RightToLeft'
$buttonStrip.WrapContents = $false
$header.Controls.Add($buttonStrip)

[void]$buttonStrip.Controls.Add((New-Button '刷新' 64 { Refresh-Status; Refresh-RoutesTable; Refresh-SitesTable $false }))
[void]$buttonStrip.Controls.Add((New-Button '断开' 64 { Stop-Service $script:ServiceName -Force -ErrorAction SilentlyContinue; Refresh-Status }))
[void]$buttonStrip.Controls.Add((New-Button '重新连接' 80 { Add-Activity '正在请求重新连接 VPN...'; Invoke-ServiceAction 'restart'; Set-Progress 0 1 '正在重新连接...'; Add-Activity '重新连接命令已发送。' }))
[void]$buttonStrip.Controls.Add((New-Button '启动连接' 80 { Add-Activity '正在启动 VPN 服务...'; Invoke-ServiceAction 'start'; Set-Progress 0 1 '正在启动 VPN...'; Add-Activity '启动命令已发送。' } $true))

$cardY = 96
$cardW = 182
$cardGap = 14
$metricCards = @()
for ($i = 0; $i -lt 5; $i++) {
    $card = New-Card (14 + ($cardW + $cardGap) * $i) $cardY $cardW 68
    $card.BackColor = [Drawing.Color]::White
    $card.Padding = New-Object Windows.Forms.Padding(0)
    $form.Controls.Add($card)
    $accent = New-Object Windows.Forms.Panel
    $accent.Name = 'accent'
    $accent.Size = New-Object Drawing.Size(3, 68)
    $accent.Location = New-Object Drawing.Point(0, 0)
    $accent.BackColor = $Colors.Line
    $card.Controls.Add($accent)
    $metricCards += $card
}

$metricCards[0].Controls.Add((New-Label 'VPN 地址' 14 8 150 18 8 $false $Colors.Muted))
$cardIpValue = New-Label '-' 14 30 160 26 14 $true $Colors.Ink
$metricCards[0].Controls.Add($cardIpValue)
$metricCards[0].Controls['accent'].BackColor = $Colors.Blue

$metricCards[1].Controls.Add((New-Label 'VPN 路由' 14 8 150 18 8 $false $Colors.Muted))
$cardRouteValue = New-Label '-' 14 30 160 26 15 $true $Colors.Blue
$metricCards[1].Controls.Add($cardRouteValue)

$metricCards[2].Controls.Add((New-Label '入口可达' 14 8 150 18 8 $false $Colors.Muted))
$cardSiteValue = New-Label '-/-' 14 30 160 26 15 $true $Colors.Green
$metricCards[2].Controls.Add($cardSiteValue)

$metricCards[3].Controls.Add((New-Label '代理旁路' 14 8 150 18 8 $false $Colors.Muted))
$cardProxyValue = New-Label '-' 14 30 160 26 13 $true $Colors.Ink
$metricCards[3].Controls.Add($cardProxyValue)

$metricCards[4].Controls.Add((New-Label '连接入口' 14 8 150 18 8 $false $Colors.Muted))
$cardRemoteValue = New-Label '-' 14 30 160 26 9 $true $Colors.Ink
$metricCards[4].Controls.Add($cardRemoteValue)

$tabs = New-Object Windows.Forms.TabControl
$tabs.Location = New-Object Drawing.Point(14, 178)
$tabs.Size = New-Object Drawing.Size(976, 408)
$tabs.Font = New-Font 9 $false
$form.Controls.Add($tabs)

function Add-Tab($title) {
    $tab = New-Object Windows.Forms.TabPage
    $tab.Text = $title
    $tab.BackColor = $Colors.Bg
    $tab.AutoScroll = $true
    [void]$tabs.TabPages.Add($tab)
    return $tab
}

function New-ListView($x, $y, $w, $h, $columns) {
    $lv = New-Object Windows.Forms.ListView
    $lv.Location = New-Object Drawing.Point($x, $y)
    $lv.Size = New-Object Drawing.Size($w, $h)
    $lv.View = 'Details'
    $lv.FullRowSelect = $true
    $lv.GridLines = $true
    $lv.HideSelection = $false
    $lv.Font = New-Font 9 $false
    foreach ($column in $columns) {
        [void]$lv.Columns.Add($column[0], $column[1])
    }
    return $lv
}

$overviewTab = Add-Tab '概览'
$siteTab = Add-Tab '站点'
$routeTab = Add-Tab '路由'
$logTab = Add-Tab '日志'
$toolTab = Add-Tab '工具'

$tabs.Add_SelectedIndexChanged({
    Stop-LogWatcher
    if ($tabs.SelectedTab -eq $logTab) {
        Refresh-LogView $true
        Start-LogWatcher
    }
})

$overviewInfo = New-Card 14 14 940 150
$overviewTab.Controls.Add($overviewInfo)
$overviewInfo.Controls.Add((New-Label '运行状态' 16 12 100 22 10 $true $Colors.Ink))
$overviewInfo.Controls.Add((New-Label '核心服务' 18 44 80 20 9 $true $Colors.Muted))
$serviceValue = New-Label '-' 108 44 800 20 9 $false $Colors.Ink
$overviewInfo.Controls.Add($serviceValue)
$overviewInfo.Controls.Add((New-Label '交互服务' 18 68 80 20 9 $true $Colors.Muted))
$interactiveValue = New-Label '-' 108 68 800 20 9 $false $Colors.Ink
$overviewInfo.Controls.Add($interactiveValue)
$overviewInfo.Controls.Add((New-Label '连接入口' 18 92 80 20 9 $true $Colors.Muted))
$remoteValue = New-Label '-' 108 92 800 20 9 $false $Colors.Ink
$overviewInfo.Controls.Add($remoteValue)
$overviewInfo.Controls.Add((New-Label '系统代理' 18 116 80 20 9 $true $Colors.Muted))
$proxyValue = New-Label '-' 108 116 800 20 9 $false $Colors.Ink
$overviewInfo.Controls.Add($proxyValue)

$overviewButtons = New-Object Windows.Forms.FlowLayoutPanel
$overviewButtons.Location = New-Object Drawing.Point(14, 176)
$overviewButtons.Size = New-Object Drawing.Size(940, 36)
$overviewButtons.WrapContents = $false
$overviewButtons.AutoScroll = $true
$overviewTab.Controls.Add($overviewButtons)
$siteCheckButton = New-Button '检测公司网站' 112 { Test-Sites } $true
[void]$overviewButtons.Controls.Add($siteCheckButton)
$remoteCheckButton2 = New-Button '检测 VPN 入口' 112 { Test-Remotes }
[void]$overviewButtons.Controls.Add($remoteCheckButton2)
[void]$overviewButtons.Controls.Add((New-Button '修复配置' 90 { if (Test-Path $script:RepairScript) { & powershell.exe -WindowStyle Hidden -NoProfile -ExecutionPolicy Bypass -File $script:RepairScript; Refresh-Status; Refresh-RoutesTable; Refresh-SitesTable $false } }))
[void]$overviewButtons.Controls.Add((New-Button '导出诊断' 90 { Export-DiagnosticReport }))
[void]$overviewButtons.Controls.Add((New-Button '打开检测清单' 110 { if (Test-Path $script:SitesPath) { Start-Process notepad.exe $script:SitesPath } }))

$overviewMeta = New-Card 14 226 940 120
$overviewTab.Controls.Add($overviewMeta)
$overviewMeta.Controls.Add((New-Label '最近检测' 16 12 100 22 10 $true $Colors.Ink))
$overviewMeta.Controls.Add((New-Label '公司入口' 18 44 80 20 9 $true $Colors.Muted))
$lastTestValue = New-Label '-' 108 44 760 20 9 $false $Colors.Ink
$overviewMeta.Controls.Add($lastTestValue)
$overviewMeta.Controls.Add((New-Label 'VPN 入口' 18 68 80 20 9 $true $Colors.Muted))
$lastRemoteValue = New-Label '-' 108 68 760 20 9 $false $Colors.Ink
$overviewMeta.Controls.Add($lastRemoteValue)

$siteList = New-ListView 14 16 1088 410 @(
    @('名称', 120), @('域名', 210), @('IP', 130), @('路由', 90), @('HTTP', 150), @('结果', 80), @('备注', 210)
)
$siteTab.Controls.Add($siteList)
$siteButtons = New-Object Windows.Forms.FlowLayoutPanel
$siteButtons.Location = New-Object Drawing.Point(14, 438)
$siteButtons.Size = New-Object Drawing.Size(1088, 42)
$siteButtons.WrapContents = $false
$siteButtons.AutoScroll = $true
$siteTab.Controls.Add($siteButtons)
$siteCheckButton2 = New-Button '立即检测' 90 { Test-Sites } $true
[void]$siteButtons.Controls.Add($siteCheckButton2)
[void]$siteButtons.Controls.Add((New-Button '打开清单' 90 { if (Test-Path $script:SitesPath) { Start-Process notepad.exe $script:SitesPath } }))
[void]$siteButtons.Controls.Add((New-Button '刷新 DNS/路由' 120 { Refresh-SitesTable $false; Refresh-Status }))
$siteList.Add_DoubleClick({
    if ($siteList.SelectedItems.Count -gt 0) {
        $selectedHost = $siteList.SelectedItems[0].SubItems[1].Text
        $site = @(Load-Sites) | Where-Object { ([Uri]$_.Url).Host -eq $selectedHost } | Select-Object -First 1
        if ($site) { Start-Process $site.Url }
    }
})

$routeList = New-ListView 14 16 1088 410 @(
    @('目标网段', 220), @('下一跳', 140), @('网卡', 260), @('Metric', 80)
)
$routeTab.Controls.Add($routeList)
$routeButtons = New-Object Windows.Forms.FlowLayoutPanel
$routeButtons.Location = New-Object Drawing.Point(14, 438)
$routeButtons.Size = New-Object Drawing.Size(1088, 42)
$routeButtons.WrapContents = $false
$routeButtons.AutoScroll = $true
$routeTab.Controls.Add($routeButtons)
[void]$routeButtons.Controls.Add((New-Button '刷新路由' 90 { Refresh-RoutesTable; Refresh-Status } $true))
[void]$routeButtons.Controls.Add((New-Button '打开配置' 90 { if (Test-Path $script:ConfigPath) { Start-Process notepad.exe $script:ConfigPath } }))

$logInfoLabel = New-Label '日志来源：尚未刷新' 14 14 1088 22 9 $false $Colors.Muted
$logTab.Controls.Add($logInfoLabel)
$logCombo = New-Object Windows.Forms.ComboBox
$logCombo.Location = New-Object Drawing.Point(14, 42)
$logCombo.Size = New-Object Drawing.Size(1088, 28)
$logCombo.DropDownStyle = 'DropDownList'
$logCombo.Font = New-Font 9 $false
$logCombo.Add_SelectedIndexChanged({
    Refresh-LogView $true
})
$logTab.Controls.Add($logCombo)
$logBox = New-Object Windows.Forms.TextBox
$logBox.Location = New-Object Drawing.Point(14, 76)
$logBox.Size = New-Object Drawing.Size(1088, 350)
$logBox.Multiline = $true
$logBox.ReadOnly = $true
$logBox.ScrollBars = 'Both'
$logBox.WordWrap = $false
$logBox.Font = New-Object Drawing.Font('Consolas', 8.5)
$logBox.BackColor = [Drawing.Color]::White
$logTab.Controls.Add($logBox)
$logButtons = New-Object Windows.Forms.FlowLayoutPanel
$logButtons.Location = New-Object Drawing.Point(14, 438)
$logButtons.Size = New-Object Drawing.Size(1088, 42)
$logButtons.WrapContents = $false
$logButtons.AutoScroll = $true
$logTab.Controls.Add($logButtons)
[void]$logButtons.Controls.Add((New-Button '刷新列表' 90 { Refresh-LogList $true; Refresh-LogView $true } $true))
[void]$logButtons.Controls.Add((New-Button '刷新内容' 90 { Refresh-LogView $true }))
[void]$logButtons.Controls.Add((New-Button '打开日志文件' 110 { $log = Get-SelectedLogPath; if ($log) { Start-Process notepad.exe $log } }))
[void]$logButtons.Controls.Add((New-Button '打开日志目录' 110 { $log = Get-SelectedLogPath; if ($log) { Start-Process explorer.exe (Split-Path -Parent $log) } }))

$remoteList = New-ListView 18 20 520 250 @(
    @('Host', 260), @('Port', 90), @('TCP', 120)
)
$toolTab.Controls.Add($remoteList)
$toolBox = New-Object Windows.Forms.TextBox
$toolBox.Location = New-Object Drawing.Point(560, 20)
$toolBox.Size = New-Object Drawing.Size(540, 250)
$toolBox.Multiline = $true
$toolBox.ReadOnly = $true
$toolBox.ScrollBars = 'Vertical'
$toolBox.BackColor = [Drawing.Color]::White
$toolBox.Font = New-Font 9 $false
$toolTab.Controls.Add($toolBox)
$toolButtons = New-Object Windows.Forms.FlowLayoutPanel
$toolButtons.Location = New-Object Drawing.Point(18, 288)
$toolButtons.Size = New-Object Drawing.Size(1088, 42)
$toolButtons.WrapContents = $false
$toolButtons.AutoScroll = $true
$toolTab.Controls.Add($toolButtons)
$remoteCheckButton = New-Button '检测入口 TCP' 112 { Test-Remotes } $true
[void]$toolButtons.Controls.Add($remoteCheckButton)
[void]$toolButtons.Controls.Add((New-Button '打开软件目录' 112 { Start-Process explorer.exe $script:AppRoot }))
[void]$toolButtons.Controls.Add((New-Button '运行自检' 90 { Start-Process powershell.exe "-NoProfile -ExecutionPolicy Bypass -File `"$script:AppRoot\ShumeiVPN-selfcheck.ps1`"" }))
[void]$toolButtons.Controls.Add((New-Button '重新导入配置' 112 { Clear-ImportFiles; Show-ImportPanel }))
[void]$toolButtons.Controls.Add((New-Button '导出诊断' 90 { Export-DiagnosticReport }))

function Refresh-ToolBox {
    $proxy = Get-ProxyInfo
    $toolBox.Text = @(
        "系统代理: $($proxy.Summary)",
        "代理旁路: $($proxy.Detail)",
        "配置文件: $script:ConfigPath",
        "检测清单: $script:SitesPath",
        "软件目录: $script:AppRoot",
        "日志文件: $(Get-LatestLogPath)"
    ) -join [Environment]::NewLine
}

$activityPanel = New-Card 14 600 976 100
$form.Controls.Add($activityPanel)
$activityTitle = New-Label '活动流' 14 6 80 20 9 $true $Colors.Ink
$activityPanel.Controls.Add($activityTitle)
$progressLabel = New-Label '就绪' 100 6 500 20 9 $false $Colors.Muted
$activityPanel.Controls.Add($progressLabel)
$progressTrack = New-Object Windows.Forms.Panel
$progressTrack.Location = New-Object Drawing.Point(620, 8)
$progressTrack.Size = New-Object Drawing.Size(340, 16)
$progressTrack.BackColor = $Colors.SoftBlue
$activityPanel.Controls.Add($progressTrack)
$progressBar = New-Object Windows.Forms.Panel
$progressBar.Location = New-Object Drawing.Point(0, 0)
$progressBar.Size = New-Object Drawing.Size(0, 16)
$progressBar.BackColor = $Colors.Blue
$progressTrack.Controls.Add($progressBar)
$activityBox = New-Object Windows.Forms.TextBox
$activityBox.Location = New-Object Drawing.Point(14, 32)
$activityBox.Size = New-Object Drawing.Size(940, 56)
$activityBox.Multiline = $true
$activityBox.ReadOnly = $true
$activityBox.ScrollBars = 'Vertical'
$activityBox.BackColor = [Drawing.Color]::FromArgb(248, 250, 252)
$activityBox.BorderStyle = 'None'
$activityBox.Font = New-Object Drawing.Font('Consolas', 8.5)
$activityPanel.Controls.Add($activityBox)
Add-Activity 'ShumeiVPN 已启动，等待操作。'

$contentSplit = New-Object Windows.Forms.SplitContainer
$contentSplit.Orientation = 'Horizontal'
$contentSplit.SplitterWidth = 5
$contentSplit.Panel1MinSize = 240
$contentSplit.Panel2MinSize = 90
$contentSplit.BackColor = $Colors.Bg
$contentSplit.Panel1.BackColor = $Colors.Bg
$contentSplit.Panel2.BackColor = $Colors.Bg
$form.Controls.Remove($tabs)
$form.Controls.Remove($activityPanel)
$contentSplit.Panel1.Controls.Add($tabs)
$contentSplit.Panel2.Controls.Add($activityPanel)
$form.Controls.Add($contentSplit)
$contentSplit.BringToFront()

function Resize-ProgressFill {
    if (-not $progressTrack -or -not $progressBar) { return }
    $max = [Math]::Max(1, [int]$script:ProgressMaximum)
    $value = [Math]::Min($max, [Math]::Max(0, [int]$script:ProgressValue))
    $innerW = [Math]::Max(0, $progressTrack.ClientSize.Width)
    $fillW = [int][Math]::Floor($innerW * ($value / $max))
    $progressBar.SetBounds(0, 0, $fillW, [Math]::Max(1, $progressTrack.ClientSize.Height))
}

function Set-ControlBounds($control, $x, $y, $w, $h) {
    if (-not $control) { return }
    $control.SetBounds([int]$x, [int]$y, [int][Math]::Max(1, $w), [int][Math]::Max(1, $h))
}

function Resize-ListColumns($listView, [int[]]$widths, $fillIndex) {
    if (-not $listView -or $listView.Columns.Count -eq 0) { return }
    $available = [Math]::Max(260, $listView.ClientSize.Width - 24)
    $used = 0
    for ($i = 0; $i -lt $listView.Columns.Count; $i++) {
        if ($i -ne $fillIndex) {
            $width = if ($i -lt $widths.Count) { $widths[$i] } else { 90 }
            $listView.Columns[$i].Width = $width
            $used += $width
        }
    }
    if ($fillIndex -ge 0 -and $fillIndex -lt $listView.Columns.Count) {
        $minFill = if ($fillIndex -lt $widths.Count) { $widths[$fillIndex] } else { 140 }
        $listView.Columns[$fillIndex].Width = [Math]::Max($minFill, $available - $used)
    }
}

function Apply-ResponsiveLayout {
    if (-not $form -or -not $tabs -or -not $activityPanel -or -not $contentSplit) { return }

    $margin = 14
    $gap = 14
    $clientW = [Math]::Max($form.MinimumSize.Width - 16, $form.ClientSize.Width)
    $clientH = [Math]::Max($form.MinimumSize.Height - 39, $form.ClientSize.Height)
    $contentW = [Math]::Max(860, $clientW - ($margin * 2))

    Set-ControlBounds $header $margin 12 $contentW 64
    Set-ControlBounds $statusPill ($contentW - 152) 14 110 36
    Set-ControlBounds $buttonStrip ($contentW - 530) 22 370 34
    Set-ControlBounds $heroTitle 64 34 ([Math]::Max(200, $contentW - 600)) 20
    Set-ControlBounds $heroSubtitle 0 0 0 0

    $cardY = 96
    $cardW = [Math]::Floor(($contentW - ($gap * 4)) / 5)
    for ($i = 0; $i -lt $metricCards.Count; $i++) {
        $cardX = $margin + (($cardW + $gap) * $i)
        Set-ControlBounds $metricCards[$i] $cardX $cardY $cardW 68
        foreach ($child in $metricCards[$i].Controls) {
            if ($child.Tag -ne 'accent' -and $child.Location.X -ge 14) {
                $child.Width = [Math]::Max(60, $cardW - 28)
            }
        }
    }

    $tabsY = 178
    $splitH = [Math]::Max(380, $clientH - $tabsY - $margin)
    Set-ControlBounds $contentSplit $margin $tabsY $contentW $splitH
    if (-not $script:ActivityLayoutInitialized -and $contentSplit.Height -gt 360) {
        $contentSplit.SplitterDistance = [Math]::Max($contentSplit.Panel1MinSize, $contentSplit.Height - 140)
        $script:ActivityLayoutInitialized = $true
    } elseif ($contentSplit.SplitterDistance -gt ($contentSplit.Height - $contentSplit.Panel2MinSize)) {
        $contentSplit.SplitterDistance = $contentSplit.Height - $contentSplit.Panel2MinSize
    }

    Set-ControlBounds $tabs 0 0 $contentSplit.Panel1.ClientSize.Width $contentSplit.Panel1.ClientSize.Height
    Set-ControlBounds $activityPanel 0 0 $contentSplit.Panel2.ClientSize.Width $contentSplit.Panel2.ClientSize.Height
    $activityW = [Math]::Max(400, $activityPanel.ClientSize.Width)
    $activityH = [Math]::Max(100, $activityPanel.ClientSize.Height)
    Set-ControlBounds $activityTitle 14 8 80 20
    Set-ControlBounds $progressLabel 100 8 ([Math]::Max(180, $activityW - 460)) 20
    Set-ControlBounds $progressTrack ([Math]::Max(340, $activityW - 320)) 10 300 16
    Resize-ProgressFill
    Set-ControlBounds $activityBox 14 36 ([Math]::Max(400, $activityW - 28)) ([Math]::Max(48, $activityH - 50))

    $pageW = [Math]::Max(640, $overviewTab.ClientSize.Width)
    $pageH = [Math]::Max(280, $overviewTab.ClientSize.Height)
    Set-ControlBounds $overviewInfo 14 14 ($pageW - 28) 150
    Set-ControlBounds $serviceValue 120 48 ($pageW - 168) 20
    Set-ControlBounds $interactiveValue 120 72 ($pageW - 168) 20
    Set-ControlBounds $remoteValue 120 96 ($pageW - 168) 20
    Set-ControlBounds $proxyValue 120 120 ($pageW - 168) 20
    Set-ControlBounds $overviewButtons 14 176 ($pageW - 28) 36
    Set-ControlBounds $overviewMeta 14 226 ($pageW - 28) ([Math]::Max(100, $pageH - 240))
    Set-ControlBounds $lastTestValue 120 48 ($pageW - 168) 20
    Set-ControlBounds $lastRemoteValue 120 72 ($pageW - 168) 20

    foreach ($pair in @(
        @{ Tab = $siteTab; List = $siteList; Buttons = $siteButtons; Columns = [int[]]@(100, 180, 110, 70, 120, 70, 180); Fill = 6 },
        @{ Tab = $routeTab; List = $routeList; Buttons = $routeButtons; Columns = [int[]]@(200, 120, 220, 70); Fill = 2 }
    )) {
        $tw = [Math]::Max(640, $pair.Tab.ClientSize.Width)
        $th = [Math]::Max(260, $pair.Tab.ClientSize.Height)
        Set-ControlBounds $pair.List 12 12 ($tw - 24) ([Math]::Max(180, $th - 66))
        Set-ControlBounds $pair.Buttons 12 ($th - 42) ($tw - 24) 36
        Resize-ListColumns $pair.List $pair.Columns $pair.Fill
    }

    $logW = [Math]::Max(640, $logTab.ClientSize.Width)
    $logH = [Math]::Max(260, $logTab.ClientSize.Height)
    Set-ControlBounds $logInfoLabel 12 10 ($logW - 24) 20
    Set-ControlBounds $logCombo 12 34 ($logW - 24) 26
    Set-ControlBounds $logBox 12 66 ($logW - 24) ([Math]::Max(120, $logH - 118))
    Set-ControlBounds $logButtons 12 ($logH - 42) ($logW - 24) 36

    $toolW = [Math]::Max(640, $toolTab.ClientSize.Width)
    $toolH = [Math]::Max(260, $toolTab.ClientSize.Height)
    $toolTopH = [Math]::Max(160, $toolH - 100)
    $remoteW = [Math]::Floor(($toolW - 50) * 0.48)
    $boxW = $toolW - $remoteW - 50
    Set-ControlBounds $remoteList 14 16 $remoteW $toolTopH
    Set-ControlBounds $toolBox ($remoteW + 34) 16 $boxW $toolTopH
    Set-ControlBounds $toolButtons 14 ($toolTopH + 32) ($toolW - 28) 36
    Resize-ListColumns $remoteList ([int[]]@(220, 70, 100)) 0

    foreach ($tab in @($overviewTab, $siteTab, $routeTab, $logTab, $toolTab)) {
        if ($tab) { $tab.AutoScrollMinSize = New-Object Drawing.Size(640, 260) }
    }
}

$form.Add_Resize({ Apply-ResponsiveLayout })

$timer = New-Object Windows.Forms.Timer
$timer.Interval = 5000
$timer.Add_Tick({
    Refresh-Status
    Refresh-ToolBox
    if ($tabs.SelectedTab -eq $logTab) { Refresh-LogView $false }
})
$timer.Start()

$form.Add_FormClosed({
    Stop-LogWatcher
})

$pollTimer = New-Object Windows.Forms.Timer
$pollTimer.Interval = 500
$pollTimer.Add_Tick({
    Poll-Checks
})
$pollTimer.Start()

$logTimer = New-Object Windows.Forms.Timer
$logTimer.Interval = 1000
$logTimer.Add_Tick({ Poll-LogUpdate })
$logTimer.Start()

$form.Add_Shown({
    Apply-ResponsiveLayout
    if ($script:ConfigReady) {
        Refresh-SitesTable $false
        Refresh-RoutesTable
        Refresh-ToolBox
        Refresh-LogList $true
        Refresh-LogView $true
        Refresh-Status
    } else {
        Show-ImportPanel
    }
})

# ========== 导入配置面板（首次使用 / 重新导入）==========

$script:ImportSourceFiles = New-Object System.Collections.Generic.List[string]

function Add-ImportFiles($paths) {
    foreach ($p in $paths) {
        if (Test-Path $p -PathType Container) {
            Get-ChildItem -Path $p -Include '*.crt','*.key','*.ovpn','*.pem' -File -ErrorAction SilentlyContinue |
                ForEach-Object { if (-not $script:ImportSourceFiles.Contains($_.FullName)) { $script:ImportSourceFiles.Add($_.FullName) } }
        } elseif (Test-Path $p -PathType Leaf) {
            if (-not $script:ImportSourceFiles.Contains($p)) { $script:ImportSourceFiles.Add($p) }
        }
    }
    Refresh-ImportFileList
}

function Clear-ImportFiles {
    $script:ImportSourceFiles.Clear()
    Refresh-ImportFileList
    if ($importDetectLabel) { $importDetectLabel.Text = '' }
    if ($importUserBox) { $importUserBox.Text = '' }
}

function Refresh-ImportFileList {
    if (-not $importFileList) { return }
    $importFileList.Items.Clear()
    $hasCa = $false; $hasTa = $false; $hasUserCrt = $false; $hasUserKey = $false
    $detectedUser = ''

    foreach ($f in $script:ImportSourceFiles) {
        $name = Split-Path -Leaf $f
        $icon = ''
        $lc = $name.ToLower()
        if ($lc -eq 'ca.crt') { $icon = '✓'; $hasCa = $true }
        elseif ($lc -eq 'ta.key') { $icon = '✓'; $hasTa = $true }
        elseif ($lc.EndsWith('.crt')) {
            $icon = '✓'; $hasUserCrt = $true
            $det = [IO.Path]::GetFileNameWithoutExtension($name)
            if ($det -and $det -ne 'ca') { $detectedUser = $det }
        }
        elseif ($lc.EndsWith('.key') -and $lc -ne 'ta.key') {
            $icon = '✓'; $hasUserKey = $true
        }
        elseif ($lc.EndsWith('.ovpn')) { $icon = '✓' }
        [void]$importFileList.Items.Add("$icon  $name  ($f)")
    }

    if ($detectedUser) {
        if ($importDetectLabel) { $importDetectLabel.Text = "检测到用户名: $detectedUser"; $importDetectLabel.ForeColor = $Colors.Green }
        if ($importUserBox -and [string]::IsNullOrWhiteSpace($importUserBox.Text)) { $importUserBox.Text = $detectedUser }
    }
    $found = @($hasCa, $hasTa, $hasUserCrt, $hasUserKey | Where-Object { $_ }).Count
    if ($importStatus) { $importStatus.Text = "已选择 $($importFileList.Items.Count) 个文件 (必要文件: $found/4)"; $importStatus.ForeColor = if ($found -eq 4) { $Colors.Green } else { $Colors.Muted } }
    $importFileList.Refresh()
}

function Do-ImportConfig {
    $username = if ($importUserBox) { $importUserBox.Text.Trim() } else { '' }
    $password = if ($importPassBox) { $importPassBox.Text } else { '' }
    if (-not $username) { if ($importStatus) { $importStatus.Text = '请输入用户名'; $importStatus.ForeColor = $Colors.Red }; return }

    if ($importStatus) { $importStatus.Text = '正在导入配置...'; $importStatus.ForeColor = $Colors.Ink }
    if ($importBtn) { $importBtn.Enabled = $false; $importBtn.Text = '导入中...' }

    try {
        $configAutoDir = 'C:\Program Files\OpenVPN\config-auto'
        New-Item -ItemType Directory -Force -Path $configAutoDir | Out-Null

        $fileMap = @{}
        foreach ($f in $script:ImportSourceFiles) {
            $name = Split-Path -Leaf $f
            $lc = $name.ToLower()
            if ($lc -eq 'ca.crt') { $fileMap['ca.crt'] = $f }
            elseif ($lc -eq 'ta.key') { $fileMap['ta.key'] = $f }
            elseif ($lc.EndsWith('.crt') -and $lc -ne 'ca.crt') { $fileMap['user.crt'] = $f }
            elseif ($lc.EndsWith('.key') -and $lc -ne 'ta.key') { $fileMap['user.key'] = $f }
        }

        $missing = @()
        foreach ($k in @('ca.crt','ta.key','user.crt','user.key')) {
            if (-not $fileMap.ContainsKey($k)) { $missing += $k }
        }
        if ($missing.Count -gt 0) {
            if ($importStatus) { $importStatus.Text = "缺少文件: $($missing -join ', ')"; $importStatus.ForeColor = $Colors.Red }
            if ($importBtn) { $importBtn.Enabled = $true; $importBtn.Text = '开始导入' }
            return
        }

        Copy-Item $fileMap['ca.crt'] (Join-Path $configAutoDir 'ca.crt') -Force
        Copy-Item $fileMap['ta.key'] (Join-Path $configAutoDir 'ta.key') -Force
        Copy-Item $fileMap['user.crt'] (Join-Path $configAutoDir "$username.crt") -Force
        Copy-Item $fileMap['user.key'] (Join-Path $configAutoDir "$username.key") -Force

        $remotes = @(
            @{ host = 'openv.fengkongcloud.cn'; port = 65001 },
            @{ host = '111.204.21.153'; port = 65001 }
        )
        $ovpnLines = @(
            'client','dev tun','proto tcp','resolv-retry infinite','nobind'
        )
        foreach ($r in $remotes) { $ovpnLines += "remote $($r.host) $($r.port)" }
        $ovpnLines += @(
            'comp-lzo no','allow-compression asym',
            'ca ca.crt',"cert $username.crt","key $username.key",
            'tls-auth ta.key 1','keepalive 10 120','persist-key','persist-tun',
            'verb 5','cipher AES-256-CBC','data-ciphers AES-256-CBC',
            'data-ciphers-fallback AES-256-CBC','route-method exe','route-delay 2',
            "auth-user-pass $username.auth"
        )
        Set-Content -Path (Join-Path $configAutoDir "$username.ovpn") -Value ($ovpnLines -join [Environment]::NewLine) -Encoding ASCII

        if ($password) {
            "$username`n$password" | Set-Content -Path (Join-Path $configAutoDir "$username.auth") -Encoding ASCII
        }

        $config = [pscustomobject]@{
            version = '1.0'
            username = $username
            openvpn = [pscustomobject]@{
                install_path = 'C:\Program Files\OpenVPN'
                config_auto_dir = $configAutoDir
                template_ovpn = 'config\.ovpn'
                service_name = 'OpenVPNService'
                interactive_service_name = 'OpenVPNServiceInteractive'
                remotes = @($remotes)
                log_dirs = @('C:\ProgramData\OpenVPN\Log','{userprofile}\OpenVPN\log','C:\Program Files\OpenVPN\log','C:\Program Files\OpenVPN\logs')
            }
            company = [pscustomobject]@{ sites_file = 'company-vpn-sites.json' }
            route_cleanup = @()
        }
        $config | ConvertTo-Json -Depth 6 | Set-Content -Path $script:UserConfigPath -Encoding UTF8

        $ovpnSvc = Get-Service OpenVPNService -ErrorAction SilentlyContinue
        if ($ovpnSvc) {
            Set-Service OpenVPNService -StartupType Automatic -ErrorAction SilentlyContinue
            try { Stop-Service OpenVPNServiceInteractive -Force -ErrorAction SilentlyContinue } catch {}
            Restart-Service OpenVPNService -Force -ErrorAction SilentlyContinue
        }

        if (Reload-Config) {
            if ($ovpnSvc) {
                if ($importStatus) { $importStatus.Text = '配置导入成功！正在加载主界面...'; $importStatus.ForeColor = $Colors.Green }
            } else {
                if ($importStatus) { $importStatus.Text = '配置文件已保存。请先安装 数美VPN（运行 Setup.bat 或手动安装）'; $importStatus.ForeColor = $Colors.Amber }
            }
            Start-Sleep -Seconds 1
            if ($ovpnSvc) { Hide-ImportPanel }
            Refresh-SitesTable $false
            Refresh-RoutesTable
            Refresh-ToolBox
            Refresh-LogList $true
            Refresh-LogView $true
            Refresh-Status
        }
    } catch {
        if ($importStatus) { $importStatus.Text = "导入失败: $_"; $importStatus.ForeColor = $Colors.Red }
        if ($importBtn) { $importBtn.Enabled = $true; $importBtn.Text = '开始导入' }
    }
}

function Show-ImportPanel {
    if (-not $importPanel) { return }
    $header.Visible = $false
    foreach ($card in $metricCards) { $card.Visible = $false }
    $contentSplit.Visible = $false
    $importPanel.Visible = $true
    $importPanel.BringToFront()
    $form.AutoScroll = $false
    $importPanel.Size = New-Object Drawing.Size($form.ClientSize.Width, $form.ClientSize.Height)
    if ($importBtn) { $importBtn.Enabled = $true; $importBtn.Text = '开始导入' }
    if ($importStatus) { $importStatus.Text = '请选择公司邮件中收到的 数美VPN 配置文件（ca.crt、ta.key、.crt、.key），支持多选文件或整个文件夹' }
}

function Hide-ImportPanel {
    if (-not $importPanel) { return }
    $importPanel.Visible = $false
    $header.Visible = $true
    foreach ($card in $metricCards) { $card.Visible = $true }
    $contentSplit.Visible = $true
    $form.AutoScroll = $true
    Apply-ResponsiveLayout
}

$importPanel = New-Object Windows.Forms.Panel
$importPanel.Location = New-Object Drawing.Point(0, 0)
$importPanel.Size = New-Object Drawing.Size(920, 650)
$importPanel.BackColor = $Colors.Bg
$importPanel.Visible = $false
$form.Controls.Add($importPanel)

$importTitle = New-Label 'ShumeiVPN - 导入配置' 40 30 500 36 20 $true $Colors.Ink
$importPanel.Controls.Add($importTitle)
$importSubtitle = New-Label '请导入公司邮件中收到的 数美VPN 配置文件，支持多选文件或选中整个文件夹。' 40 70 700 24 10 $false $Colors.Muted
$importPanel.Controls.Add($importSubtitle)

$importFileList = New-Object Windows.Forms.ListBox
$importFileList.Location = New-Object Drawing.Point(40, 110)
$importFileList.Size = New-Object Drawing.Size(740, 160)
$importFileList.Font = New-Object Drawing.Font('Consolas', 9.5)
$importFileList.BackColor = [Drawing.Color]::White
$importFileList.BorderStyle = 'FixedSingle'
$importFileList.HorizontalScrollbar = $true
$importPanel.Controls.Add($importFileList)

$importBtnAddFiles = New-PrimaryButton '添加文件...' 110 {
    $dialog = New-Object Windows.Forms.OpenFileDialog
    $dialog.Title = '选择 数美VPN 配置文件'
    $dialog.Filter = '数美VPN 配置文件 (*.crt;*.key;*.ovpn;*.pem)|*.crt;*.key;*.ovpn;*.pem|所有文件 (*.*)|*.*'
    $dialog.Multiselect = $true
    if ($dialog.ShowDialog() -eq 'OK') { Add-ImportFiles $dialog.FileNames }
}
$importBtnAddFiles.Location = New-Object Drawing.Point(40, 280)
$importPanel.Controls.Add($importBtnAddFiles)

$importBtnAddFolder = New-SecondaryButton '添加文件夹...' 120 {
    $dialog = New-Object Windows.Forms.FolderBrowserDialog
    $dialog.Description = '选择包含 数美VPN 配置文件的文件夹'
    if ($dialog.ShowDialog() -eq 'OK') { Add-ImportFiles @($dialog.SelectedPath) }
}
$importBtnAddFolder.Location = New-Object Drawing.Point(160, 280)
$importPanel.Controls.Add($importBtnAddFolder)

$importBtnClear = New-SecondaryButton '清除' 70 { Clear-ImportFiles }
$importBtnClear.Location = New-Object Drawing.Point(290, 280)
$importPanel.Controls.Add($importBtnClear)

$importDetectLabel = New-Label '' 40 330 700 22 10 $true $Colors.Green
$importPanel.Controls.Add($importDetectLabel)

$importPanel.Controls.Add((New-Label '用户名' 40 370 60 22 10 $true $Colors.Muted))
$importUserBox = New-Object Windows.Forms.TextBox
$importUserBox.Location = New-Object Drawing.Point(110, 366)
$importUserBox.Size = New-Object Drawing.Size(220, 30)
$importUserBox.Font = New-Font 11 $false
$importPanel.Controls.Add($importUserBox)

$importPanel.Controls.Add((New-Label '密码 (选填)' 370 370 80 22 10 $true $Colors.Muted))
$importPassBox = New-Object Windows.Forms.TextBox
$importPassBox.Location = New-Object Drawing.Point(460, 366)
$importPassBox.Size = New-Object Drawing.Size(200, 30)
$importPassBox.Font = New-Font 11 $false
$importPassBox.UseSystemPasswordChar = $true
$importPanel.Controls.Add($importPassBox)

$importShowPass = New-Object Windows.Forms.CheckBox
$importShowPass.Text = '显示'
$importShowPass.Location = New-Object Drawing.Point(665, 368)
$importShowPass.Size = New-Object Drawing.Size(55, 24)
$importShowPass.BackColor = [Drawing.Color]::Transparent
$importShowPass.Add_CheckedChanged({ $importPassBox.UseSystemPasswordChar = -not $importShowPass.Checked })
$importPanel.Controls.Add($importShowPass)

$importStatus = New-Label '请选择公司邮件中收到的 数美VPN 配置文件（ca.crt、ta.key、.crt、.key），支持多选文件或整个文件夹' 40 420 740 40 9 $false $Colors.Muted
$importPanel.Controls.Add($importStatus)

$importBtn = New-PrimaryButton '开始导入' 130 { Do-ImportConfig }
$importBtn.Location = New-Object Drawing.Point(40, 470)
$importPanel.Controls.Add($importBtn)

[void]$form.ShowDialog()







