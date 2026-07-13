[CmdletBinding()]
param(
    [switch]$Cleanup,
    [string]$InstallRoot,
    [switch]$RemoveUserData
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms

function Test-IsAdmin {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    return $principal.IsInRole([Security.Principal.WindowsBuiltinRole]::Administrator)
}

function Quote-Argument([string]$value) {
    return '"' + $value + '"'
}

if (-not $Cleanup) {
    $root = Split-Path -Parent $PSCommandPath
    $choice = [Windows.Forms.MessageBox]::Show(
        "Uninstall ShumeiVPN?`r`n`r`nYes: remove the application, VPN profiles and logs.`r`nNo: remove the application, but preserve VPN profiles and logs.",
        'Uninstall ShumeiVPN',
        [Windows.Forms.MessageBoxButtons]::YesNoCancel,
        [Windows.Forms.MessageBoxIcon]::Question
    )
    if ($choice -eq [Windows.Forms.DialogResult]::Cancel) { exit }

    $tempScript = Join-Path $env:TEMP ("Uninstall-ShumeiVPN-{0}.ps1" -f [Guid]::NewGuid().ToString('N'))
    Copy-Item -LiteralPath $PSCommandPath -Destination $tempScript -Force
    $arguments = "-NoProfile -ExecutionPolicy Bypass -File $(Quote-Argument $tempScript) -Cleanup -InstallRoot $(Quote-Argument $root)"
    if ($choice -eq [Windows.Forms.DialogResult]::Yes) { $arguments += ' -RemoveUserData' }
    Start-Process powershell.exe -ArgumentList $arguments -Verb RunAs -WindowStyle Hidden
    exit
}

if (-not (Test-IsAdmin)) {
    [Windows.Forms.MessageBox]::Show('Administrator privileges are required.', 'Uninstall ShumeiVPN', 'OK', 'Warning') | Out-Null
    exit 1
}

try {
    $root = [IO.Path]::GetFullPath($InstallRoot).TrimEnd('\')
    $driveRoot = [IO.Path]::GetPathRoot($root).TrimEnd('\')
    if ($root.Length -le ($driveRoot.Length + 3) -or -not (Test-Path -LiteralPath (Join-Path $root 'ShumeiVPN.exe'))) {
        throw "Refusing to remove an invalid installation path: $root"
    }

    $pidPath = Join-Path $env:ProgramData 'ShumeiVPN\run\openvpn.pid'
    if (Test-Path -LiteralPath $pidPath) {
        $vpnPid = Get-Content -LiteralPath $pidPath -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($vpnPid -match '^\d+$') { Stop-Process -Id ([int]$vpnPid) -Force -ErrorAction SilentlyContinue }
    }

    $service = Get-Service -Name 'ShumeiVPN.Service' -ErrorAction SilentlyContinue
    if ($service) {
        Stop-Service -Name 'ShumeiVPN.Service' -Force -ErrorAction SilentlyContinue
        & sc.exe delete 'ShumeiVPN.Service' 2>$null | Out-Null
    }

    Get-CimInstance Win32_Process -ErrorAction SilentlyContinue |
        Where-Object { $_.ExecutablePath -and $_.ExecutablePath.StartsWith($root, [StringComparison]::OrdinalIgnoreCase) } |
        ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }

    $shell = New-Object -ComObject WScript.Shell
    $shortcutRoots = @(
        [Environment]::GetFolderPath('CommonDesktopDirectory'),
        (Join-Path ([Environment]::GetFolderPath('CommonStartMenu')) 'Programs')
    )
    $shortcutDirectories = New-Object System.Collections.Generic.List[string]
    foreach ($shortcutRoot in $shortcutRoots) {
        Get-ChildItem -LiteralPath $shortcutRoot -Filter '*.lnk' -File -Recurse -ErrorAction SilentlyContinue | ForEach-Object {
            try {
                $shortcut = $shell.CreateShortcut($_.FullName)
                if (($shortcut.TargetPath -and $shortcut.TargetPath.StartsWith($root, [StringComparison]::OrdinalIgnoreCase)) -or
                    ($shortcut.Arguments -and $shortcut.Arguments.IndexOf($root, [StringComparison]::OrdinalIgnoreCase) -ge 0)) {
                    if (-not $shortcutDirectories.Contains($_.DirectoryName)) { $shortcutDirectories.Add($_.DirectoryName) }
                    Remove-Item -LiteralPath $_.FullName -Force -ErrorAction SilentlyContinue
                }
            } catch {}
        }
    }
    foreach ($directory in $shortcutDirectories | Sort-Object -Descending) {
        if ($directory -and -not (Get-ChildItem -LiteralPath $directory -Force -ErrorAction SilentlyContinue)) {
            Remove-Item -LiteralPath $directory -Force -ErrorAction SilentlyContinue
        }
    }
    Remove-Item -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\ShumeiVPN' -Recurse -Force -ErrorAction SilentlyContinue
    & schtasks.exe /Delete /TN 'ShumeiVPN' /F 2>$null | Out-Null
    Remove-Item -LiteralPath $root -Recurse -Force

    if ($RemoveUserData) {
        Remove-Item -LiteralPath (Join-Path $env:ProgramData 'ShumeiVPN') -Recurse -Force -ErrorAction SilentlyContinue
    }

    [Windows.Forms.MessageBox]::Show('ShumeiVPN was successfully uninstalled.', 'Uninstall ShumeiVPN', 'OK', 'Information') | Out-Null
} catch {
    [Windows.Forms.MessageBox]::Show("Uninstall did not complete:`r`n`r`n$($_.Exception.Message)", 'Uninstall ShumeiVPN', 'OK', 'Error') | Out-Null
    exit 1
} finally {
    if ($PSCommandPath -like (Join-Path $env:TEMP 'Uninstall-ShumeiVPN-*')) {
        Remove-Item -LiteralPath $PSCommandPath -Force -ErrorAction SilentlyContinue
    }
}
