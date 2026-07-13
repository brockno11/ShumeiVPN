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

$script:SingleInstanceMutexName = 'Global\ShumeiVPN.Desktop.SingleInstance.v1'
$script:ActivationEventName = 'Global\ShumeiVPN.Desktop.Activate.v1'
$createdNewInstance = $false
$script:SingleInstanceMutex = [Threading.Mutex]::new($true, $script:SingleInstanceMutexName, [ref]$createdNewInstance)
if (-not $createdNewInstance) {
    try {
        $existingActivationEvent = [Threading.EventWaitHandle]::OpenExisting($script:ActivationEventName)
        [void]$existingActivationEvent.Set()
        $existingActivationEvent.Dispose()
    } catch {}
    $script:SingleInstanceMutex.Dispose()
    exit
}
$script:ActivationEvent = [Threading.EventWaitHandle]::new($false, [Threading.EventResetMode]::AutoReset, $script:ActivationEventName)

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[Windows.Forms.Application]::EnableVisualStyles()

$script:AppRoot = Split-Path -Parent $PSCommandPath
$script:UserConfigPath = Join-Path $script:AppRoot 'shumei-config.json'
$script:ConfigReady = $false
$script:PrivateOpenVpnExe = Join-Path $script:AppRoot 'runtime\openvpn\2.7.5\bin\openvpn.exe'
$script:PrivateEngineMode = Test-Path -LiteralPath $script:PrivateOpenVpnExe
$script:PrivateDataRoot = Join-Path $env:ProgramData 'ShumeiVPN'
$script:PrivateProfileDir = Join-Path $script:PrivateDataRoot 'profiles'
$script:PrivateLogDir = Join-Path $script:PrivateDataRoot 'logs'
$script:PrivateRunDir = Join-Path $script:PrivateDataRoot 'run'
$script:PrivatePidPath = Join-Path $script:PrivateRunDir 'openvpn.pid'
$script:ProfileStorePath = Join-Path $script:PrivateDataRoot 'profiles.json'
$script:SettingsRoot = Join-Path $env:LOCALAPPDATA 'ShumeiVPN'
$script:SettingsPath = Join-Path $script:SettingsRoot 'settings.json'

function Load-AppSettings {
    $settings = [ordered]@{
        minimize_to_tray = $true
        close_to_tray = $true
        start_minimized = $false
        auto_connect = $false
        start_with_windows = $false
        show_notifications = $true
        active_profile_id = ''
    }
    if (Test-Path -LiteralPath $script:SettingsPath) {
        try {
            $saved = Get-Content -Raw -Encoding UTF8 -LiteralPath $script:SettingsPath | ConvertFrom-Json
            foreach ($name in @($settings.Keys)) {
                if ($saved.PSObject.Properties.Name -contains $name) { $settings[$name] = $saved.$name }
            }
        } catch {}
    }
    return [pscustomobject]$settings
}

function Save-AppSettings {
    New-Item -ItemType Directory -Path $script:SettingsRoot -Force | Out-Null
    $script:AppSettings | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $script:SettingsPath -Encoding UTF8
}

function Load-ProfileStore {
    if (-not (Test-Path -LiteralPath $script:ProfileStorePath)) { return @() }
    try {
        $data = Get-Content -Raw -Encoding UTF8 -LiteralPath $script:ProfileStorePath | ConvertFrom-Json
        if ($data.PSObject.Properties.Name -contains 'profiles') { return @($data.profiles) }
        return @($data)
    } catch { return @() }
}

function Save-ProfileStore {
    New-Item -ItemType Directory -Path $script:PrivateDataRoot -Force | Out-Null
    [pscustomobject]@{ version='2.0'; profiles=@($script:Profiles) } |
        ConvertTo-Json -Depth 8 |
        Set-Content -LiteralPath $script:ProfileStorePath -Encoding UTF8
}

function Get-ProfileById($id) {
    if (-not $id) { return $null }
    return ($script:Profiles | Where-Object { $_.id -eq $id } | Select-Object -First 1)
}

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
    $script:Profiles = @(Load-ProfileStore)
    $profile = Get-ProfileById $script:AppSettings.active_profile_id
    if (-not $profile -and $script:Profiles.Count -gt 0) {
        $profile = $script:Profiles[0]
        $script:AppSettings.active_profile_id = [string]$profile.id
        Save-AppSettings
    }
    $script:UserConfig = $cfg
    $script:ActiveProfile = $profile
    $script:UserName = if ($profile) { [string]$profile.username } else { [string]$cfg.username }
    $script:ServiceName = if ($cfg.openvpn.service_name) { $cfg.openvpn.service_name } else { 'ShumeiVPN.Service' }
    $script:InteractiveServiceName = if ($cfg.openvpn.interactive_service_name) { $cfg.openvpn.interactive_service_name } else { '' }
    $script:ConfigReady = $true
    $script:ConfigPath = Build-OvpnPath
    $script:LogCandidates = Build-LogCandidates
    return $true
}

function Save-ActiveProfileCompatibilityConfig {
    if (-not $script:ActiveProfile -or -not $script:UserConfig) { return }
    $script:UserConfig.username = [string]$script:ActiveProfile.username
    $script:UserConfig.openvpn.config_auto_dir = Split-Path -Parent ([string]$script:ActiveProfile.config_path)
    $remotes = @()
    if (Test-Path -LiteralPath $script:ActiveProfile.config_path) {
        foreach ($line in Get-Content -LiteralPath $script:ActiveProfile.config_path) {
            if ($line -match '^\s*remote\s+(\S+)\s+(\d+)') { $remotes += [pscustomobject]@{ host=$matches[1]; port=[int]$matches[2] } }
        }
    }
    $script:UserConfig.openvpn.remotes = @($remotes)
    $script:UserConfig | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $script:UserConfigPath -Encoding UTF8
}

function Switch-VpnProfile($profileId) {
    $profile = Get-ProfileById $profileId
    if (-not $profile) { throw '没有找到所选VPN配置。' }
    if ($script:ActiveProfile -and $script:ActiveProfile.id -eq $profile.id) { return }
    if ($script:PrivateEngineMode) { Stop-PrivateEngine }
    $script:AppSettings.active_profile_id = [string]$profile.id
    Save-AppSettings
    if (-not (Reload-Config)) { throw '加载VPN配置失败。' }
    Save-ActiveProfileCompatibilityConfig
    $script:ConnectionState = 'Idle'
    $script:LastConnectionError = ''
    $script:LastEngineEventKey = ''
    $script:CurrentLogPath = $null
    $script:LogLastPosition = 0
    Add-Activity "已切换VPN配置：$($profile.name)（$($profile.username)）。"
    Refresh-ProfileControls
    Refresh-ToolBox
    Refresh-LogView $true
    Refresh-Status
}

function Remove-VpnProfile($profileId) {
    $profile = Get-ProfileById $profileId
    if (-not $profile) { return }
    if ($script:Profiles.Count -le 1) { throw '至少需要保留一个VPN配置。' }
    if ($script:ActiveProfile -and $script:ActiveProfile.id -eq $profile.id) { Stop-PrivateEngine }
    $profileDir = Split-Path -Parent ([string]$profile.config_path)
    $privateRoot = [IO.Path]::GetFullPath($script:PrivateProfileDir).TrimEnd('\') + '\'
    $profileFull = [IO.Path]::GetFullPath($profileDir).TrimEnd('\') + '\'
    $script:Profiles = @($script:Profiles | Where-Object { $_.id -ne $profileId })
    if ($profileFull.StartsWith($privateRoot, [StringComparison]::OrdinalIgnoreCase) -and (Test-Path -LiteralPath $profileDir)) {
        Remove-Item -LiteralPath $profileDir -Recurse -Force
    }
    Save-ProfileStore
    if ($script:AppSettings.active_profile_id -eq $profileId) {
        $script:AppSettings.active_profile_id = [string]$script:Profiles[0].id
    }
    Save-AppSettings
    Reload-Config | Out-Null
    Save-ActiveProfileCompatibilityConfig
    Refresh-ProfileControls
    Refresh-Status
}

function Expand-ConfigPath($pattern) {
    if (-not $script:ConfigReady) { return $pattern }
    return $pattern.Replace('{username}', $script:UserName).Replace('{userprofile}', $env:USERPROFILE).Replace('{programdata}', $env:ProgramData).Replace('{approot}', $script:AppRoot)
}

function Build-OvpnPath {
    if ($script:ActiveProfile -and $script:ActiveProfile.config_path) {
        return [string]$script:ActiveProfile.config_path
    }
    if ($script:ConfigReady -and $script:UserConfig.openvpn.config_auto_dir) {
        return Join-Path (Expand-ConfigPath $script:UserConfig.openvpn.config_auto_dir) "$($script:UserName).ovpn"
    }
    return Join-Path $script:PrivateProfileDir 'unknown.ovpn'
}

function Build-AuthPath {
    if ($script:ActiveProfile -and $script:ActiveProfile.auth_path) {
        return [string]$script:ActiveProfile.auth_path
    }
    if ($script:ConfigReady -and $script:UserConfig.openvpn.config_auto_dir) {
        return Join-Path (Expand-ConfigPath $script:UserConfig.openvpn.config_auto_dir) "$($script:UserName).auth"
    }
    return Join-Path $script:PrivateProfileDir 'unknown.auth'
}

function Build-LogCandidates {
    $candidates = New-Object System.Collections.Generic.List[string]
    $candidates.Add((Join-Path $script:PrivateLogDir "$($script:UserName).log"))
    $cfgDirs = if ($script:ConfigReady) { $script:UserConfig.openvpn.log_dirs } else { $null }
    if ($cfgDirs) {
        foreach ($dir in $cfgDirs) {
            $expanded = Expand-ConfigPath $dir
            $candidates.Add((Join-Path $expanded "$($script:UserName).log"))
        }
    } else {
        $candidates.Add((Join-Path $script:PrivateLogDir 'unknown.log'))
    }
    return $candidates.ToArray()
}

function Set-DefaultConfigVars {
    $script:UserConfig = $null
    $script:UserName = ''
    $script:ServiceName = 'ShumeiVPN.Service'
    $script:InteractiveServiceName = ''
    $script:ConfigPath = ''
    $script:LogCandidates = @()
    $script:ConfigReady = $false
    $script:ActiveProfile = $null
}

$script:AppSettings = Load-AppSettings
$script:Profiles = @(Load-ProfileStore)
$legacyConfig = Load-ShumeiConfig
if ($legacyConfig -and $script:Profiles.Count -eq 0) {
    $legacyDir = [string]$legacyConfig.openvpn.config_auto_dir
    if ($legacyDir) {
        $legacyDir = $legacyDir.Replace('{programdata}', $env:ProgramData).Replace('{approot}', $script:AppRoot).Replace('{userprofile}', $env:USERPROFILE).Replace('{username}', [string]$legacyConfig.username)
        $legacyId = "legacy-$($legacyConfig.username)"
        $script:Profiles = @([pscustomobject]@{
            id = $legacyId
            name = "$($legacyConfig.username) · 默认配置"
            username = [string]$legacyConfig.username
            config_path = Join-Path $legacyDir "$($legacyConfig.username).ovpn"
            auth_path = Join-Path $legacyDir "$($legacyConfig.username).auth"
            created_at = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
            source = '旧版配置迁移'
        })
        $script:AppSettings.active_profile_id = $legacyId
        Save-ProfileStore
        Save-AppSettings
    }
}
Set-DefaultConfigVars
if (-not (Reload-Config)) { Set-DefaultConfigVars }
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
$script:ConnectionState = 'Idle'
$script:LastEngineEventKey = ''
$script:LastConnectionError = ''
$script:ConnectionAttemptAt = $null
$script:LastReportedVpnIp = ''

$Colors = @{
    Bg = [Drawing.Color]::FromArgb(244, 247, 251)
    Card = [Drawing.Color]::White
    CardBorder = [Drawing.Color]::FromArgb(218, 226, 236)
    Ink = [Drawing.Color]::FromArgb(15, 23, 42)
    Muted = [Drawing.Color]::FromArgb(100, 116, 139)
    Line = [Drawing.Color]::FromArgb(226, 232, 240)
    Blue = [Drawing.Color]::FromArgb(28, 95, 205)
    BlueHover = [Drawing.Color]::FromArgb(20, 78, 178)
    Green = [Drawing.Color]::FromArgb(20, 145, 85)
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
    $panel.Tag = [pscustomobject]@{ BorderColor = $Colors.CardBorder }
    $panel.Add_Paint({
        param($sender, $eventArgs)
        $border = $Colors.CardBorder
        if ($this.Tag -and $this.Tag.PSObject.Properties.Name -contains 'BorderColor') { $border = $this.Tag.BorderColor }
        $rect = New-Object Drawing.Rectangle(0, 0, [Math]::Max(0, $this.ClientSize.Width - 1), [Math]::Max(0, $this.ClientSize.Height - 1))
        $pen = New-Object Drawing.Pen($border)
        try { $eventArgs.Graphics.DrawRectangle($pen, $rect) } finally { $pen.Dispose() }
    })
    return $panel
}

function New-Button($text, $w, $handler, $primary = $false) {
    $button = New-Object Windows.Forms.Button
    $button.Text = $text
    $button.Size = New-Object Drawing.Size($w, 34)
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
        if (-not $this.Enabled) { return }
        $this.BackColor = $this.Tag.Hover
        if (-not $this.Tag.IsPrimary) { $this.FlatAppearance.BorderColor = $Colors.Blue }
    })
    $button.Add_MouseLeave({
        if (-not $this.Enabled) { return }
        $this.BackColor = $this.Tag.Normal
        $this.FlatAppearance.BorderColor = $this.Tag.Border
    })
    $button.Add_EnabledChanged({
        if ($this.Enabled) {
            $this.BackColor = $this.Tag.Normal
            $this.ForeColor = if ($this.Tag.IsPrimary) { [Drawing.Color]::White } else { $Colors.Ink }
            $this.FlatAppearance.BorderColor = $this.Tag.Border
            $this.Cursor = [Windows.Forms.Cursors]::Hand
        } else {
            $this.BackColor = [Drawing.Color]::FromArgb(241, 245, 249)
            $this.ForeColor = $Colors.Muted
            $this.FlatAppearance.BorderColor = $Colors.Line
            $this.Cursor = [Windows.Forms.Cursors]::Default
        }
    })
    $button.Add_Click($handler)
    return $button
}

function Get-DisplayTimestamp {
    return (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')
}

function Add-Activity($message) {
    $line = "[{0}] {1}" -f (Get-DisplayTimestamp), $message
    if ($activityBox) {
        $activityBox.AppendText($line + [Environment]::NewLine)
        $activityBox.SelectionStart = $activityBox.TextLength
        $activityBox.ScrollToCaret()
    }
}

function Show-TrayNotification($title, $message, $icon = 'Info') {
    if ($script:TrayIcon -and $script:AppSettings.show_notifications) {
        try { $script:TrayIcon.ShowBalloonTip(2500, $title, $message, $icon) } catch {}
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
    return Get-ActiveLogPath
}

function Get-ActiveLogPath {
    $name = if ($script:ActiveProfile -and $script:ActiveProfile.id -and $script:ActiveProfile.id -notlike 'legacy-*') { [string]$script:ActiveProfile.id } elseif ($script:UserName) { $script:UserName } else { 'session' }
    $name = $name -replace '[^a-zA-Z0-9._-]', '_'
    return Join-Path $script:PrivateLogDir "$name.log"
}

function Get-OpenVpnLogFiles {
    $path = Get-ActiveLogPath
    if ($path -and (Test-Path -LiteralPath $path)) { return @(Get-Item -LiteralPath $path) }
    return @()
}

function Get-LogInfoText($logPath) {
    if (-not $logPath) { return '当前会话日志路径尚未生成' }
    if (-not (Test-Path -LiteralPath $logPath)) { return "等待当前会话产生日志 · $logPath" }
    $item = Get-Item -LiteralPath $logPath
    $age = (Get-Date) - $item.LastWriteTime
    $state = if ($age.TotalSeconds -le 10) { '实时写入中' } elseif ($age.TotalMinutes -le 2) { '等待新事件' } else { '当前会话暂无更新' }
    "{0} · 最后写入 {1} · {2:N1} KB · {3}" -f $item.FullName, $item.LastWriteTime.ToString('yyyy-MM-dd HH:mm:ss'), ($item.Length / 1KB), $state
}

function Get-SelectedLogPath {
    return Get-ActiveLogPath
}

function Get-LogTail {
    $logPath = Get-SelectedLogPath
    if (-not $logPath -or -not (Test-Path -LiteralPath $logPath)) { return '等待当前 VPN 会话产生实时日志...' }
    $tail = Get-Content -LiteralPath $logPath -Tail 400 -ErrorAction SilentlyContinue
    return ($tail -join [Environment]::NewLine)
}

function Refresh-LogList($selectLatest = $false) {
    $logPath = Get-ActiveLogPath
    if ($logInfoLabel) { $logInfoLabel.Text = Get-LogInfoText $logPath }
}

function Refresh-LogView($force = $false) {
    $logPath = Get-SelectedLogPath
    if ($logInfoLabel) { $logInfoLabel.Text = Get-LogInfoText $logPath }
    if ($logLiveStateLabel) {
        $logLiveStateLabel.Text = if ($logPath -and (Test-Path -LiteralPath $logPath)) { '● 实时' } else { '○ 等待会话' }
        $logLiveStateLabel.ForeColor = if ($logPath -and (Test-Path -LiteralPath $logPath)) { $Colors.Green } else { $Colors.Amber }
    }
    if (-not $logPath -or -not (Test-Path -LiteralPath $logPath)) {
        $script:CurrentLogPath = $logPath
        $script:CurrentLogStamp = $null
        $script:LogLastPosition = 0
        if ($force -or -not $logBox.Text) { $logBox.Text = "等待当前 VPN 会话产生实时日志...`r`n`r`n$logPath" }
        return
    }

    $item = Get-Item -LiteralPath $logPath
    $stamp = "{0}|{1}|{2}" -f $item.FullName, $item.LastWriteTimeUtc.Ticks, $item.Length
    if ($force -or $script:CurrentLogPath -ne $item.FullName) {
        $script:CurrentLogPath = $item.FullName
        $script:CurrentLogStamp = $stamp
        $tail = Get-Content -LiteralPath $item.FullName -Tail 400 -ErrorAction SilentlyContinue
        $logBox.Text = ($tail -join [Environment]::NewLine)
        $script:LogLastPosition = $item.Length
        $logBox.SelectionStart = $logBox.TextLength
        $logBox.ScrollToCaret()
    } else {
        $script:CurrentLogStamp = $stamp
    }
}

function Start-LogWatcher {
    $logPath = Get-SelectedLogPath
    Stop-LogWatcher
    if (-not $logPath) { return }
    $script:LogLastPosition = if (Test-Path -LiteralPath $logPath) { (Get-Item -LiteralPath $logPath).Length } else { 0 }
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
    if (-not $logPath -or -not (Test-Path -LiteralPath $logPath)) {
        if ($logInfoLabel) { $logInfoLabel.Text = Get-LogInfoText $logPath }
        return
    }
    if (-not $logBox) { return }

    try {
        $fs = [System.IO.File]::Open($logPath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
        if ($fs.Length -lt $script:LogLastPosition) {
            $script:LogLastPosition = 0
            $logBox.Clear()
        }
        if ($fs.Length -gt $script:LogLastPosition) {
            $endPosition = $fs.Length
            $fs.Seek($script:LogLastPosition, [System.IO.SeekOrigin]::Begin) | Out-Null
            $reader = New-Object System.IO.StreamReader($fs)
            $newContent = $reader.ReadToEnd()
            $script:LogLastPosition = $endPosition
            $reader.Close()
            $fs = $null
            if ($newContent) {
                if ($logBox.TextLength -gt 200000) {
                    $logBox.Text = $logBox.Text.Substring($logBox.TextLength - 150000)
                }
                $logBox.AppendText($newContent)
                $logBox.SelectionStart = $logBox.TextLength
                $logBox.ScrollToCaret()
            }
        }
        if ($fs) { $fs.Close() }
        if ($logInfoLabel) { $logInfoLabel.Text = Get-LogInfoText $logPath }
        if ($logLiveStateLabel) { $logLiveStateLabel.Text = '● 实时'; $logLiveStateLabel.ForeColor = $Colors.Green }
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

function Get-PrivateEngineProcess {
    if (-not (Test-Path -LiteralPath $script:PrivatePidPath)) { return $null }
    try {
        $pidValue = [int](Get-Content -LiteralPath $script:PrivatePidPath -ErrorAction Stop | Select-Object -First 1)
        $process = Get-Process -Id $pidValue -ErrorAction Stop
        if ($process.ProcessName -ne 'openvpn') { return $null }
        try {
            if ($process.Path -and -not $process.Path.Equals($script:PrivateOpenVpnExe, [StringComparison]::OrdinalIgnoreCase)) { return $null }
        } catch {}
        return $process
    } catch {
        return $null
    }
}

function Stop-PrivateEngine {
    $process = Get-PrivateEngineProcess
    if ($process) {
        Stop-Process -Id $process.Id -Force -ErrorAction SilentlyContinue
        try { $process.WaitForExit(5000) | Out-Null } catch {}
    }
    Remove-Item -LiteralPath $script:PrivatePidPath -Force -ErrorAction SilentlyContinue
}

function Stop-ConflictingOpenVpnServices {
    foreach ($name in @('OpenVPNService', 'OpenVPNServiceLegacy', 'OpenVPNServiceInteractive')) {
        $service = Get-Service -Name $name -ErrorAction SilentlyContinue
        if ($service -and $service.Status -ne 'Stopped') {
            Add-Activity "正在停止可能占用 VPN 网卡的服务：$name"
            Stop-Service -Name $name -Force -ErrorAction SilentlyContinue
            try { $service.WaitForStatus('Stopped', [TimeSpan]::FromSeconds(8)) } catch {}
        }
    }
}

function Test-LastSessionTapFailure($logPath) {
    if (-not $logPath -or -not (Test-Path -LiteralPath $logPath)) { return $false }
    return [bool](Select-String -LiteralPath $logPath -Pattern 'CreateFile failed on tap-windows6 device|All TAP-Windows adapters on this system are currently in use' -Quiet -ErrorAction SilentlyContinue)
}

function Reset-PrivateTapAdapter {
    $tap = Get-NetAdapter -IncludeHidden -ErrorAction SilentlyContinue |
        Where-Object { $_.InterfaceDescription -match '^TAP-Windows Adapter V9' } |
        Select-Object -First 1
    if (-not $tap) {
        throw '没有找到可用的 TAP-Windows 虚拟网卡，请在“工具”页面运行修复或重新安装数美VPN。'
    }
    Add-Activity "正在恢复 VPN 虚拟网卡：$($tap.Name)"
    Disable-NetAdapter -Name $tap.Name -Confirm:$false -ErrorAction SilentlyContinue
    Start-Sleep -Milliseconds 700
    Enable-NetAdapter -Name $tap.Name -Confirm:$false -ErrorAction Stop
    Start-Sleep -Milliseconds 700
    Add-Activity 'VPN 虚拟网卡已重新启用，准备再次连接。'
}

function Get-CurrentConnectionLogEvent {
    $logPath = Get-ActiveLogPath
    if (-not (Test-Path -LiteralPath $logPath)) { return $null }
    $lines = @(Get-Content -LiteralPath $logPath -Tail 160 -ErrorAction SilentlyContinue)
    $fatalLine = $null
    for ($i = $lines.Count - 1; $i -ge 0; $i--) {
        $line = [string]$lines[$i]
        if ($line -match 'Initialization Sequence Completed') {
            return [pscustomobject]@{ Key=$line; State='Connected'; Message='VPN连接成功，初始化已完成。' }
        }
        if ($line -match 'CreateFile failed on tap-windows6 device|All TAP-Windows adapters on this system are currently in use') {
            return [pscustomobject]@{ Key=$line; State='Failed'; Message='连接失败：VPN虚拟网卡不可用或被占用。重新连接时将自动恢复网卡。' }
        }
        if ($line -match 'AUTH_FAILED') {
            return [pscustomobject]@{ Key=$line; State='Failed'; Message='连接失败：服务器拒绝了用户名或密码，请重新导入认证信息。' }
        }
        if ($line -match 'Cannot load certificate|Cannot load private key|private key password verification failed') {
            return [pscustomobject]@{ Key=$line; State='Failed'; Message='连接失败：证书或私钥无法读取，请重新导入配置文件。' }
        }
        if ($line -match 'TLS Error|TLS key negotiation failed|TLS handshake failed') {
            return [pscustomobject]@{ Key=$line; State='Failed'; Message='连接失败：TLS握手异常，请检查网络、证书和服务器地址。' }
        }
        if ($line -match 'Exiting due to fatal error') {
            $fatalLine = $line
            continue
        }
        if (-not $fatalLine -and $line -match 'TCP connection established|TLS: Initial packet') {
            return [pscustomobject]@{ Key=$line; State='Connecting'; Message='已连接VPN服务器，正在进行身份验证和获取路由。' }
        }
    }
    if ($fatalLine) {
        return [pscustomobject]@{ Key=$fatalLine; State='Failed'; Message='连接失败：OpenVPN引擎遇到严重错误，请查看当前会话日志。' }
    }
    return $null
}

function Update-ConnectionActivityState($engineRunning, $vpnIp) {
    $event = Get-CurrentConnectionLogEvent
    if ($event -and $event.Key -ne $script:LastEngineEventKey) {
        $script:LastEngineEventKey = $event.Key
        if ($event.State -eq 'Failed') {
            $script:ConnectionState = 'Failed'
            $script:LastConnectionError = $event.Message
            Add-Activity $event.Message
            Show-TrayNotification '数美VPN连接失败' $event.Message 'Error'
            Set-Progress 0 1 'VPN连接失败'
        } elseif ($event.State -eq 'Connecting' -and $script:ConnectionState -ne 'Connected') {
            $script:ConnectionState = 'Connecting'
            Add-Activity $event.Message
            Set-Progress 1 3 '正在验证VPN连接...'
        }
    }

    if ($engineRunning -and $vpnIp) {
        if ($script:ConnectionState -ne 'Connected' -or $script:LastReportedVpnIp -ne $vpnIp.IPAddress) {
            $script:ConnectionState = 'Connected'
            $script:LastConnectionError = ''
            $script:LastReportedVpnIp = $vpnIp.IPAddress
            Add-Activity "VPN连接成功，已分配地址 $($vpnIp.IPAddress)。"
            Show-TrayNotification '数美VPN已连接' "VPN地址：$($vpnIp.IPAddress)" 'Info'
            Set-Progress 1 1 'VPN连接成功'
        }
    } elseif ($script:ConnectionState -eq 'Connected') {
        $script:ConnectionState = 'Disconnected'
        $script:LastReportedVpnIp = ''
        Add-Activity 'VPN连接已断开。'
        Show-TrayNotification '数美VPN已断开' '当前VPN连接已经断开。' 'Warning'
        Set-Progress 0 1 'VPN已断开'
    } elseif ($script:ConnectionState -eq 'Connecting' -and $script:ConnectionAttemptAt) {
        $elapsed = (Get-Date) - $script:ConnectionAttemptAt
        if (-not $engineRunning -and $elapsed.TotalSeconds -ge 5) {
            $script:ConnectionState = 'Failed'
            $script:LastConnectionError = '连接失败：VPN引擎已经停止，请查看当前会话日志。'
            Add-Activity $script:LastConnectionError
            Show-TrayNotification '数美VPN连接失败' $script:LastConnectionError 'Error'
            Set-Progress 0 1 'VPN连接失败'
        } elseif ($engineRunning -and $elapsed.TotalSeconds -ge 45) {
            $script:ConnectionState = 'Failed'
            $script:LastConnectionError = '连接超时：服务器尚未分配VPN地址，请检查网络或当前会话日志。'
            Add-Activity $script:LastConnectionError
            Show-TrayNotification '数美VPN连接超时' $script:LastConnectionError 'Warning'
            Set-Progress 0 1 'VPN连接超时'
        }
    }
}

function Start-PrivateEngine {
    param([switch]$Restart)
    if (-not $script:PrivateEngineMode) { throw '数美VPN 私有 OpenVPN 引擎不存在。' }
    if (-not $script:ConfigReady -or -not (Test-Path -LiteralPath $script:ConfigPath)) { throw '请先导入 VPN 配置。' }
    $logPath = Get-ActiveLogPath
    $tapRecoveryNeeded = Test-LastSessionTapFailure $logPath
    if ($Restart) { Stop-PrivateEngine }
    $existing = Get-PrivateEngineProcess
    if ($existing -and $tapRecoveryNeeded -and -not (Get-VpnIPv4)) {
        Add-Activity '检测到上次连接因虚拟网卡失败，正在结束残留引擎。'
        Stop-PrivateEngine
        $existing = $null
    }
    if ($existing) { return $existing }

    Stop-ConflictingOpenVpnServices
    if ($tapRecoveryNeeded) { Reset-PrivateTapAdapter }
    New-Item -ItemType Directory -Path $script:PrivateLogDir, $script:PrivateRunDir -Force | Out-Null
    Set-Content -LiteralPath $logPath -Value '' -Encoding UTF8
    $script:ConnectionState = 'Connecting'
    $script:LastEngineEventKey = ''
    $script:LastConnectionError = ''
    $script:ConnectionAttemptAt = Get-Date
    $script:CurrentLogStamp = $null
    $script:LogLastPosition = 0
    if ($logBox) { $logBox.Text = "[$(Get-DisplayTimestamp)] 新的 VPN 会话正在启动，等待实时日志..." }
    $configDir = Split-Path -Parent $script:ConfigPath
    $arguments = "--cd `"$configDir`" --config `"$($script:ConfigPath)`" --log-append `"$logPath`" --writepid `"$($script:PrivatePidPath)`" --auth-nocache"
    $process = Start-Process -FilePath $script:PrivateOpenVpnExe -ArgumentList $arguments -WorkingDirectory $configDir -WindowStyle Hidden -PassThru
    Set-Content -LiteralPath $script:PrivatePidPath -Value $process.Id -Encoding ASCII
    return $process
}

function Invoke-ServiceAction($action) {
    if ($script:PrivateEngineMode) {
        try {
            $process = Start-PrivateEngine -Restart:($action -eq 'restart')
            Remove-AdminWlanOverride
            Add-Activity "数美VPN 私有引擎已启动，PID $($process.Id)。"
        } catch {
            Add-Activity "启动失败：$($_.Exception.Message)"
            [Windows.Forms.MessageBox]::Show($_.Exception.Message, '数美VPN', 'OK', 'Error') | Out-Null
        }
        return
    }
    $routeCmds = ''
    $entries = $script:UserConfig.route_cleanup
    if ($entries -and $entries.Count -gt 0) {
        foreach ($entry in $entries) {
            $mask = if ($entry.mask) { $entry.mask } else { '255.255.255.255' }
            $routeCmds += "; route.exe delete $($entry.destination) mask $mask 2>`$null | Out-Null"
        }
    }
    $serviceNameEsc = $script:ServiceName.Replace("'", "''")
    $scriptText = if ($action -eq 'restart') {
        "Restart-Service -Name '$serviceNameEsc' -Force -ErrorAction SilentlyContinue$routeCmds"
    } else {
        "Set-Service -Name '$serviceNameEsc' -StartupType Automatic; Start-Service -Name '$serviceNameEsc' -ErrorAction SilentlyContinue$routeCmds"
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
    $overrideEntries = @($override -split ';' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    $hasWildcard = @($overrideEntries | Where-Object { $_ -ieq '*.ishumei.com' }).Count -gt 0
    $hasRoot = @($overrideEntries | Where-Object { $_ -ieq 'ishumei.com' }).Count -gt 0
    $hasIshumei = $hasWildcard -and $hasRoot
    $summary = if ($enabled) { "已开启: $server" } else { '未开启' }
    $missing = @()
    if (-not $hasWildcard) { $missing += '*.ishumei.com' }
    if (-not $hasRoot) { $missing += 'ishumei.com' }
    $detail = if (-not $enabled) {
        '系统代理未开启，无需设置旁路'
    } elseif ($hasIshumei) {
        'ishumei 域名已在代理旁路'
    } else {
        "缺少代理旁路：$($missing -join '、')"
    }
    return [pscustomobject]@{
        Summary = $summary
        Detail = $detail
        Healthy = (-not $enabled) -or $hasIshumei
        Enabled = $enabled
        MissingEntries = @($missing)
    }
}

function Repair-IshumeiProxyBypass {
    param([switch]$Silent)
    $regPath = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings'
    $reg = Get-ItemProperty $regPath -ErrorAction Stop
    if ([int]$reg.ProxyEnable -ne 1) {
        if (-not $Silent) {
            [Windows.Forms.MessageBox]::Show('系统代理当前未开启，不需要设置 ishumei 旁路。', '数美VPN', 'OK', 'Information') | Out-Null
        }
        return $false
    }

    $entries = New-Object System.Collections.Generic.List[string]
    foreach ($entry in @([string]$reg.ProxyOverride -split ';')) {
        $trimmed = $entry.Trim()
        if ($trimmed -and -not $entries.Contains($trimmed)) { [void]$entries.Add($trimmed) }
    }
    foreach ($required in @('*.ishumei.com', 'ishumei.com')) {
        if (-not @($entries | Where-Object { $_ -ieq $required })) { [void]$entries.Add($required) }
    }
    Set-ItemProperty -Path $regPath -Name ProxyOverride -Value ($entries -join ';') -Type String -ErrorAction Stop

    if (-not ('ShumeiVPN.InternetSettings' -as [type])) {
        Add-Type @'
using System.Runtime.InteropServices;
namespace ShumeiVPN {
    public static class InternetSettings {
        [DllImport("wininet.dll", SetLastError = true)]
        public static extern bool InternetSetOption(System.IntPtr hInternet, int option, System.IntPtr buffer, int bufferLength);
    }
}
'@
    }
    [void][ShumeiVPN.InternetSettings]::InternetSetOption([IntPtr]::Zero, 39, [IntPtr]::Zero, 0)
    [void][ShumeiVPN.InternetSettings]::InternetSetOption([IntPtr]::Zero, 37, [IntPtr]::Zero, 0)
    Add-Activity '已补全系统代理旁路：*.ishumei.com、ishumei.com。'
    if (-not $Silent) {
        [Windows.Forms.MessageBox]::Show('代理旁路已修复。公司 ishumei 域名将绕过本机代理。', '数美VPN', 'OK', 'Information') | Out-Null
    }
    return $true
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
        CheckedAt = if ($runHttp) { Get-DisplayTimestamp } else { '尚未检测' }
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
    $rowIndex = 0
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
        if (($rowIndex % 2) -eq 1) { $item.BackColor = [Drawing.Color]::FromArgb(248, 250, 252) }
        [void]$listView.Items.Add($item)
        $rowIndex += 1
    }
    $listView.EndUpdate()
}

function Refresh-RoutesTable {
    $routes = @(Get-VpnRoutes)
    $routeList.BeginUpdate()
    $routeList.Items.Clear()
    $rowIndex = 0
    foreach ($route in $routes) {
        $item = New-Object Windows.Forms.ListViewItem -ArgumentList $route.DestinationPrefix
        [void]$item.SubItems.Add($route.NextHop)
        [void]$item.SubItems.Add($route.InterfaceAlias)
        [void]$item.SubItems.Add([string]$route.RouteMetric)
        if (($rowIndex % 2) -eq 1) { $item.BackColor = [Drawing.Color]::FromArgb(248, 250, 252) }
        [void]$routeList.Items.Add($item)
        $rowIndex += 1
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
        $script:LastSiteTest = "{0} · {1}/{2} 可达" -f (Get-DisplayTimestamp), $ok, $script:Sites.Count
    }
    Fill-ListView $siteList $rows @('CheckedAt', 'Name', 'Host', 'IP', 'Via', 'Http', 'Result', 'Note')
}

function Refresh-Status {
    $script:Sites = @(Load-Sites)
    $svc = Get-Service $script:ServiceName -ErrorAction SilentlyContinue
    $interactive = Get-Service $script:InteractiveServiceName -ErrorAction SilentlyContinue
    $privateProcess = if ($script:PrivateEngineMode) { Get-PrivateEngineProcess } else { $null }
    $engineRunning = if ($script:PrivateEngineMode) { $null -ne $privateProcess } else { $svc -and $svc.Status -eq 'Running' }
    $ip = Get-VpnIPv4
    $routes = @(Get-VpnRoutes)
    $proxy = Get-ProxyInfo
    $remotes = Get-RemoteSummary
    Update-ConnectionActivityState $engineRunning $ip

    $serviceText = if ($script:PrivateEngineMode) { if ($privateProcess) { "数美私有引擎 / PID $($privateProcess.Id)" } else { '数美私有引擎 / 已停止' } } elseif ($svc) { "{0} / {1}" -f (Convert-ServiceStatus $svc.Status), (Convert-StartType $svc.StartType) } else { '未安装' }
    $profileDisplay = if ($script:ActiveProfile) { [string]$script:ActiveProfile.name } else { '默认配置' }
    $interactiveText = if ($script:PrivateEngineMode) { "由数美VPN 管理 / 当前配置：$profileDisplay" } elseif ($interactive) { "{0} / {1}" -f (Convert-ServiceStatus $interactive.Status), (Convert-StartType $interactive.StartType) } else { '未安装' }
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

    if ($engineRunning -and $ip) {
        $statusPill.BackColor = $Colors.GreenBg
        $statusText.Text = '已连接'
        $statusText.ForeColor = $Colors.Green
        $heroTitle.Text = '公司内网已挂载'
        $heroSubtitle.Text = "$profileDisplay · VPN IP $($ip.IPAddress) · $($routes.Count) 条路由"
    } elseif ($script:ConnectionState -eq 'Failed') {
        $statusPill.BackColor = $Colors.RedBg
        $statusText.Text = '连接失败'
        $statusText.ForeColor = $Colors.Red
        $heroTitle.Text = 'VPN连接失败'
        $heroSubtitle.Text = $script:LastConnectionError
    } elseif ($engineRunning) {
        $statusPill.BackColor = $Colors.AmberBg
        $statusText.Text = '正在连接'
        $statusText.ForeColor = $Colors.Amber
        $heroTitle.Text = '正在等待 VPN 地址'
        $heroSubtitle.Text = "$profileDisplay · 正在等待分配 10.8.x.x 地址"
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
    $script:Sites = @(Load-Sites)
    if ($script:Sites.Count -eq 0) {
        Add-Activity '没有可检测的公司网站，请检查检测清单。'
        Set-Progress 0 1 '没有可检测的网站'
        return
    }
    $script:SiteCheckRunning = $true
    foreach ($button in @($siteCheckButton, $siteCheckButton2)) {
        if ($button) {
            $button.Enabled = $false
            $button.Text = '检测中...'
        }
    }

    $siteList.BeginUpdate()
    $siteList.Items.Clear()
    foreach ($site in $script:Sites) {
        $uri = [Uri]$site.Url
        $item = New-Object Windows.Forms.ListViewItem -ArgumentList (Get-DisplayTimestamp)
        [void]$item.SubItems.Add($site.Name)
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
    [pscustomobject]@{ Kind='SiteDone'; CheckedAt=(Get-Date -Format 'yyyy-MM-dd HH:mm:ss'); Name=[string]`$site.name; Url=[string]`$site.url; Host=`$uri.Host; IP=`$ip; Via=`$via; Http=`$httpCode; Result=`$result; Note=`$note }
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
    $endpoints = @(Get-RemoteEndpoints)
    if ($endpoints.Count -eq 0) {
        Add-Activity '没有找到 VPN remote 入口，请检查配置文件。'
        Set-Progress 0 1 '没有可检测的 VPN 入口'
        return
    }
    $script:RemoteCheckRunning = $true
    foreach ($button in @($remoteCheckButton, $remoteCheckButton2)) {
        if ($button) {
            $button.Enabled = $false
            $button.Text = '检测中...'
        }
    }
    $remoteList.BeginUpdate()
    $remoteList.Items.Clear()
    $script:RemoteOkCount = 0
    $script:RemoteTotalCount = $endpoints.Count
    foreach ($endpoint in $endpoints) {
        $item = New-Object Windows.Forms.ListViewItem -ArgumentList (Get-DisplayTimestamp)
        [void]$item.SubItems.Add($endpoint.Host)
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
    $privateProcess = if ($script:PrivateEngineMode) { Get-PrivateEngineProcess } else { $null }
    $engineStatus = if ($script:PrivateEngineMode) { if ($privateProcess) { "Private OpenVPN PID $($privateProcess.Id)" } else { 'Private OpenVPN stopped' } } else { "$($svc.Status) / $($svc.StartType)" }
    $lines.Add("Engine: $engineStatus")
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
            if ($item.SubItems[1].Text -eq $data.Name -and $item.SubItems[2].Text -eq $data.Host) {
                $item.Text = if ($data.CheckedAt) { [string]$data.CheckedAt } else { Get-DisplayTimestamp }
                $item.SubItems[3].Text = [string]$data.IP
                $item.SubItems[4].Text = [string]$data.Via
                $item.SubItems[5].Text = [string]$data.Http
                $item.SubItems[6].Text = [string]$data.Result
                $item.SubItems[7].Text = [string]$data.Note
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
        $script:LastSiteTest = "{0} · {1}/{2} 可达" -f (Get-DisplayTimestamp), $ok, $total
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
            if ($item.SubItems[1].Text -eq $data.Host -and $item.SubItems[2].Text -eq [string]$data.Port) {
                $item.Text = Get-DisplayTimestamp
                $item.SubItems[3].Text = if ($data.Ok) { '可连接' } else { '失败/超时' }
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
            if ($item.SubItems[3].Text -eq '可连接') { $ok += 1 }
        }
        $total = $remoteList.Items.Count
        $script:RemoteOkCount = $ok
        $script:RemoteTotalCount = $total
        $script:LastRemoteTest = "{0} · {1}/{2} 可连接" -f (Get-DisplayTimestamp), $ok, $total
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
$form.Text = '数美VPN'
$form.Size = New-Object Drawing.Size(1180, 820)
$form.MinimumSize = New-Object Drawing.Size(980, 680)
$form.StartPosition = 'CenterScreen'
$form.Font = New-Font 9 $false
$form.BackColor = $Colors.Bg
$form.AutoScroll = $false
if (Test-Path $script:IconPath) { $form.Icon = New-Object Drawing.Icon($script:IconPath) }

$script:AllowExit = $false
$script:TrayHintShown = $false
$script:TrayIcon = New-Object Windows.Forms.NotifyIcon
$script:TrayIcon.Text = '数美VPN'
$script:TrayIcon.Visible = $true
if (Test-Path $script:IconPath) { $script:TrayIcon.Icon = New-Object Drawing.Icon($script:IconPath) }
$trayMenu = New-Object Windows.Forms.ContextMenuStrip
$trayShow = $trayMenu.Items.Add('显示数美VPN')
$trayConnect = $trayMenu.Items.Add('启动 / 重新连接')
$trayDisconnect = $trayMenu.Items.Add('断开VPN')
[void]$trayMenu.Items.Add((New-Object Windows.Forms.ToolStripSeparator))
$trayExit = $trayMenu.Items.Add('退出数美VPN')
$script:TrayIcon.ContextMenuStrip = $trayMenu

function Show-MainWindow {
    $form.Show()
    $form.WindowState = 'Normal'
    $form.ShowInTaskbar = $true
    $form.TopMost = $true
    $form.Activate()
    $form.BringToFront()
    $form.TopMost = $false
}

function Hide-MainWindow {
    $form.Hide()
    $form.ShowInTaskbar = $false
    if (-not $script:TrayHintShown -and $script:AppSettings.show_notifications) {
        $script:TrayIcon.ShowBalloonTip(1800, '数美VPN正在后台运行', '可通过任务栏通知区域图标重新打开。', 'Info')
        $script:TrayHintShown = $true
    }
}

function Minimize-MainWindow {
    if ([bool]$script:AppSettings.minimize_to_tray) {
        $form.Show()
        $form.ShowInTaskbar = $true
        $form.WindowState = 'Minimized'
    } else {
        Hide-MainWindow
    }
}

function Show-CloseChoiceDialog {
    $dialog = New-Object Windows.Forms.Form
    $dialog.Text = '关闭数美VPN'
    $dialog.Size = New-Object Drawing.Size(510, 242)
    $dialog.FormBorderStyle = 'FixedDialog'
    $dialog.StartPosition = 'CenterParent'
    $dialog.MaximizeBox = $false
    $dialog.MinimizeBox = $false
    $dialog.ShowInTaskbar = $false
    $dialog.BackColor = [Drawing.Color]::White
    $dialog.Font = New-Font 9 $false
    if (Test-Path $script:IconPath) { $dialog.Icon = New-Object Drawing.Icon($script:IconPath) }

    $title = New-Label '您希望数美VPN接下来怎么运行？' 24 22 450 28 13 $true $Colors.Ink
    $note = New-Label '最小化到任务栏会保留数美VPN图标和当前连接；退出将断开 VPN 并关闭程序。' 24 58 450 42 9 $false $Colors.Muted
    $dialog.Controls.Add($title)
    $dialog.Controls.Add($note)

    $backgroundButton = New-Object Windows.Forms.Button
    $backgroundButton.Text = '最小化到任务栏'
    $backgroundButton.Location = New-Object Drawing.Point(24, 128)
    $backgroundButton.Size = New-Object Drawing.Size(140, 38)
    $backgroundButton.BackColor = $Colors.Blue
    $backgroundButton.ForeColor = [Drawing.Color]::White
    $backgroundButton.FlatStyle = 'Flat'
    $backgroundButton.FlatAppearance.BorderSize = 0
    $backgroundButton.Add_Click({ $dialog.Tag = 'Background'; $dialog.DialogResult = 'OK'; $dialog.Close() })

    $exitButton = New-Object Windows.Forms.Button
    $exitButton.Text = '退出数美VPN'
    $exitButton.Location = New-Object Drawing.Point(180, 128)
    $exitButton.Size = New-Object Drawing.Size(132, 38)
    $exitButton.FlatStyle = 'Flat'
    $exitButton.FlatAppearance.BorderColor = $Colors.Border
    $exitButton.Add_Click({ $dialog.Tag = 'Exit'; $dialog.DialogResult = 'Yes'; $dialog.Close() })

    $cancelButton = New-Object Windows.Forms.Button
    $cancelButton.Text = '取消'
    $cancelButton.Location = New-Object Drawing.Point(328, 128)
    $cancelButton.Size = New-Object Drawing.Size(110, 38)
    $cancelButton.FlatStyle = 'Flat'
    $cancelButton.FlatAppearance.BorderColor = $Colors.Border
    $cancelButton.DialogResult = 'Cancel'

    $dialog.Controls.Add($backgroundButton)
    $dialog.Controls.Add($exitButton)
    $dialog.Controls.Add($cancelButton)
    $dialog.CancelButton = $cancelButton
    if ([bool]$script:AppSettings.close_to_tray) {
        $dialog.AcceptButton = $backgroundButton
        $dialog.Add_Shown({ $backgroundButton.Select() })
    } else {
        $dialog.AcceptButton = $exitButton
        $dialog.Add_Shown({ $exitButton.Select() })
    }
    [void]$dialog.ShowDialog($form)
    $choice = [string]$dialog.Tag
    $dialog.Dispose()
    return $choice
}

$trayShow.Add_Click({ Show-MainWindow })
$script:TrayIcon.Add_DoubleClick({ Show-MainWindow })
$trayConnect.Add_Click({ Invoke-ServiceAction 'restart'; Show-MainWindow })
$trayDisconnect.Add_Click({ if ($script:PrivateEngineMode) { Stop-PrivateEngine } else { Stop-Service $script:ServiceName -Force -ErrorAction SilentlyContinue }; Refresh-Status })
$trayExit.Add_Click({
    $script:AllowExit = $true
    if ($script:PrivateEngineMode) { Stop-PrivateEngine }
    $form.Close()
})

$header = New-Card 16 14 1132 82
$header.BackColor = [Drawing.Color]::White
$form.Controls.Add($header)

if (Test-Path $script:LogoPath) {
    $logo = New-Object Windows.Forms.PictureBox
    $logo.Image = [Drawing.Image]::FromFile($script:LogoPath)
    $logo.SizeMode = 'Zoom'
    $logo.Location = New-Object Drawing.Point(18, 18)
    $logo.Size = New-Object Drawing.Size(46, 46)
    $header.Controls.Add($logo)
}

$appName = New-Label '数美VPN' 78 15 130 28 16 $true $Colors.Ink
$header.Controls.Add($appName)
$engineBrand = New-Label '基于 OpenVPN Community 2.7.5 构建' 78 46 220 18 8 $false $Colors.Muted
$header.Controls.Add($engineBrand)
$heroTitle = New-Label '正在读取连接状态' 318 15 300 26 12 $true $Colors.Ink
$header.Controls.Add($heroTitle)
$heroSubtitle = New-Label '引擎、地址、路由和站点状态会自动刷新' 318 45 350 20 9 $false $Colors.Muted
$heroSubtitle.Visible = $true
$header.Controls.Add($heroSubtitle)

$statusPill = New-Object Windows.Forms.Panel
$statusPill.Location = New-Object Drawing.Point(1000, 14)
$statusPill.Size = New-Object Drawing.Size(112, 32)
$statusPill.BackColor = $Colors.AmberBg
$header.Controls.Add($statusPill)
$statusText = New-Label '加载中' 0 4 110 24 10 $true $Colors.Amber
$statusText.TextAlign = 'MiddleCenter'
$statusPill.Controls.Add($statusText)

$buttonStrip = New-Object Windows.Forms.FlowLayoutPanel
$buttonStrip.Location = New-Object Drawing.Point(700, 42)
$buttonStrip.Size = New-Object Drawing.Size(412, 36)
$buttonStrip.FlowDirection = 'RightToLeft'
$buttonStrip.WrapContents = $false
$header.Controls.Add($buttonStrip)

[void]$buttonStrip.Controls.Add((New-Button '刷新状态' 78 { Refresh-Status; Refresh-RoutesTable; Refresh-SitesTable $false }))
[void]$buttonStrip.Controls.Add((New-Button '断开' 66 { Add-Activity '正在断开当前 VPN 会话...'; if ($script:PrivateEngineMode) { Stop-PrivateEngine } else { Stop-Service $script:ServiceName -Force -ErrorAction SilentlyContinue }; Refresh-Status; Add-Activity 'VPN 会话已断开。' }))
[void]$buttonStrip.Controls.Add((New-Button '重新连接' 80 { Add-Activity '正在请求重新连接 VPN...'; Invoke-ServiceAction 'restart'; Set-Progress 0 1 '正在重新连接...'; Add-Activity '重新连接命令已发送。' }))
[void]$buttonStrip.Controls.Add((New-Button '启动连接' 92 { Add-Activity '正在启动 VPN 会话...'; Invoke-ServiceAction 'start'; Set-Progress 0 1 '正在启动 VPN...'; Add-Activity '启动连接命令已发送。' } $true))

$cardY = 112
$cardW = 214
$cardGap = 15
$metricCards = @()
for ($i = 0; $i -lt 5; $i++) {
    $card = New-Card (16 + ($cardW + $cardGap) * $i) $cardY $cardW 80
    $card.BackColor = [Drawing.Color]::White
    $card.Padding = New-Object Windows.Forms.Padding(0)
    $form.Controls.Add($card)
    $accent = New-Object Windows.Forms.Panel
    $accent.Name = 'accent'
    $accent.Size = New-Object Drawing.Size(4, 80)
    $accent.Location = New-Object Drawing.Point(0, 0)
    $accent.BackColor = $Colors.Line
    $card.Controls.Add($accent)
    $metricCards += $card
}

$metricCards[0].Controls.Add((New-Label 'VPN 地址' 16 12 170 18 8 $false $Colors.Muted))
$cardIpValue = New-Label '-' 16 38 180 28 15 $true $Colors.Ink
$metricCards[0].Controls.Add($cardIpValue)
$metricCards[0].Controls['accent'].BackColor = $Colors.Blue

$metricCards[1].Controls.Add((New-Label 'VPN 路由' 16 12 170 18 8 $false $Colors.Muted))
$cardRouteValue = New-Label '-' 16 38 180 28 16 $true $Colors.Blue
$metricCards[1].Controls.Add($cardRouteValue)

$metricCards[2].Controls.Add((New-Label '站点可达' 16 12 170 18 8 $false $Colors.Muted))
$cardSiteValue = New-Label '-/-' 16 38 180 28 16 $true $Colors.Green
$metricCards[2].Controls.Add($cardSiteValue)

$metricCards[3].Controls.Add((New-Label '代理旁路' 16 12 170 18 8 $false $Colors.Muted))
$cardProxyValue = New-Label '-' 16 38 180 28 14 $true $Colors.Ink
$metricCards[3].Controls.Add($cardProxyValue)

$metricCards[4].Controls.Add((New-Label 'VPN 入口' 16 12 170 18 8 $false $Colors.Muted))
$cardRemoteValue = New-Label '-' 16 38 180 28 10 $true $Colors.Ink
$metricCards[4].Controls.Add($cardRemoteValue)

$tabs = New-Object Windows.Forms.TabControl
$tabs.Location = New-Object Drawing.Point(16, 208)
$tabs.Size = New-Object Drawing.Size(1132, 452)
$tabs.Font = New-Font 9 $false
$tabs.SizeMode = 'Fixed'
$tabs.ItemSize = New-Object Drawing.Size(104, 32)
$tabs.Padding = New-Object Drawing.Point(18, 6)
$form.Controls.Add($tabs)

function Add-Tab($title) {
    $tab = New-Object Windows.Forms.TabPage
    $tab.Text = $title
    $tab.BackColor = [Drawing.Color]::White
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
    $lv.GridLines = $false
    $lv.HideSelection = $false
    $lv.Font = New-Font 9 $false
    $lv.BorderStyle = 'FixedSingle'
    $lv.HeaderStyle = 'Nonclickable'
    $lv.BackColor = [Drawing.Color]::White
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
$settingsTab = Add-Tab '设置'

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
$overviewMeta.Controls.Add((New-Label '检测历史 · 本次运行' 16 12 180 22 10 $true $Colors.Ink))
$overviewMeta.Controls.Add((New-Label '公司入口' 18 44 80 20 9 $true $Colors.Muted))
$lastTestValue = New-Label '-' 108 44 760 20 9 $false $Colors.Ink
$overviewMeta.Controls.Add($lastTestValue)
$overviewMeta.Controls.Add((New-Label 'VPN 入口' 18 68 80 20 9 $true $Colors.Muted))
$lastRemoteValue = New-Label '-' 108 68 760 20 9 $false $Colors.Ink
$overviewMeta.Controls.Add($lastRemoteValue)

$siteList = New-ListView 12 12 940 380 @(
    @('检测时间', 150), @('名称', 100), @('域名', 180), @('IP', 120), @('路由', 90), @('HTTP', 120), @('结果', 72), @('备注', 180)
)
$siteTab.Controls.Add($siteList)
$siteButtons = New-Object Windows.Forms.FlowLayoutPanel
$siteButtons.Location = New-Object Drawing.Point(14, 438)
$siteButtons.Size = New-Object Drawing.Size(940, 42)
$siteButtons.WrapContents = $false
$siteButtons.AutoScroll = $true
$siteTab.Controls.Add($siteButtons)
$siteCheckButton2 = New-Button '立即检测' 90 { Test-Sites } $true
[void]$siteButtons.Controls.Add($siteCheckButton2)
[void]$siteButtons.Controls.Add((New-Button '打开清单' 90 { if (Test-Path $script:SitesPath) { Start-Process notepad.exe $script:SitesPath } }))
[void]$siteButtons.Controls.Add((New-Button '刷新 DNS/路由' 120 { Refresh-SitesTable $false; Refresh-Status }))
$siteList.Add_DoubleClick({
    if ($siteList.SelectedItems.Count -gt 0) {
        $selectedHost = $siteList.SelectedItems[0].SubItems[2].Text
        $site = @(Load-Sites) | Where-Object { ([Uri]$_.Url).Host -eq $selectedHost } | Select-Object -First 1
        if ($site) { Start-Process $site.Url }
    }
})

$routeList = New-ListView 12 12 940 380 @(
    @('目标网段', 220), @('下一跳', 140), @('网卡', 260), @('Metric', 80)
)
$routeTab.Controls.Add($routeList)
$routeButtons = New-Object Windows.Forms.FlowLayoutPanel
$routeButtons.Location = New-Object Drawing.Point(14, 438)
$routeButtons.Size = New-Object Drawing.Size(940, 42)
$routeButtons.WrapContents = $false
$routeButtons.AutoScroll = $true
$routeTab.Controls.Add($routeButtons)
[void]$routeButtons.Controls.Add((New-Button '刷新路由' 90 { Refresh-RoutesTable; Refresh-Status } $true))
[void]$routeButtons.Controls.Add((New-Button '打开配置' 90 { if (Test-Path $script:ConfigPath) { Start-Process notepad.exe $script:ConfigPath } }))

$logHeaderCard = New-Card 12 12 940 62
$logTab.Controls.Add($logHeaderCard)
$logTitleLabel = New-Label '当前 VPN 会话 · 实时日志' 16 9 260 22 11 $true $Colors.Ink
$logHeaderCard.Controls.Add($logTitleLabel)
$logLiveStateLabel = New-Label '○ 等待会话' 770 9 150 22 9 $true $Colors.Amber
$logLiveStateLabel.TextAlign = 'MiddleRight'
$logHeaderCard.Controls.Add($logLiveStateLabel)
$logInfoLabel = New-Label '等待当前会话日志路径' 16 34 900 20 8 $false $Colors.Muted
$logHeaderCard.Controls.Add($logInfoLabel)
$logBox = New-Object Windows.Forms.TextBox
$logBox.Location = New-Object Drawing.Point(12, 84)
$logBox.Size = New-Object Drawing.Size(940, 342)
$logBox.Multiline = $true
$logBox.ReadOnly = $true
$logBox.ScrollBars = 'Both'
$logBox.WordWrap = $false
$logBox.Font = New-Object Drawing.Font('Consolas', 9)
$logBox.BackColor = [Drawing.Color]::FromArgb(15, 23, 42)
$logBox.ForeColor = [Drawing.Color]::FromArgb(226, 232, 240)
$logBox.BorderStyle = 'FixedSingle'
$logTab.Controls.Add($logBox)
$logButtons = New-Object Windows.Forms.FlowLayoutPanel
$logButtons.Location = New-Object Drawing.Point(14, 438)
$logButtons.Size = New-Object Drawing.Size(940, 42)
$logButtons.WrapContents = $false
$logButtons.AutoScroll = $true
$logTab.Controls.Add($logButtons)
[void]$logButtons.Controls.Add((New-Button '重新同步' 90 { Refresh-LogView $true; Start-LogWatcher } $true))
[void]$logButtons.Controls.Add((New-Button '清空显示' 90 { $logBox.Clear(); $script:LogLastPosition = if (Test-Path -LiteralPath (Get-ActiveLogPath)) { (Get-Item -LiteralPath (Get-ActiveLogPath)).Length } else { 0 } }))
[void]$logButtons.Controls.Add((New-Button '打开日志文件' 110 { $log = Get-SelectedLogPath; if ($log -and (Test-Path -LiteralPath $log)) { Start-Process notepad.exe $log } else { Add-Activity '当前 VPN 会话尚未生成日志文件。' } }))
[void]$logButtons.Controls.Add((New-Button '打开日志目录' 110 { $log = Get-SelectedLogPath; $dir = if ($log) { Split-Path -Parent $log } else { $script:PrivateLogDir }; if (Test-Path $dir) { Start-Process explorer.exe $dir } }))

$remoteList = New-ListView 18 20 520 250 @(
    @('检测时间', 150), @('Host', 220), @('Port', 72), @('TCP', 100)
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
$toolButtons.Size = New-Object Drawing.Size(940, 42)
$toolButtons.WrapContents = $false
$toolButtons.AutoScroll = $true
$toolTab.Controls.Add($toolButtons)
$remoteCheckButton = New-Button '检测入口 TCP' 112 { Test-Remotes } $true
[void]$toolButtons.Controls.Add($remoteCheckButton)
[void]$toolButtons.Controls.Add((New-Button '打开软件目录' 112 { Start-Process explorer.exe $script:AppRoot }))
[void]$toolButtons.Controls.Add((New-Button '运行自检' 90 { Start-Process powershell.exe "-NoProfile -ExecutionPolicy Bypass -File `"$script:AppRoot\ShumeiVPN-selfcheck.ps1`"" }))
[void]$toolButtons.Controls.Add((New-Button '修复 VPN 网卡' 116 {
    try {
        Add-Activity '开始修复 VPN 虚拟网卡...'
        Stop-PrivateEngine
        Stop-ConflictingOpenVpnServices
        Reset-PrivateTapAdapter
        $script:ConnectionState = 'Idle'
        $script:LastConnectionError = ''
        Add-Activity 'VPN虚拟网卡修复完成，请点击“启动连接”。'
        [Windows.Forms.MessageBox]::Show('VPN虚拟网卡已恢复，请重新连接。', '数美VPN', 'OK', 'Information') | Out-Null
        Refresh-Status
    } catch {
        Add-Activity "VPN网卡修复失败：$($_.Exception.Message)"
        [Windows.Forms.MessageBox]::Show($_.Exception.Message, '数美VPN', 'OK', 'Error') | Out-Null
    }
}))
[void]$toolButtons.Controls.Add((New-Button '修复代理旁路' 116 {
    try {
        [void](Repair-IshumeiProxyBypass)
        Refresh-ToolBox
        Refresh-Status
    } catch {
        Add-Activity "代理旁路修复失败：$($_.Exception.Message)"
        [Windows.Forms.MessageBox]::Show($_.Exception.Message, '数美VPN', 'OK', 'Error') | Out-Null
    }
}))
[void]$toolButtons.Controls.Add((New-Button '重新导入配置' 112 { Clear-ImportFiles; Show-ImportPanel }))
[void]$toolButtons.Controls.Add((New-Button '导出诊断' 90 { Export-DiagnosticReport }))

$settingsGeneralCard = New-Card 14 14 430 330
$settingsTab.Controls.Add($settingsGeneralCard)
$settingsGeneralCard.Controls.Add((New-Label '常规设置' 20 16 180 28 13 $true $Colors.Ink))
$settingsGeneralCard.Controls.Add((New-Label '窗口与启动行为' 20 48 220 20 9 $false $Colors.Muted))

function New-SettingCheckBox($text, $y) {
    $check = New-Object Windows.Forms.CheckBox
    $check.Text = $text
    $check.Location = New-Object Drawing.Point(22, $y)
    $check.Size = New-Object Drawing.Size(370, 28)
    $check.Font = New-Font 9 $false
    $check.BackColor = [Drawing.Color]::White
    return $check
}

$settingMinimizeTray = New-SettingCheckBox '最小化后在任务栏保留数美VPN图标' 82
$settingCloseTray = New-SettingCheckBox '关闭窗口时默认选择“最小化到任务栏”' 116
$settingStartMinimized = New-SettingCheckBox '启动数美VPN后自动最小化到任务栏' 150
$settingAutoConnect = New-SettingCheckBox '启动后自动连接当前VPN配置' 184
$settingStartWindows = New-SettingCheckBox '登录Windows后自动启动数美VPN' 218
$settingNotifications = New-SettingCheckBox '显示连接状态的系统通知' 252
foreach ($check in @($settingMinimizeTray,$settingCloseTray,$settingStartMinimized,$settingAutoConnect,$settingStartWindows,$settingNotifications)) { $settingsGeneralCard.Controls.Add($check) }
$settingsSaveButton = New-Button '保存设置' 100 {
    $script:AppSettings.minimize_to_tray = $settingMinimizeTray.Checked
    $script:AppSettings.close_to_tray = $settingCloseTray.Checked
    $script:AppSettings.start_minimized = $settingStartMinimized.Checked
    $script:AppSettings.auto_connect = $settingAutoConnect.Checked
    $script:AppSettings.start_with_windows = $settingStartWindows.Checked
    $script:AppSettings.show_notifications = $settingNotifications.Checked
    Save-AppSettings
    if ($settingStartWindows.Checked) {
        $startupExe = Join-Path $script:AppRoot 'ShumeiVPN.exe'
        & schtasks.exe /Create /TN 'ShumeiVPN' /SC ONLOGON /TR ('"' + $startupExe + '"') /RL HIGHEST /F 2>$null | Out-Null
    } else {
        & schtasks.exe /Delete /TN 'ShumeiVPN' /F 2>$null | Out-Null
    }
    Add-Activity '设置已保存。'
    if ($script:TrayIcon -and $script:AppSettings.show_notifications) { $script:TrayIcon.ShowBalloonTip(1500, '数美VPN', '设置已保存。', 'Info') }
} $true
$settingsSaveButton.Location = New-Object Drawing.Point(22, 288)
$settingsGeneralCard.Controls.Add($settingsSaveButton)

$settingsProfileCard = New-Card 462 14 490 330
$settingsTab.Controls.Add($settingsProfileCard)
$settingsProfileCard.Controls.Add((New-Label 'VPN配置档案' 20 16 220 28 13 $true $Colors.Ink))
$settingsProfileCard.Controls.Add((New-Label '一个用户可以保存多个配置，切换后再进行连接。' 20 48 430 20 9 $false $Colors.Muted))
$settingsProfileCombo = New-Object Windows.Forms.ComboBox
$settingsProfileCombo.Location = New-Object Drawing.Point(20, 82)
$settingsProfileCombo.Size = New-Object Drawing.Size(448, 30)
$settingsProfileCombo.DropDownStyle = 'DropDownList'
$settingsProfileCombo.Font = New-Font 10 $false
$settingsProfileCard.Controls.Add($settingsProfileCombo)
$settingsProfileInfo = New-Label '尚未导入配置' 20 124 448 48 9 $false $Colors.Muted
$settingsProfileCard.Controls.Add($settingsProfileInfo)
$profileButtonRow = New-Object Windows.Forms.FlowLayoutPanel
$profileButtonRow.Location = New-Object Drawing.Point(20, 184)
$profileButtonRow.Size = New-Object Drawing.Size(448, 40)
$profileButtonRow.WrapContents = $false
$settingsProfileCard.Controls.Add($profileButtonRow)
[void]$profileButtonRow.Controls.Add((New-Button '切换到此配置' 118 {
    if ($settingsProfileCombo.SelectedItem) { Switch-VpnProfile $settingsProfileCombo.SelectedItem.Id }
} $true))
[void]$profileButtonRow.Controls.Add((New-Button '导入新配置' 104 { Clear-ImportFiles; Show-ImportPanel }))
[void]$profileButtonRow.Controls.Add((New-Button '删除配置' 92 {
    if (-not $settingsProfileCombo.SelectedItem) { return }
    $selected = $settingsProfileCombo.SelectedItem
    if ([Windows.Forms.MessageBox]::Show(('确定删除配置 [{0}] 吗？' -f $selected.Name), '数美VPN', 'YesNo', 'Question') -eq 'Yes') {
        try { Remove-VpnProfile $selected.Id } catch { [Windows.Forms.MessageBox]::Show($_.Exception.Message, '数美VPN', 'OK', 'Warning') | Out-Null }
    }
}))
$settingsProfileCard.Controls.Add((New-Label '切换配置会自动断开当前连接，证书和认证文件分别存放，互不覆盖。' 20 242 448 42 9 $false $Colors.Muted))

function Refresh-ProfileControls {
    if (-not $settingsProfileCombo) { return }
    $settingsProfileCombo.Items.Clear()
    $selectedIndex = -1
    $index = 0
    foreach ($profile in @($script:Profiles)) {
        $item = [pscustomobject]@{
            Id = [string]$profile.id
            Name = [string]$profile.name
            Username = [string]$profile.username
            ConfigPath = [string]$profile.config_path
            Display = "$($profile.name)  ·  $($profile.username)"
        }
        [void]$settingsProfileCombo.Items.Add($item)
        if ($profile.id -eq $script:AppSettings.active_profile_id) { $selectedIndex = $index }
        $index += 1
    }
    $settingsProfileCombo.DisplayMember = 'Display'
    if ($settingsProfileCombo.Items.Count -gt 0) { $settingsProfileCombo.SelectedIndex = if ($selectedIndex -ge 0) { $selectedIndex } else { 0 } }
}

$settingsProfileCombo.Add_SelectedIndexChanged({
    $item = $settingsProfileCombo.SelectedItem
    if ($item) {
        $activeText = if ($item.Id -eq $script:AppSettings.active_profile_id) { '当前使用 · ' } else { '' }
        $settingsProfileInfo.Text = "$activeText$($item.Name)`r`n用户名：$($item.Username)  ·  $($item.ConfigPath)"
    }
})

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

$activityPanel = New-Card 16 676 1132 118
$form.Controls.Add($activityPanel)
$activityTitle = New-Label '实时活动' 14 8 80 20 9 $true $Colors.Ink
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
$activityBox.BackColor = [Drawing.Color]::White
$activityBox.BorderStyle = 'None'
$activityBox.Font = New-Object Drawing.Font('Consolas', 9)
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

    $margin = 16
    $gap = 15
    $clientW = [Math]::Max($form.MinimumSize.Width - 16, $form.ClientSize.Width)
    $clientH = [Math]::Max($form.MinimumSize.Height - 39, $form.ClientSize.Height)
    $contentW = [Math]::Max(860, $clientW - ($margin * 2))

    Set-ControlBounds $header $margin 14 $contentW 82
    Set-ControlBounds $statusPill ($contentW - 128) 8 112 30
    Set-ControlBounds $buttonStrip ($contentW - 430) 42 414 36
    Set-ControlBounds $heroTitle 318 15 ([Math]::Max(160, $contentW - 760)) 26
    Set-ControlBounds $heroSubtitle 318 45 ([Math]::Max(180, $contentW - 760)) 20

    $cardY = 112
    $cardW = [Math]::Floor(($contentW - ($gap * 4)) / 5)
    for ($i = 0; $i -lt $metricCards.Count; $i++) {
        $cardX = $margin + (($cardW + $gap) * $i)
        Set-ControlBounds $metricCards[$i] $cardX $cardY $cardW 80
        foreach ($child in $metricCards[$i].Controls) {
            if ($child.Tag -eq 'accent') { $child.Height = 80 }
            if ($child.Tag -ne 'accent' -and $child.Location.X -ge 14) {
                $child.Width = [Math]::Max(60, $cardW - 28)
            }
        }
    }

    $tabsY = 208
    $splitH = [Math]::Max(380, $clientH - $tabsY - $margin)
    Set-ControlBounds $contentSplit $margin $tabsY $contentW $splitH
    if (-not $script:ActivityLayoutInitialized -and $contentSplit.Height -gt 360) {
        $contentSplit.SplitterDistance = [Math]::Max($contentSplit.Panel1MinSize, $contentSplit.Height - 155)
        $script:ActivityLayoutInitialized = $true
    } elseif ($contentSplit.SplitterDistance -gt ($contentSplit.Height - $contentSplit.Panel2MinSize)) {
        $contentSplit.SplitterDistance = $contentSplit.Height - $contentSplit.Panel2MinSize
    }

    Set-ControlBounds $tabs 0 0 $contentSplit.Panel1.ClientSize.Width $contentSplit.Panel1.ClientSize.Height
    Set-ControlBounds $activityPanel 0 0 $contentSplit.Panel2.ClientSize.Width $contentSplit.Panel2.ClientSize.Height
    $activityW = [Math]::Max(400, $activityPanel.ClientSize.Width)
    $activityH = [Math]::Max(100, $activityPanel.ClientSize.Height)
    $trackW = [Math]::Min(300, [Math]::Max(120, $activityW - 300))
    $trackX = [Math]::Max(100, $activityW - $trackW - 14)
    Set-ControlBounds $activityTitle 14 8 80 20
    Set-ControlBounds $progressLabel 100 8 ([Math]::Max(120, $trackX - 112)) 20
    Set-ControlBounds $progressTrack $trackX 10 $trackW 16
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
        @{ Tab = $siteTab; List = $siteList; Buttons = $siteButtons; Columns = [int[]]@(145, 90, 160, 110, 80, 105, 70, 160); Fill = 7 },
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
    Set-ControlBounds $logHeaderCard 12 10 ($logW - 24) 62
    Set-ControlBounds $logTitleLabel 16 9 ([Math]::Max(180, $logW - 250)) 24
    Set-ControlBounds $logLiveStateLabel ([Math]::Max(190, $logW - 190)) 9 158 22
    Set-ControlBounds $logInfoLabel 16 34 ([Math]::Max(180, $logW - 48)) 20
    Set-ControlBounds $logBox 12 82 ($logW - 24) ([Math]::Max(120, $logH - 134))
    Set-ControlBounds $logButtons 12 ($logH - 42) ($logW - 24) 36

    $toolW = [Math]::Max(640, $toolTab.ClientSize.Width)
    $toolH = [Math]::Max(260, $toolTab.ClientSize.Height)
    $toolTopH = [Math]::Max(160, $toolH - 100)
    $remoteW = [Math]::Floor(($toolW - 50) * 0.48)
    $boxW = $toolW - $remoteW - 50
    Set-ControlBounds $remoteList 14 16 $remoteW $toolTopH
    Set-ControlBounds $toolBox ($remoteW + 34) 16 $boxW $toolTopH
    Set-ControlBounds $toolButtons 14 ($toolTopH + 32) ($toolW - 28) 36
    Resize-ListColumns $remoteList ([int[]]@(145, 200, 65, 90)) 1

    $settingsW = [Math]::Max(640, $settingsTab.ClientSize.Width)
    $settingsH = [Math]::Max(360, $settingsTab.ClientSize.Height)
    $settingsGap = 14
    $settingsLeftW = [Math]::Floor(($settingsW - 42) * 0.46)
    $settingsRightW = $settingsW - $settingsLeftW - 42
    Set-ControlBounds $settingsGeneralCard 14 14 $settingsLeftW ([Math]::Max(330, $settingsH - 28))
    Set-ControlBounds $settingsProfileCard ($settingsLeftW + 28) 14 $settingsRightW ([Math]::Max(330, $settingsH - 28))
    $settingsProfileCombo.Width = [Math]::Max(260, $settingsRightW - 40)
    $settingsProfileInfo.Width = [Math]::Max(260, $settingsRightW - 40)
    $profileButtonRow.Width = [Math]::Max(300, $settingsRightW - 40)

    foreach ($tab in @($overviewTab, $siteTab, $routeTab, $logTab, $toolTab, $settingsTab)) {
        if ($tab) { $tab.AutoScrollMinSize = New-Object Drawing.Size(640, 260) }
    }

    if ($importPanel -and $importPanel.Visible) { Apply-ImportLayout }
}

$form.Add_Resize({ Apply-ResponsiveLayout })
$form.Add_Resize({
    if ($form.WindowState -eq 'Minimized') {
        if ([bool]$script:AppSettings.minimize_to_tray) {
            $form.ShowInTaskbar = $true
        } else {
            $form.BeginInvoke([Action]{ Hide-MainWindow }) | Out-Null
        }
    }
})

$form.Add_FormClosing({
    param($sender, $eventArgs)
    if (-not $script:AllowExit -and $eventArgs.CloseReason -eq 'UserClosing') {
        $choice = Show-CloseChoiceDialog
        if ($choice -eq 'Background') {
            $eventArgs.Cancel = $true
            Minimize-MainWindow
        } elseif ($choice -eq 'Exit') {
            $script:AllowExit = $true
            if ($script:PrivateEngineMode) { Stop-PrivateEngine }
        } else {
            $eventArgs.Cancel = $true
        }
    }
})

$activationTimer = New-Object Windows.Forms.Timer
$activationTimer.Interval = 300
$activationTimer.Add_Tick({
    if ($script:ActivationEvent -and $script:ActivationEvent.WaitOne(0)) { Show-MainWindow }
})
$activationTimer.Start()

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
    if ($script:TrayIcon) { $script:TrayIcon.Visible = $false; $script:TrayIcon.Dispose() }
    if ($script:ActivationEvent) { $script:ActivationEvent.Dispose(); $script:ActivationEvent = $null }
    if ($script:SingleInstanceMutex) {
        try { $script:SingleInstanceMutex.ReleaseMutex() } catch {}
        $script:SingleInstanceMutex.Dispose()
        $script:SingleInstanceMutex = $null
    }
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
    $settingMinimizeTray.Checked = [bool]$script:AppSettings.minimize_to_tray
    $settingCloseTray.Checked = [bool]$script:AppSettings.close_to_tray
    $settingStartMinimized.Checked = [bool]$script:AppSettings.start_minimized
    $settingAutoConnect.Checked = [bool]$script:AppSettings.auto_connect
    $settingStartWindows.Checked = [bool]$script:AppSettings.start_with_windows
    $settingNotifications.Checked = [bool]$script:AppSettings.show_notifications
    Refresh-ProfileControls
    if ($script:ConfigReady) {
        Refresh-SitesTable $false
        Refresh-RoutesTable
        Refresh-ToolBox
        Refresh-LogList $true
        Refresh-LogView $true
        Refresh-Status
        $proxyAtStartup = Get-ProxyInfo
        if ($proxyAtStartup.Enabled -and -not $proxyAtStartup.Healthy) {
            try {
                [void](Repair-IshumeiProxyBypass -Silent)
                Add-Activity '检测到系统代理，已自动修复 ishumei 域名旁路。'
                Refresh-ToolBox
                Refresh-Status
            } catch {
                Add-Activity "自动修复代理旁路失败：$($_.Exception.Message)"
            }
        }
        if ($script:AppSettings.auto_connect -and -not (Get-VpnIPv4)) { Invoke-ServiceAction 'start' }
        if ($script:AppSettings.start_minimized) { $form.BeginInvoke([Action]{ Minimize-MainWindow }) | Out-Null }
    } else {
        Show-ImportPanel
    }
})

# ========== 导入配置面板（首次使用 / 重新导入）==========

$script:ImportSourceFiles = New-Object System.Collections.Generic.List[string]

function Add-ImportFiles($paths) {
    foreach ($p in $paths) {
        if (Test-Path $p -PathType Container) {
            $allowedExtensions = @('.crt','.key','.ovpn','.conf','.pem','.p12','.auth')
            Get-ChildItem -LiteralPath $p -File -Recurse -ErrorAction SilentlyContinue |
                Where-Object { $allowedExtensions -contains $_.Extension.ToLowerInvariant() } |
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
    if ($importProfileNameBox) { $importProfileNameBox.Text = '' }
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
    $selectedOvpn = $script:ImportSourceFiles | Where-Object { [IO.Path]::GetExtension($_) -in @('.ovpn', '.conf') } | Select-Object -First 1
    if ($selectedOvpn -and $importProfileNameBox -and [string]::IsNullOrWhiteSpace($importProfileNameBox.Text)) {
        $importProfileNameBox.Text = [IO.Path]::GetFileNameWithoutExtension($selectedOvpn)
    }
    $found = @($hasCa, $hasTa, $hasUserCrt, $hasUserKey | Where-Object { $_ }).Count
    if ($importStatus) { $importStatus.Text = "已选择 $($importFileList.Items.Count) 个文件 (必要文件: $found/4)"; $importStatus.ForeColor = if ($found -eq 4) { $Colors.Green } else { $Colors.Muted } }
    $importFileList.Refresh()
}

function Do-ImportConfig {
    param([switch]$SingleProfile)
    $username = if ($importUserBox) { $importUserBox.Text.Trim() } else { '' }
    $password = if ($importPassBox) { $importPassBox.Text } else { '' }
    $profileName = if ($importProfileNameBox) { $importProfileNameBox.Text.Trim() } else { '' }
    if (-not $username) { if ($importStatus) { $importStatus.Text = '请输入用户名'; $importStatus.ForeColor = $Colors.Red }; return }
    if (-not $profileName) { $profileName = "$username 的VPN配置" }

    if ($importStatus) { $importStatus.Text = '正在导入配置...'; $importStatus.ForeColor = $Colors.Ink }
    if ($importBtn) { $importBtn.Enabled = $false; $importBtn.Text = '导入中...' }

    if (-not $SingleProfile) {
        $profileConfigs = @($script:ImportSourceFiles |
            Where-Object { [IO.Path]::GetExtension($_).ToLowerInvariant() -in @('.ovpn', '.conf') } |
            Where-Object { -not [string]::IsNullOrWhiteSpace([IO.Path]::GetFileNameWithoutExtension($_)) } |
            Sort-Object @{ Expression = { if ([IO.Path]::GetFileNameWithoutExtension($_) -ieq 'backup') { 1 } else { 0 } } }, @{ Expression = { [string]$_ } })
        if ($profileConfigs.Count -gt 1) {
            $allFiles = @($script:ImportSourceFiles)
            $originalName = $profileName
            $beforeIds = @($script:Profiles | ForEach-Object { [string]$_.id })
            foreach ($profileConfig in $profileConfigs) {
                $profileDir = Split-Path -Parent $profileConfig
                $groupFiles = @($allFiles | Where-Object { (Split-Path -Parent $_) -eq $profileDir })
                $script:ImportSourceFiles = New-Object System.Collections.Generic.List[string]
                foreach ($file in $groupFiles) { $script:ImportSourceFiles.Add($file) }
                $baseName = [IO.Path]::GetFileNameWithoutExtension($profileConfig)
                if ($baseName -ieq 'backup') {
                    $importProfileNameBox.Text = "$username · Backup"
                } elseif ($baseName -ieq $username) {
                    $importProfileNameBox.Text = if ($originalName -and $originalName -notmatch '^\.ovpn$') { $originalName } else { "$username · 主配置" }
                } else {
                    $importProfileNameBox.Text = "$username · $baseName"
                }
                Do-ImportConfig -SingleProfile
            }
            $script:ImportSourceFiles = New-Object System.Collections.Generic.List[string]
            foreach ($file in $allFiles) { $script:ImportSourceFiles.Add($file) }
            $newProfiles = @($script:Profiles | Where-Object { $beforeIds -notcontains [string]$_.id })
            $mainProfile = $newProfiles | Where-Object { $_.name -notmatch 'Backup' } | Select-Object -First 1
            if (-not $mainProfile) { $mainProfile = $newProfiles | Select-Object -First 1 }
            if ($mainProfile) {
                $script:AppSettings.active_profile_id = [string]$mainProfile.id
                Save-AppSettings
                Reload-Config | Out-Null
                Save-ActiveProfileCompatibilityConfig
            }
            Refresh-ProfileControls
            Hide-ImportPanel
            $tabs.SelectedTab = $settingsTab
            Add-Activity "批量导入完成：新增 $($newProfiles.Count) 个VPN配置档案。"
            if ($importStatus) { $importStatus.Text = "导入完成：个人配置和 Backup 已分别保存。"; $importStatus.ForeColor = $Colors.Green }
            return
        }
    }

    try {
        $safeUser = ($username -replace '[^a-zA-Z0-9._-]', '_').Trim('_')
        if (-not $safeUser) { $safeUser = 'user' }
        $profileId = "$safeUser-$([Guid]::NewGuid().ToString('N').Substring(0, 8))"
        $configAutoDir = Join-Path $script:PrivateProfileDir $profileId
        New-Item -ItemType Directory -Force -Path $configAutoDir | Out-Null

        $fileMap = @{}
        foreach ($f in $script:ImportSourceFiles) {
            $name = Split-Path -Leaf $f
            $lc = $name.ToLower()
            if ($lc -eq 'ca.crt') { $fileMap['ca.crt'] = $f }
            elseif ($lc -eq 'ta.key') { $fileMap['ta.key'] = $f }
            elseif ($lc.EndsWith('.crt') -and $lc -ne 'ca.crt') { $fileMap['user.crt'] = $f }
            elseif ($lc.EndsWith('.key') -and $lc -ne 'ta.key') { $fileMap['user.key'] = $f }
            elseif ($lc.EndsWith('.ovpn') -or $lc.EndsWith('.conf')) { if (-not $fileMap.ContainsKey('ovpn')) { $fileMap['ovpn'] = $f } }
            elseif ($lc.EndsWith('.auth')) { if (-not $fileMap.ContainsKey('auth')) { $fileMap['auth'] = $f } }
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

        if ($fileMap.ContainsKey('ovpn')) {
            $ovpnLines = @()
            foreach ($line in Get-Content -LiteralPath $fileMap['ovpn']) {
                if ($line -match '^\s*ca\s+') { $ovpnLines += 'ca ca.crt' }
                elseif ($line -match '^\s*cert\s+') { $ovpnLines += "cert $username.crt" }
                elseif ($line -match '^\s*key\s+') { $ovpnLines += "key $username.key" }
                elseif ($line -match '^\s*tls-auth\s+.*?(\s+[01])?\s*$') { $direction = if ($matches[1]) { $matches[1].Trim() } else { '1' }; $ovpnLines += "tls-auth ta.key $direction" }
                elseif ($line -match '^\s*auth-user-pass(?:\s+.*)?$') { $ovpnLines += "auth-user-pass $username.auth" }
                else { $ovpnLines += $line }
            }
            if (-not ($ovpnLines -match '^\s*data-ciphers\s+')) { $ovpnLines += 'data-ciphers AES-256-CBC' }
            if (-not ($ovpnLines -match '^\s*data-ciphers-fallback\s+')) { $ovpnLines += 'data-ciphers-fallback AES-256-CBC' }
        } else {
            $ovpnLines = @(
                'client','dev tun','proto tcp','resolv-retry infinite','nobind',
                'remote openv.fengkongcloud.cn 65001','remote 111.204.21.153 65001',
                'comp-lzo no','allow-compression asym','ca ca.crt',"cert $username.crt","key $username.key",
                'tls-auth ta.key 1','keepalive 10 120','persist-key','persist-tun','verb 5',
                'cipher AES-256-CBC','data-ciphers AES-256-CBC','data-ciphers-fallback AES-256-CBC',
                'route-method exe','route-delay 2',"auth-user-pass $username.auth"
            )
        }
        $profileOvpnPath = Join-Path $configAutoDir "$username.ovpn"
        Set-Content -Path $profileOvpnPath -Value ($ovpnLines -join [Environment]::NewLine) -Encoding ASCII

        $profileAuthPath = Join-Path $configAutoDir "$username.auth"
        if ($password) {
            "$username`n$password" | Set-Content -Path $profileAuthPath -Encoding ASCII
        } elseif ($fileMap.ContainsKey('auth')) {
            Copy-Item -LiteralPath $fileMap['auth'] -Destination $profileAuthPath -Force
        } elseif ($script:ActiveProfile -and $script:ActiveProfile.username -eq $username -and (Test-Path -LiteralPath (Build-AuthPath))) {
            Copy-Item -LiteralPath (Build-AuthPath) -Destination $profileAuthPath -Force
        } elseif ($ovpnLines -match '^\s*auth-user-pass\s+') {
            throw '该配置需要用户名密码，请填写密码或同时导入 .auth 文件。'
        }

        $remotes = @()
        foreach ($line in $ovpnLines) {
            if ($line -match '^\s*remote\s+(\S+)\s+(\d+)') { $remotes += @{ host=$matches[1]; port=[int]$matches[2] } }
        }

        $config = [pscustomobject]@{
            version = '2.0'
            username = $username
            openvpn = [pscustomobject]@{
                install_path = '{approot}\runtime\openvpn\2.7.5'
                engine_path = '{approot}\runtime\openvpn\2.7.5\bin\openvpn.exe'
                config_auto_dir = $configAutoDir
                template_ovpn = 'config\.ovpn'
                service_name = 'ShumeiVPN.Service'
                interactive_service_name = ''
                remotes = @($remotes)
                log_dirs = @('{programdata}\ShumeiVPN\logs')
            }
            company = [pscustomobject]@{ sites_file = 'company-vpn-sites.json' }
            route_cleanup = @()
        }
        $config | ConvertTo-Json -Depth 6 | Set-Content -Path $script:UserConfigPath -Encoding UTF8

        $newProfile = [pscustomobject]@{
            id = $profileId
            name = $profileName
            username = $username
            config_path = $profileOvpnPath
            auth_path = $profileAuthPath
            created_at = Get-DisplayTimestamp
            source = if ($fileMap.ContainsKey('ovpn')) { [IO.Path]::GetFileName($fileMap['ovpn']) } else { '数美VPN自动生成' }
        }
        $script:Profiles = @($script:Profiles) + $newProfile
        Save-ProfileStore
        $script:AppSettings.active_profile_id = $profileId
        Save-AppSettings

        $ovpnSvc = if (-not $script:PrivateEngineMode) { Get-Service $script:ServiceName -ErrorAction SilentlyContinue } else { $null }
        if (-not $script:PrivateEngineMode -and $ovpnSvc) {
            Set-Service $script:ServiceName -StartupType Automatic -ErrorAction SilentlyContinue
            try { Stop-Service $script:InteractiveServiceName -Force -ErrorAction SilentlyContinue } catch {}
            Restart-Service $script:ServiceName -Force -ErrorAction SilentlyContinue
        }

        if (Reload-Config) {
            $engineReady = $script:PrivateEngineMode -or $ovpnSvc
            if ($engineReady) {
                if ($importStatus) { $importStatus.Text = '配置导入成功！数美VPN 私有引擎已就绪。'; $importStatus.ForeColor = $Colors.Green }
            } else {
                if ($importStatus) { $importStatus.Text = '配置文件已保存，但没有找到可用的 VPN 引擎。'; $importStatus.ForeColor = $Colors.Amber }
            }
            Start-Sleep -Seconds 1
            if ($engineReady) { Hide-ImportPanel }
            Refresh-SitesTable $false
            Refresh-RoutesTable
            Refresh-ToolBox
            Refresh-LogList $true
            Refresh-LogView $true
            Refresh-ProfileControls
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
    $importCard.SendToBack()
    $form.AutoScroll = $false
    Apply-ImportLayout
    if ($importBtn) { $importBtn.Enabled = $true; $importBtn.Text = '开始导入' }
    if ($importStatus) { $importStatus.Text = '请选择一套VPN配置，可重复导入并在“设置”页面切换。' }
    if ($importCancelBtn) { $importCancelBtn.Visible = $script:ConfigReady }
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

function Apply-ImportLayout {
    if (-not $importPanel) { return }
    Set-ControlBounds $importPanel 0 0 $form.ClientSize.Width $form.ClientSize.Height
    $panelW = [Math]::Max(760, $importPanel.ClientSize.Width)
    $panelH = [Math]::Max(560, $importPanel.ClientSize.Height)
    $cardW = [Math]::Min(840, [Math]::Max(700, $panelW - 80))
    $cardH = [Math]::Min(580, [Math]::Max(560, $panelH - 60))
    $cardX = [Math]::Floor(($panelW - $cardW) / 2)
    $cardY = [Math]::Max(24, [Math]::Floor(($panelH - $cardH) / 2))
    $innerX = $cardX + 28
    $innerW = $cardW - 56

    Set-ControlBounds $importCard $cardX $cardY $cardW $cardH
    Set-ControlBounds $importTitle $innerX ($cardY + 24) $innerW 34
    Set-ControlBounds $importSubtitle $innerX ($cardY + 62) $innerW 24
    Set-ControlBounds $importFileList $innerX ($cardY + 106) $innerW 168
    Set-ControlBounds $importBtnAddFiles $innerX ($cardY + 288) 110 34
    Set-ControlBounds $importBtnAddFolder ($innerX + 124) ($cardY + 288) 120 34
    Set-ControlBounds $importBtnClear ($innerX + 258) ($cardY + 288) 70 34
    Set-ControlBounds $importDetectLabel $innerX ($cardY + 334) $innerW 22
    Set-ControlBounds $importUserLabel $innerX ($cardY + 374) 60 22
    Set-ControlBounds $importUserBox ($innerX + 72) ($cardY + 370) 220 30
    Set-ControlBounds $importPassLabel ($innerX + 330) ($cardY + 374) 86 22
    Set-ControlBounds $importPassBox ($innerX + 424) ($cardY + 370) 200 30
    Set-ControlBounds $importShowPass ($innerX + 632) ($cardY + 372) 60 24
    Set-ControlBounds $importProfileNameLabel $innerX ($cardY + 414) 86 22
    Set-ControlBounds $importProfileNameBox ($innerX + 96) ($cardY + 410) 300 30
    Set-ControlBounds $importStatus $innerX ($cardY + 452) $innerW 42
    Set-ControlBounds $importBtn $innerX ($cardY + 510) 130 34
    Set-ControlBounds $importCancelBtn ($innerX + 144) ($cardY + 510) 90 34
    $importCard.SendToBack()
}

$importPanel = New-Object Windows.Forms.Panel
$importPanel.Location = New-Object Drawing.Point(0, 0)
$importPanel.Size = New-Object Drawing.Size(920, 650)
$importPanel.BackColor = $Colors.Bg
$importPanel.Visible = $false
$form.Controls.Add($importPanel)

$importCard = New-Card 28 24 820 540
$importPanel.Controls.Add($importCard)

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

$importBtnAddFiles = New-Button '添加文件...' 110 {
    $dialog = New-Object Windows.Forms.OpenFileDialog
    $dialog.Title = '选择 数美VPN 配置文件'
    $dialog.Filter = 'VPN配置文件 (*.ovpn;*.conf;*.crt;*.key;*.pem;*.p12;*.auth)|*.ovpn;*.conf;*.crt;*.key;*.pem;*.p12;*.auth|所有文件 (*.*)|*.*'
    $dialog.Multiselect = $true
    if ($dialog.ShowDialog() -eq 'OK') { Add-ImportFiles $dialog.FileNames }
} $true
$importBtnAddFiles.Location = New-Object Drawing.Point(40, 280)
$importPanel.Controls.Add($importBtnAddFiles)

$importBtnAddFolder = New-Button '添加文件夹...' 120 {
    $dialog = New-Object Windows.Forms.FolderBrowserDialog
    $dialog.Description = '选择包含 数美VPN 配置文件的文件夹'
    if ($dialog.ShowDialog() -eq 'OK') { Add-ImportFiles @($dialog.SelectedPath) }
}
$importBtnAddFolder.Location = New-Object Drawing.Point(160, 280)
$importPanel.Controls.Add($importBtnAddFolder)

$importBtnClear = New-Button '清除' 70 { Clear-ImportFiles }
$importBtnClear.Location = New-Object Drawing.Point(290, 280)
$importPanel.Controls.Add($importBtnClear)

$importDetectLabel = New-Label '' 40 330 700 22 10 $true $Colors.Green
$importPanel.Controls.Add($importDetectLabel)

$importUserLabel = New-Label '用户名' 40 370 60 22 10 $true $Colors.Muted
$importPanel.Controls.Add($importUserLabel)
$importUserBox = New-Object Windows.Forms.TextBox
$importUserBox.Location = New-Object Drawing.Point(110, 366)
$importUserBox.Size = New-Object Drawing.Size(220, 30)
$importUserBox.Font = New-Font 11 $false
$importPanel.Controls.Add($importUserBox)

$importPassLabel = New-Label '密码 (选填)' 370 370 86 22 10 $true $Colors.Muted
$importPanel.Controls.Add($importPassLabel)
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

$importProfileNameLabel = New-Label '配置名称' 40 410 86 22 10 $true $Colors.Muted
$importPanel.Controls.Add($importProfileNameLabel)
$importProfileNameBox = New-Object Windows.Forms.TextBox
$importProfileNameBox.Location = New-Object Drawing.Point(136, 406)
$importProfileNameBox.Size = New-Object Drawing.Size(300, 30)
$importProfileNameBox.Font = New-Font 10 $false
$importPanel.Controls.Add($importProfileNameBox)

$importStatus = New-Label '请选择一套VPN配置，可重复导入并在“设置”页面切换。' 40 452 740 40 9 $false $Colors.Muted
$importPanel.Controls.Add($importStatus)

$importBtn = New-Button '开始导入' 130 { Do-ImportConfig } $true
$importBtn.Location = New-Object Drawing.Point(40, 510)
$importPanel.Controls.Add($importBtn)
$importCancelBtn = New-Button '返回设置' 90 { Hide-ImportPanel; $tabs.SelectedTab = $settingsTab }
$importCancelBtn.Location = New-Object Drawing.Point(184, 510)
$importCancelBtn.Visible = $false
$importPanel.Controls.Add($importCancelBtn)

[void]$form.ShowDialog()
