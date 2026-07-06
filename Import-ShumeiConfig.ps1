$ErrorActionPreference = 'Continue'

function Test-IsAdmin {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    return $principal.IsInRole([Security.Principal.WindowsBuiltinRole]::Administrator)
}

if (-not (Test-IsAdmin)) {
    Start-Process powershell.exe `
        -ArgumentList "-STA -NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`"" `
        -Verb RunAs `
        -WindowStyle Normal
    exit
}

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[Windows.Forms.Application]::EnableVisualStyles()

$script:AppRoot = Split-Path -Parent $PSCommandPath
$script:ConfigPath = Join-Path $script:AppRoot 'shumei-config.json'

$Colors = @{
    Bg = [Drawing.Color]::FromArgb(246, 248, 252)
    Card = [Drawing.Color]::White
    Ink = [Drawing.Color]::FromArgb(20, 28, 40)
    Muted = [Drawing.Color]::FromArgb(86, 98, 116)
    Line = [Drawing.Color]::FromArgb(214, 224, 236)
    Blue = [Drawing.Color]::FromArgb(35, 92, 204)
    Green = [Drawing.Color]::FromArgb(30, 132, 73)
    GreenBg = [Drawing.Color]::FromArgb(220, 248, 232)
    Amber = [Drawing.Color]::FromArgb(166, 111, 22)
    AmberBg = [Drawing.Color]::FromArgb(255, 243, 214)
    Red = [Drawing.Color]::FromArgb(176, 50, 50)
    RedBg = [Drawing.Color]::FromArgb(255, 228, 228)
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
    $button.Size = New-Object Drawing.Size($w, 38)
    $button.Font = New-Font 10 $false
    $button.FlatStyle = 'Flat'
    $button.FlatAppearance.BorderColor = $Colors.Blue
    $button.BackColor = $Colors.Blue
    $button.ForeColor = [Drawing.Color]::White
    $button.Cursor = [Windows.Forms.Cursors]::Hand
    $button.Tag = @{ Normal = $Colors.Blue; Hover = [Drawing.Color]::FromArgb(25, 83, 194) }
    $button.Add_MouseEnter({ $this.BackColor = $this.Tag.Hover })
    $button.Add_MouseLeave({ $this.BackColor = $this.Tag.Normal })
    $button.Add_Click($handler)
    return $button
}

function New-SecondaryButton($text, $w, $handler) {
    $button = New-Object Windows.Forms.Button
    $button.Text = $text
    $button.Size = New-Object Drawing.Size($w, 38)
    $button.Font = New-Font 10 $false
    $button.FlatStyle = 'Flat'
    $button.FlatAppearance.BorderColor = $Colors.Line
    $button.BackColor = [Drawing.Color]::White
    $button.ForeColor = $Colors.Ink
    $button.Cursor = [Windows.Forms.Cursors]::Hand
    $button.Tag = @{ Normal = [Drawing.Color]::White; Hover = $Colors.SoftBlue }
    $button.Add_MouseEnter({ $this.BackColor = $this.Tag.Hover })
    $button.Add_MouseLeave({ $this.BackColor = $this.Tag.Normal })
    $button.Add_Click($handler)
    return $button
}

function Show-Status($message, $isGood = $true) {
    if ($statusLabel) {
        $statusLabel.Text = $message
        $statusLabel.ForeColor = if ($isGood) { $Colors.Green } else { $Colors.Red }
        $statusLabel.Visible = $true
    }
}

function Show-Step($stepNumber) {
    $script:CurrentStep = $stepNumber
    foreach ($panel in @($step1Panel, $step2Panel, $step3Panel, $step4Panel)) {
        if ($panel) { $panel.Visible = $false }
    }
    $stepMap = @{
        1 = $step1Panel
        2 = $step2Panel
        3 = $step3Panel
        4 = $step4Panel
    }
    if ($stepMap[$stepNumber]) {
        $stepMap[$stepNumber].Visible = $true
        $stepMap[$stepNumber].BringToFront()
    }

    if ($nextButton) {
        $nextButton.Visible = ($stepNumber -lt 4)
        $nextButton.Enabled = ($stepNumber -ne 3)
        $nextButton.Text = if ($stepNumber -eq 3) { '正在安装...' } else { '下一步 →' }
    }
    if ($backButton) { $backButton.Visible = ($stepNumber -eq 2) }
    if ($installButton) { $installButton.Visible = ($stepNumber -eq 3) }
    if ($doneButton) { $doneButton.Visible = ($stepNumber -eq 4) }

    Update-StepIndicators $stepNumber
}

function Update-StepIndicators($activeStep) {
    $steps = @($stepDot1, $stepDot2, $stepDot3, $stepDot4)
    for ($i = 0; $i -lt $steps.Count; $i++) {
        if ($steps[$i]) {
            $steps[$i].BackColor = if ($i -lt $activeStep - 1) { $Colors.Green } elseif ($i -eq $activeStep - 1) { $Colors.Blue } else { $Colors.Line }
            $steps[$i].Text = if ($i -lt $activeStep - 1) { '✓' } else { [string]($i + 1) }
            $steps[$i].ForeColor = if ($i -lt $activeStep - 1) { [Drawing.Color]::White } elseif ($i -eq $activeStep - 1) { [Drawing.Color]::White } else { $Colors.Muted }
        }
    }
}

function Find-UserCertFiles($directory) {
    $result = @{}
    $items = Get-ChildItem -Path $directory -File -ErrorAction SilentlyContinue
    foreach ($item in $items) {
        $name = $item.Name.ToLower()
        if ($name -eq 'ca.crt') { $result['ca.crt'] = $item.FullName; continue }
        if ($name -eq 'ta.key') { $result['ta.key'] = $item.FullName; continue }
        if ($name.EndsWith('.crt') -and $name -ne 'ca.crt') {
            $userName = [IO.Path]::GetFileNameWithoutExtension($item.Name)
            if ($userName) { $result['user.crt'] = $item.FullName; $result['detected_username'] = $userName }
        }
        if ($name.EndsWith('.key') -and $name -ne 'ta.key') {
            $result['user.key'] = $item.FullName
        }
    }
    return $result
}

function Get-CertSubjectCN($certPath) {
    try {
        $cert = New-Object System.Security.Cryptography.X509Certificates.X509Certificate2($certPath)
        $subject = $cert.Subject
        if ($subject -match 'CN=([^,]+)') {
            $cn = $matches[1].Trim()
            $cert.Dispose()
            return $cn
        }
        $cert.Dispose()
    } catch {}
    return $null
}

function Get-RequiredFilesStatus($files) {
    $required = @('ca.crt', 'ta.key', 'user.crt', 'user.key')
    $missing = @()
    foreach ($r in $required) {
        if (-not $files.ContainsKey($r)) { $missing += $r }
    }
    return $missing
}

function New-OvpnContent($username, $remotes) {
    $lines = @(
        'client',
        'dev tun',
        'proto tcp',
        'resolv-retry infinite',
        'nobind'
    )
    foreach ($remote in $remotes) {
        $lines += "remote $($remote.host) $($remote.port)"
    }
    $lines += @(
        'comp-lzo no',
        'allow-compression asym',
        "ca ca.crt",
        "cert $username.crt",
        "key $username.key",
        'tls-auth ta.key 1',
        'keepalive 10 120',
        'persist-key',
        'persist-tun',
        'verb 5',
        'cipher AES-256-CBC',
        'data-ciphers AES-256-CBC',
        'data-ciphers-fallback AES-256-CBC',
        'route-method exe',
        'route-delay 2',
        "auth-user-pass $username.auth"
    )
    return ($lines -join [Environment]::NewLine)
}

function Install-Config {
    $username = $script:DetectedUser
    $sourceDir = $script:SelectedSourceDir
    $installDir = $script:OpenVpnConfigAutoDir
    $files = $script:FoundFiles

    try {
        Set-ProgressStep 0 5 '准备安装目录...'
        New-Item -ItemType Directory -Force -Path $installDir | Out-Null

        Set-ProgressStep 1 5 '复制证书和密钥...'
        foreach ($key in @('ca.crt', 'ta.key', 'user.crt', 'user.key')) {
            if ($files.ContainsKey($key)) {
                $destName = if ($key -eq 'user.crt') { "$username.crt" }
                           elseif ($key -eq 'user.key') { "$username.key" }
                           else { $key }
                $dest = Join-Path $installDir $destName
                Copy-Item -Path $files[$key] -Destination $dest -Force
            }
        }

        Set-ProgressStep 2 5 '生成 OpenVPN 配置文件...'
        $remotes = @(
            @{ host = 'openv.fengkongcloud.cn'; port = 65001 },
            @{ host = '111.204.21.153'; port = 65001 }
        )
        $ovpnContent = New-OvpnContent $username $remotes
        $ovpnPath = Join-Path $installDir "$username.ovpn"
        Set-Content -Path $ovpnPath -Value $ovpnContent -Encoding ASCII

        Set-ProgressStep 3 5 '创建认证文件...'
        $authPath = Join-Path $installDir "$username.auth"
        $authContent = "$username`n$($script:UserPassword)"
        Set-Content -Path $authPath -Value $authContent -Encoding ASCII

        Set-ProgressStep 4 5 '保存配置和设置服务...'
        $config = @{
            version = '1.0'
            username = $username
            openvpn = @{
                install_path = 'C:\Program Files\OpenVPN'
                config_auto_dir = $installDir
                service_name = 'OpenVPNService'
                interactive_service_name = 'OpenVPNServiceInteractive'
                remotes = @(
                    @{ host = 'openv.fengkongcloud.cn'; port = 65001 },
                    @{ host = '111.204.21.153'; port = 65001 }
                )
                log_dirs = @(
                    'C:\ProgramData\OpenVPN\Log',
                    '{userprofile}\OpenVPN\log',
                    'C:\Program Files\OpenVPN\log',
                    'C:\Program Files\OpenVPN\logs'
                )
            }
            company = @{
                sites_file = 'company-vpn-sites.json'
            }
        }
        $configJson = $config | ConvertTo-Json -Depth 5
        Set-Content -Path $script:ConfigPath -Value $configJson -Encoding UTF8

        Set-Service OpenVPNService -StartupType Automatic -ErrorAction SilentlyContinue
        try { Stop-Service OpenVPNServiceInteractive -Force -ErrorAction SilentlyContinue } catch {}
        Restart-Service OpenVPNService -Force -ErrorAction SilentlyContinue

        Set-ProgressStep 5 5 '安装完成'
        Show-Step 4
        $statusLabel.Text = '配置安装成功！OpenVPN 服务已重启。'
        $statusLabel.ForeColor = $Colors.Green
    } catch {
        Show-Status "安装失败: $($_.Exception.Message)" $false
        Set-ProgressStep 0 5 '安装失败'
    }
}

function Set-ProgressStep($current, $total, $text) {
    if ($installProgress) {
        $max = [Math]::Max(1, $total)
        $pct = [int](($current / $max) * 100)
        $installProgress.Value = [Math]::Min(100, $pct)
    }
    if ($installProgressLabel) { $installProgressLabel.Text = $text }
}

$form = New-Object Windows.Forms.Form
$form.Text = 'ShumeiVPN - 配置导入向导'
$form.Size = New-Object Drawing.Size(680, 620)
$form.MinimumSize = New-Object Drawing.Size(600, 560)
$form.StartPosition = 'CenterScreen'
$form.Font = New-Font 9 $false
$form.BackColor = $Colors.Bg
$form.FormBorderStyle = 'FixedDialog'
$form.MaximizeBox = $false

$headerPanel = New-Object Windows.Forms.Panel
$headerPanel.Location = New-Object Drawing.Point(0, 0)
$headerPanel.Size = New-Object Drawing.Size(680, 100)
$headerPanel.BackColor = [Drawing.Color]::FromArgb(250, 252, 255)
$form.Controls.Add($headerPanel)

$headerPanel.Controls.Add((New-Label 'ShumeiVPN 配置导入向导' 30 22 400 30 16 $true $Colors.Ink))
$headerPanel.Controls.Add((New-Label '为新员工导入 OpenVPN 配置，自动检测用户名、生成配置并设置服务' 30 58 560 22 9 $false $Colors.Muted))

$stepIndicatorPanel = New-Object Windows.Forms.Panel
$stepIndicatorPanel.Location = New-Object Drawing.Point(0, 100)
$stepIndicatorPanel.Size = New-Object Drawing.Size(680, 50)
$stepIndicatorPanel.BackColor = $Colors.Card
$form.Controls.Add($stepIndicatorPanel)

$stepLabels = @('选择目录', '确认身份', '安装预览', '完成')
$stepDots = @()
for ($i = 0; $i -lt 4; $i++) {
    $x = 120 + ($i * 120)
    $dotSize = 28
    $dot = New-Object Windows.Forms.Label
    $dot.Location = New-Object Drawing.Point($x, 11)
    $dot.Size = New-Object Drawing.Size($dotSize, $dotSize)
    $dot.Text = [string]($i + 1)
    $dot.TextAlign = 'MiddleCenter'
    $dot.Font = New-Font 10 $true
    $dot.BackColor = if ($i -eq 0) { $Colors.Blue } else { $Colors.Line }
    $dot.ForeColor = if ($i -eq 0) { [Drawing.Color]::White } else { $Colors.Muted }
    $dot.Tag = 'circle'
    $stepIndicatorPanel.Controls.Add($dot)
    $stepDots += $dot

    $lbl = New-Label $stepLabels[$i] ($x - 12) 40 80 16 8 $false ($Colors.Muted)
    $stepIndicatorPanel.Controls.Add($lbl)
}
$stepDot1 = $stepDots[0]
$stepDot2 = $stepDots[1]
$stepDot3 = $stepDots[2]
$stepDot4 = $stepDots[3]

$lineY = 25
for ($i = 1; $i -lt 4; $i++) {
    $lineX = 120 + (($i - 1) * 120) + 28
    $lineW = 120 - 28
    $linePanel = New-Object Windows.Forms.Panel
    $linePanel.Location = New-Object Drawing.Point($lineX, $lineY)
    $linePanel.Size = New-Object Drawing.Size($lineW, 2)
    $linePanel.BackColor = $Colors.Line
    $stepIndicatorPanel.Controls.Add($linePanel)
}

$mainPanel = New-Object Windows.Forms.Panel
$mainPanel.Location = New-Object Drawing.Point(30, 160)
$mainPanel.Size = New-Object Drawing.Size(620, 320)
$mainPanel.BackColor = $Colors.Card
$form.Controls.Add($mainPanel)

function New-StepPanel($x, $y, $w, $h) {
    $panel = New-Object Windows.Forms.Panel
    $panel.Location = New-Object Drawing.Point($x, $y)
    $panel.Size = New-Object Drawing.Size($w, $h)
    $panel.BackColor = [Drawing.Color]::Transparent
    $panel.Visible = $false
    $mainPanel.Controls.Add($panel)
    return $panel
}

$step1Panel = New-StepPanel 30 30 560 260
$step2Panel = New-StepPanel 30 30 560 260
$step3Panel = New-StepPanel 30 30 560 260
$step4Panel = New-StepPanel 30 30 560 260

# Step 1: Select config directory
$step1Panel.Controls.Add((New-Label '步骤 1：选择配置文件目录' 0 0 400 28 14 $true $Colors.Ink))
$step1Panel.Controls.Add((New-Label '请选择包含 OpenVPN 配置文件的目录。通常是在邮件附件解压后的文件夹中，包含 ca.crt、ta.key 和以你名字命名的 .crt / .key 文件。' 0 36 540 40 9 $false $Colors.Muted))

$dirTextBox = New-Object Windows.Forms.TextBox
$dirTextBox.Location = New-Object Drawing.Point(0, 90)
$dirTextBox.Size = New-Object Drawing.Size(460, 32)
$dirTextBox.Font = New-Font 10 $false
$dirTextBox.ReadOnly = $true
$dirTextBox.BackColor = [Drawing.Color]::FromArgb(250, 252, 255)
$step1Panel.Controls.Add($dirTextBox)

$browseButton = New-PrimaryButton '浏览...' 100 {
    $dialog = New-Object Windows.Forms.FolderBrowserDialog
    $dialog.Description = '选择包含 OpenVPN 配置文件的目录'
    if ($dialog.ShowDialog() -eq 'OK') {
        $dirTextBox.Text = $dialog.SelectedPath
        $script:SelectedSourceDir = $dialog.SelectedPath
        $script:FoundFiles = Find-UserCertFiles $dialog.SelectedPath
        $missing = Get-RequiredFilesStatus $script:FoundFiles

        $fileListBox.Text = ''
        $foundItems = @()
        foreach ($key in @('ca.crt', 'ta.key', 'user.crt', 'user.key')) {
            if ($script:FoundFiles.ContainsKey($key)) {
                $displayName = if ($key -eq 'user.crt') { "$($script:FoundFiles['detected_username']).crt" }
                             elseif ($key -eq 'user.key') { "$($script:FoundFiles['detected_username']).key" }
                             else { $key }
                $foundItems += "  ✓  $displayName"
            } else {
                $foundItems += "  ✗  $key (未找到)"
            }
        }
        $fileListBox.Text = ($foundItems -join [Environment]::NewLine)

        if ($missing.Count -gt 0) {
            Show-Status "缺少文件: $($missing -join ', ')" $false
            $nextButton.Enabled = $false
        } else {
            $detected = $script:FoundFiles['detected_username']
            if ($detected) {
                Show-Status "检测到用户名: $detected" $true
                $script:DetectedUser = $detected
                $nextButton.Enabled = $true
            } else {
                Show-Status '未能自动检测用户名，请检查证书文件' $false
                $nextButton.Enabled = $false
            }
        }
    }
}
$browseButton.Location = New-Object Drawing.Point(470, 88)
$step1Panel.Controls.Add($browseButton)

$fileListBox = New-Object Windows.Forms.TextBox
$fileListBox.Location = New-Object Drawing.Point(0, 138)
$fileListBox.Size = New-Object Drawing.Size(560, 112)
$fileListBox.Multiline = $true
$fileListBox.ReadOnly = $true
$fileListBox.BackColor = [Drawing.Color]::FromArgb(250, 252, 255)
$fileListBox.Font = New-Object Drawing.Font('Consolas', 9.5)
$step1Panel.Controls.Add($fileListBox)

# Step 2: Confirm identity
$step2Panel.Controls.Add((New-Label '步骤 2：确认身份和密码' 0 0 400 28 14 $true $Colors.Ink))

$step2Panel.Controls.Add((New-Label '用户名' 0 36 100 22 10 $true $Colors.Muted))
$userTextBox = New-Object Windows.Forms.TextBox
$userTextBox.Location = New-Object Drawing.Point(0, 60)
$userTextBox.Size = New-Object Drawing.Size(300, 32)
$userTextBox.Font = New-Font 11 $false
$step2Panel.Controls.Add($userTextBox)

$step2Panel.Controls.Add((New-Label '自动从证书文件名检测。如需修改，请直接输入。' 0 98 540 20 8 $false $Colors.Muted))

$step2Panel.Controls.Add((New-Label '密码' 0 136 100 22 10 $true $Colors.Muted))
$passTextBox = New-Object Windows.Forms.TextBox
$passTextBox.Location = New-Object Drawing.Point(0, 160)
$passTextBox.Size = New-Object Drawing.Size(300, 32)
$passTextBox.Font = New-Font 11 $false
$passTextBox.UseSystemPasswordChar = $true
$step2Panel.Controls.Add($passTextBox)

$showPassCheck = New-Object Windows.Forms.CheckBox
$showPassCheck.Text = '显示密码'
$showPassCheck.Location = New-Object Drawing.Point(310, 162)
$showPassCheck.Size = New-Object Drawing.Size(100, 28)
$showPassCheck.BackColor = [Drawing.Color]::Transparent
$showPassCheck.Add_CheckedChanged({
    $passTextBox.UseSystemPasswordChar = -not $showPassCheck.Checked
})
$step2Panel.Controls.Add($showPassCheck)

$step2Panel.Controls.Add((New-Label '输入邮件中提供的 VPN 密码。该密码将用于生成登录认证文件。' 0 200 540 32 8 $false $Colors.Muted))

# Step 3: Install preview
$step3Panel.Controls.Add((New-Label '步骤 3：安装预览' 0 0 400 28 14 $true $Colors.Ink))
$step3Panel.Controls.Add((New-Label '请确认以下信息，然后点击"开始安装"。' 0 36 540 22 9 $false $Colors.Muted))

$previewBox = New-Object Windows.Forms.TextBox
$previewBox.Location = New-Object Drawing.Point(0, 72)
$previewBox.Size = New-Object Drawing.Size(560, 120)
$previewBox.Multiline = $true
$previewBox.ReadOnly = $true
$previewBox.BackColor = [Drawing.Color]::FromArgb(250, 252, 255)
$previewBox.Font = New-Object Drawing.Font('Consolas', 9)
$step3Panel.Controls.Add($previewBox)

$installProgress = New-Object Windows.Forms.ProgressBar
$installProgress.Location = New-Object Drawing.Point(0, 210)
$installProgress.Size = New-Object Drawing.Size(560, 22)
$installProgress.Style = 'Continuous'
$installProgress.Minimum = 0
$installProgress.Maximum = 100
$step3Panel.Controls.Add($installProgress)

$installProgressLabel = New-Label '准备就绪' 0 238 560 18 8 $false $Colors.Muted
$step3Panel.Controls.Add($installProgressLabel)

# Step 4: Done
$step4Panel.Controls.Add((New-Label '✓ 配置导入完成！' 0 0 400 32 16 $true $Colors.Green))

$doneInfoBox = New-Object Windows.Forms.TextBox
$doneInfoBox.Location = New-Object Drawing.Point(0, 50)
$doneInfoBox.Size = New-Object Drawing.Size(560, 160)
$doneInfoBox.Multiline = $true
$doneInfoBox.ReadOnly = $true
$doneInfoBox.BackColor = [Drawing.Color]::FromArgb(250, 252, 255)
$doneInfoBox.Font = New-Object Drawing.Font('Consolas', 9)
$step4Panel.Controls.Add($doneInfoBox)

$step4Panel.Controls.Add((New-Label '你可以关闭此向导，然后双击 ShumeiVPN.exe 启动 VPN 管理工具。' 0 220 550 36 9 $false $Colors.Muted))

# Status bar
$statusLabel = New-Label '选择包含 ca.crt 和 .crt/.key 文件的目录' 30 490 620 22 9 $false $Colors.Muted
$form.Controls.Add($statusLabel)

# Bottom buttons
$buttonPanel = New-Object Windows.Forms.FlowLayoutPanel
$buttonPanel.Location = New-Object Drawing.Point(30, 520)
$buttonPanel.Size = New-Object Drawing.Size(620, 44)
$buttonPanel.FlowDirection = 'RightToLeft'
$buttonPanel.WrapContents = $false
$form.Controls.Add($buttonPanel)

$doneButton = New-PrimaryButton '启动 ShumeiVPN' 150 {
    $mainScript = Join-Path $script:AppRoot 'ShumeiVPN.ps1'
    if (Test-Path $mainScript) {
        Start-Process powershell.exe "-STA -NoProfile -ExecutionPolicy Bypass -File `"$mainScript`"" -Verb RunAs -WindowStyle Hidden
    }
    $form.Close()
}
$doneButton.Visible = $false
[void]$buttonPanel.Controls.Add($doneButton)

$installButton = New-PrimaryButton '开始安装' 120 {
    $script:DetectedUser = $userTextBox.Text.Trim()
    $script:UserPassword = $passTextBox.Text

    if (-not $script:DetectedUser) { Show-Status '请输入用户名' $false; return }
    if (-not $script:UserPassword) { Show-Status '请输入密码' $false; return }

    $script:OpenVpnConfigAutoDir = 'C:\Program Files\OpenVPN\config-auto'

    $previewBox.Text = @(
        "用户名：$($script:DetectedUser)",
        "安装目录：$($script:OpenVpnConfigAutoDir)",
        "配置文件：$($script:DetectedUser).ovpn",
        "认证文件：$($script:DetectedUser).auth",
        "证书文件：ca.crt, ta.key, $($script:DetectedUser).crt, $($script:DetectedUser).key",
        "VPN 入口：openv.fengkongcloud.cn:65001, 111.204.21.153:65001",
        "服务状态：将重启 OpenVPNService"
    ) -join [Environment]::NewLine

    $installButton.Enabled = $false
    $installButton.Text = '正在安装...'
    Install-Config
}

[void]$buttonPanel.Controls.Add($installButton)

$nextButton = New-PrimaryButton '下一步 →' 120 {
    if ($script:CurrentStep -eq 1) {
        $script:DetectedUser = $script:FoundFiles['detected_username']
        $userTextBox.Text = $script:DetectedUser
        $passTextBox.Text = ''
        Show-Step 2
    } elseif ($script:CurrentStep -eq 2) {
        $username = $userTextBox.Text.Trim()
        $password = $passTextBox.Text
        if (-not $username) { Show-Status '请输入用户名' $false; return }
        if (-not $password) { Show-Status '请输入密码' $false; return }
        $script:DetectedUser = $username
        $script:UserPassword = $password
        $script:OpenVpnConfigAutoDir = 'C:\Program Files\OpenVPN\config-auto'

        $previewBox.Text = @(
            "用户名：$username",
            "安装目录：$($script:OpenVpnConfigAutoDir)",
            "配置文件：$username.ovpn",
            "认证文件：$username.auth",
            "证书文件：ca.crt, ta.key, $username.crt, $username.key",
            "VPN 入口：openv.fengkongcloud.cn:65001, 111.204.21.153:65001",
            "服务状态：将重启 OpenVPNService"
        ) -join [Environment]::NewLine

        Show-Status '请确认以上信息，然后点击"开始安装"' $true
        Show-Step 3
    }
}
[void]$buttonPanel.Controls.Add($nextButton)

$backButton = New-SecondaryButton '← 返回' 100 { Show-Step 1 }
$backButton.Visible = $false
[void]$buttonPanel.Controls.Add($backButton)

$cancelButton = New-SecondaryButton '取消' 80 { $form.Close() }
[void]$buttonPanel.Controls.Add($cancelButton)

$form.Add_Shown({
    Show-Step 1
})

$form.Add_FormClosing({
    if ($script:CurrentStep -eq 3 -and $installButton.Enabled -eq $false) {
        $result = [Windows.Forms.MessageBox]::Show('安装正在进行中，确定要退出吗？', 'ShumeiVPN', 'YesNo', 'Warning')
        if ($result -eq 'No') { $_.Cancel = $true }
    }
})

[void]$form.ShowDialog()
