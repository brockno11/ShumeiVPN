$ErrorActionPreference = 'Continue'

function Test-IsAdmin {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    return $principal.IsInRole([Security.Principal.WindowsBuiltinRole]::Administrator)
}

if (-not (Test-IsAdmin)) {
    Start-Process powershell.exe "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`"" -Verb RunAs -WindowStyle Normal
    exit
}

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[Windows.Forms.Application]::EnableVisualStyles()

$script:AppRoot = Split-Path -Parent $PSCommandPath
$script:OpenVpnInstalled = $false
$script:ConfigExists = $false

$Colors = @{
    Bg = [Drawing.Color]::FromArgb(246, 248, 252)
    Card = [Drawing.Color]::White
    Ink = [Drawing.Color]::FromArgb(20, 28, 40)
    Muted = [Drawing.Color]::FromArgb(86, 98, 116)
    Line = [Drawing.Color]::FromArgb(214, 224, 236)
    Blue = [Drawing.Color]::FromArgb(35, 92, 204)
    Green = [Drawing.Color]::FromArgb(30, 132, 73)
    GreenBg = [Drawing.Color]::FromArgb(220, 248, 232)
    Red = [Drawing.Color]::FromArgb(176, 50, 50)
    SoftBlue = [Drawing.Color]::FromArgb(232, 240, 255)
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

function New-PrimaryButton($text, $w, $handler) {
    $button = New-Object Windows.Forms.Button
    $button.Text = $text
    $button.Size = New-Object Drawing.Size($w, 36)
    $button.Font = New-Font 10 $false
    $button.FlatStyle = 'Flat'
    $button.FlatAppearance.BorderColor = $Colors.Blue
    $button.BackColor = $Colors.Blue
    $button.ForeColor = [Drawing.Color]::White
    $button.Cursor = [Windows.Forms.Cursors]::Hand
    $button.Add_Click($handler)
    return $button
}

function Test-FolderIntegrity {
    $required = @(
        'ShumeiVPN.exe',
        'ShumeiVPN.Service.exe',
        'ShumeiVPN.ps1',
        'ShumeiVPN-lib.ps1',
        'Setup.bat',
        'Setup-ShumeiVPN.ps1',
        'Uninstall-ShumeiVPN.ps1',
        'Import-ShumeiConfig.ps1',
        'company-vpn-sites.json',
        'shumei-config.example.json',
        'config\.ovpn',
        'runtime\openvpn\2.7.5\bin\openvpn.exe',
        'source\openvpn\openvpn-2.7.5\src\openvpn\openvpn.c',
        'src\ShumeiVPN.Service\EngineManager.cs',
        'licenses\OpenVPN-2.7.5-license.txt'
    )
    $missing = @()
    foreach ($f in $required) {
        if (-not (Test-Path (Join-Path $script:AppRoot $f))) { $missing += $f }
    }
    return $missing
}

function Test-OpenVpnInstalled {
    $exe = Join-Path $script:AppRoot 'runtime\openvpn\2.7.5\bin\openvpn.exe'
    if (-not (Test-Path -LiteralPath $exe)) { return $false }
    try {
        $version = & $exe --version 2>&1 | Select-Object -First 1
        return $version -match '^OpenVPN 2\.7\.5\b'
    } catch { return $false }
}

function Test-ConfigReady {
    $cfgPath = Join-Path $script:AppRoot 'shumei-config.json'
    if (-not (Test-Path $cfgPath)) { return $false }
    try {
        $cfg = Get-Content -Raw -Encoding UTF8 $cfgPath | ConvertFrom-Json
        return ($cfg.username -and $cfg.username -ne 'your-username')
    } catch { return $false }
}

function Set-StepStatus($stepLabel, $status, $ok = $true) {
    if ($stepLabel) {
        $stepLabel.Text = $status
        $stepLabel.ForeColor = if ($ok) { $Colors.Green } else { $Colors.Red }
    }
}

function Install-OpenVpn {
    $msgLines = @()
    $msgLines += '数美VPN 私有 OpenVPN 引擎缺失或版本不正确。'
    $msgLines += ''
    $msgLines += '请重新获取完整的数美VPN 安装包。'
    $msgLines += '开发环境可运行 eng\Sync-OpenVpn.ps1 重新准备经过校验的 runtime 和源码。'
    $msgLines += ''
    $msgLines += '不需要、也不应该单独安装官方 OpenVPN GUI。'
    $downloadMsg = $msgLines -join [Environment]::NewLine

    [Windows.Forms.MessageBox]::Show($downloadMsg, '需要 数美VPN', 'OK', 'Information')
    return $false
}

$form = New-Object Windows.Forms.Form
$form.Text = '数美VPN 安装向导'
$form.ClientSize = New-Object Drawing.Size(640, 590)
$form.StartPosition = 'CenterScreen'
$form.Font = New-Font 9 $false
$form.BackColor = $Colors.Bg
$form.FormBorderStyle = 'FixedDialog'
$form.MaximizeBox = $false

$logoPath = Join-Path $script:AppRoot 'ShumeiVPN-mark.png'
if (Test-Path $logoPath) {
    $logo = New-Object Windows.Forms.PictureBox
    $logo.Image = [Drawing.Image]::FromFile($logoPath)
    $logo.SizeMode = 'Zoom'
    $logo.Location = New-Object Drawing.Point(30, 24)
    $logo.Size = New-Object Drawing.Size(48, 48)
    $form.Controls.Add($logo)
}

$form.Controls.Add((New-Label '数美VPN 一键安装' 96 28 400 30 18 $true $Colors.Ink))
$form.Controls.Add((New-Label '数美界面与安装流程，内置 OpenVPN Community 引擎及对应源码' 96 60 500 22 9 $false $Colors.Muted))

$cardPanel = New-Object Windows.Forms.Panel
$cardPanel.Location = New-Object Drawing.Point(30, 110)
$cardPanel.Size = New-Object Drawing.Size(560, 260)
$cardPanel.BackColor = $Colors.Card
$form.Controls.Add($cardPanel)

$cardPanel.Controls.Add((New-Label '安装进度' 24 16 200 24 12 $true $Colors.Ink))

$y = 54
$step1Label = New-Label '⏳ 检测 数美VPN 安装状态...' 30 $y 500 24 10 $false $Colors.Ink
$cardPanel.Controls.Add($step1Label)

$step2Label = New-Label '  -  导入用户配置文件' 30 ($y + 40) 500 24 10 $false $Colors.Muted
$cardPanel.Controls.Add($step2Label)

$step3Label = New-Label '  -  配置 数美VPN 服务' 30 ($y + 74) 500 24 10 $false $Colors.Muted
$cardPanel.Controls.Add($step3Label)

$step4Label = New-Label '  -  完成设置' 30 ($y + 108) 500 24 10 $false $Colors.Muted
$cardPanel.Controls.Add($step4Label)

$detailBox = New-Object Windows.Forms.TextBox
$detailBox.Location = New-Object Drawing.Point(30, 390)
$detailBox.Size = New-Object Drawing.Size(560, 72)
$detailBox.Multiline = $true
$detailBox.ReadOnly = $true
$detailBox.BackColor = $Colors.Bg
$detailBox.Font = New-Object Drawing.Font('Consolas', 8.5)
$detailBox.BorderStyle = 'None'
$form.Controls.Add($detailBox)

$status = New-Label '正在检测系统状态...' 30 472 560 20 9 $false $Colors.Muted
$form.Controls.Add($status)

$btnPanel = New-Object Windows.Forms.FlowLayoutPanel
$btnPanel.Location = New-Object Drawing.Point(30, 500)
$btnPanel.Size = New-Object Drawing.Size(560, 40)
$btnPanel.FlowDirection = 'RightToLeft'
$btnPanel.WrapContents = $false
$form.Controls.Add($btnPanel)

$installOvnBtn = New-PrimaryButton '安装 数美VPN' 140 {
    $status.Text = '正在安装 数美VPN...'
    $status.Refresh()
    $installOvnBtn.Enabled = $false
    if (Install-OpenVpn) {
        Set-StepStatus $step1Label '✓  数美VPN 已安装' $true
        $installOvnBtn.Visible = $false
        $launchBtn.PerformClick()
    } else {
        Set-StepStatus $step1Label '✗  数美VPN 安装失败，请手动安装后重试' $false
        $installOvnBtn.Enabled = $true
    }
}
$installOvnBtn.Visible = $false
[void]$btnPanel.Controls.Add($installOvnBtn)

$launchBtn = New-PrimaryButton '启动 数美VPN' 150 {
    $mainExe = Join-Path $script:AppRoot 'ShumeiVPN.exe'
    if (Test-Path $mainExe) {
        Start-Process $mainExe
    } else {
        $mainPs1 = Join-Path $script:AppRoot 'ShumeiVPN.ps1'
        Start-Process powershell.exe "-STA -NoProfile -ExecutionPolicy Bypass -File `"$mainPs1`"" -Verb RunAs -WindowStyle Hidden
    }
    $form.Close()
}
$launchBtn.Visible = $false
[void]$btnPanel.Controls.Add($launchBtn)

$closeBtn = New-Object Windows.Forms.Button
$closeBtn.Text = '关闭'
$closeBtn.Size = New-Object Drawing.Size(80, 36)
$closeBtn.Font = New-Font 10 $false
$closeBtn.FlatStyle = 'Flat'
$closeBtn.BackColor = [Drawing.Color]::White
$closeBtn.FlatAppearance.BorderColor = $Colors.Line
$closeBtn.Cursor = [Windows.Forms.Cursors]::Hand
$closeBtn.Add_Click({ $form.Close() })
[void]$btnPanel.Controls.Add($closeBtn)

function Add-Detail($msg) {
    $detailBox.AppendText($msg + [Environment]::NewLine)
}

$form.Add_Shown({
    $form.Refresh()
    Start-Sleep -Milliseconds 300

    Add-Detail "[$(Get-Date -Format 'HH:mm:ss')] 开始检测系统状态..."

    $missing = Test-FolderIntegrity
    if ($missing.Count -gt 0) {
        Add-Detail "  ERROR: 文件夹不完整，缺少以下文件:"
        foreach ($m in $missing) { Add-Detail "    - $m" }
        Add-Detail "  请重新解压 ShumeiVPN 压缩包，确保所有文件完整。"
        $status.Text = '文件夹不完整，请重新解压压缩包。'
        return
    }
    Add-Detail "  文件夹完整性: OK"

    $ovpnOk = Test-OpenVpnInstalled
    if ($ovpnOk) {
        $script:OpenVpnInstalled = $true
        Set-StepStatus $step1Label '✓  数美VPN 已安装' $true
        Add-Detail "  数美VPN: 已安装"
    } else {
        Set-StepStatus $step1Label '✗  数美VPN 私有引擎缺失' $false
        Add-Detail "  数美VPN 私有引擎: 未检测到或版本错误"
        $installOvnBtn.Visible = $true
        $installOvnBtn.Text = '查看修复说明'
        $status.Text = '当前安装包不完整，请重新获取完整数美VPN 包。'
        return
    }

    Set-StepStatus $step3Label '✓  私有 OpenVPN 引擎已配置' $true
    Add-Detail "  数美VPN 私有引擎：OpenVPN Community 2.7.5"

    $cfgOk = Test-ConfigReady
    if ($cfgOk) {
        Set-StepStatus $step2Label '✓  配置文件已就绪' $true
        Add-Detail "  用户配置: 已存在"
    } else {
        Set-StepStatus $step2Label '!  需要导入配置文件' $false
        Add-Detail "  用户配置: 未配置，启动后将自动进入导入界面"
    }
    $script:ConfigExists = $cfgOk

    Set-StepStatus $step4Label '✓  准备就绪' $true
    Add-Detail "  所有组件已就绪，可以启动 ShumeiVPN"

    $status.Text = '安装完成！点击"启动 ShumeiVPN"开始使用。'
    $launchBtn.Visible = $true
    $installOvnBtn.Visible = $false
})

[void]$form.ShowDialog()
