using System;
using System.ComponentModel;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.IO.Compression;
using System.Reflection;
using System.Security.Principal;
using System.Windows.Forms;
using Microsoft.Win32;

namespace ShumeiVPN.Setup
{
    internal static class Program
    {
        internal const string PayloadResource = "ShumeiVPN.Payload.zip";
        internal const string MarkResource = "ShumeiVPN.Setup.Mark.png";

        [STAThread]
        private static void Main()
        {
            Application.EnableVisualStyles();
            Application.SetCompatibleTextRenderingDefault(false);
            if (!IsAdministrator())
            {
                MessageBox.Show("安装数美VPN需要管理员权限。请确认 Windows 权限提示后重试。", "数美VPN 安装", MessageBoxButtons.OK, MessageBoxIcon.Warning);
                return;
            }
            Application.Run(new SetupForm());
        }

        private static bool IsAdministrator()
        {
            WindowsIdentity identity = WindowsIdentity.GetCurrent();
            WindowsPrincipal principal = new WindowsPrincipal(identity);
            return principal.IsInRole(WindowsBuiltInRole.Administrator);
        }
    }

    internal sealed class InstallOptions
    {
        internal string TargetDirectory;
        internal bool DesktopShortcut;
        internal bool LaunchAfterInstall;
    }

    internal sealed class InstallProgress
    {
        internal int Percent;
        internal string Text;
    }

    internal sealed class SetupForm : Form
    {
        private readonly Color Blue = Color.FromArgb(35, 92, 204);
        private readonly Color Ink = Color.FromArgb(20, 28, 40);
        private readonly Color Muted = Color.FromArgb(86, 98, 116);
        private readonly Color Line = Color.FromArgb(214, 224, 236);
        private readonly TextBox targetBox;
        private readonly Button browseButton;
        private readonly Button installButton;
        private readonly Button closeButton;
        private readonly CheckBox desktopCheck;
        private readonly CheckBox launchCheck;
        private readonly ProgressBar progressBar;
        private readonly Label progressLabel;
        private readonly Label stateLabel;
        private readonly BackgroundWorker worker;

        internal SetupForm()
        {
            Text = "数美VPN 安装程序";
            ClientSize = new Size(720, 520);
            MinimumSize = new Size(736, 559);
            MaximumSize = new Size(736, 559);
            StartPosition = FormStartPosition.CenterScreen;
            BackColor = Color.FromArgb(244, 247, 251);
            Font = new Font("Microsoft YaHei UI", 9F);
            MaximizeBox = false;
            FormBorderStyle = FormBorderStyle.FixedDialog;
            Icon = Icon.ExtractAssociatedIcon(Application.ExecutablePath);

            Panel header = new Panel { Dock = DockStyle.Top, Height = 112, BackColor = Blue };
            Controls.Add(header);
            PictureBox mark = new PictureBox { Location = new Point(28, 27), Size = new Size(58, 58), SizeMode = PictureBoxSizeMode.Zoom, BackColor = Color.Transparent };
            try
            {
                Stream imageStream = Assembly.GetExecutingAssembly().GetManifestResourceStream(Program.MarkResource);
                if (imageStream != null) mark.Image = Image.FromStream(imageStream);
            }
            catch { }
            header.Controls.Add(mark);
            header.Controls.Add(NewLabel("安装 数美VPN", 106, 24, 500, 36, 20F, true, Color.White));
            header.Controls.Add(NewLabel("独立客户端 · 内置 OpenVPN Community 2.7.5", 108, 64, 520, 24, 10F, false, Color.FromArgb(222, 232, 255)));

            Panel card = new Panel { Location = new Point(28, 136), Size = new Size(664, 292), BackColor = Color.White, BorderStyle = BorderStyle.FixedSingle };
            Controls.Add(card);
            card.Controls.Add(NewLabel("准备安装", 24, 20, 300, 30, 15F, true, Ink));
            card.Controls.Add(NewLabel("完整程序、OpenVPN引擎、驱动、许可证及对应源码将安装到以下位置。", 24, 54, 610, 24, 9F, false, Muted));
            card.Controls.Add(NewLabel("安装位置", 24, 94, 100, 22, 9F, true, Ink));

            targetBox = new TextBox { Location = new Point(24, 120), Size = new Size(520, 30), Font = new Font("Microsoft YaHei UI", 10F), Text = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), "ShumeiVPN") };
            card.Controls.Add(targetBox);
            browseButton = NewButton("浏览...", 554, 118, 82, false);
            browseButton.Click += BrowseClicked;
            card.Controls.Add(browseButton);

            desktopCheck = new CheckBox { Text = "创建桌面快捷方式", Location = new Point(24, 170), Size = new Size(190, 26), Checked = true, BackColor = Color.White };
            launchCheck = new CheckBox { Text = "安装完成后启动数美VPN", Location = new Point(230, 170), Size = new Size(230, 26), Checked = true, BackColor = Color.White };
            card.Controls.Add(desktopCheck);
            card.Controls.Add(launchCheck);

            progressBar = new ProgressBar { Location = new Point(24, 216), Size = new Size(612, 14), Style = ProgressBarStyle.Continuous, Visible = false };
            card.Controls.Add(progressBar);
            progressLabel = NewLabel("", 24, 238, 612, 22, 9F, false, Muted);
            card.Controls.Add(progressLabel);
            stateLabel = NewLabel("将自动创建开始菜单入口，并支持从 Windows“已安装的应用”卸载。", 24, 260, 612, 22, 8.5F, false, Muted);
            card.Controls.Add(stateLabel);

            installButton = NewButton("立即安装", 536, 452, 156, true);
            installButton.Click += InstallClicked;
            Controls.Add(installButton);
            closeButton = NewButton("取消", 436, 452, 88, false);
            closeButton.Click += delegate { Close(); };
            Controls.Add(closeButton);
            Controls.Add(NewLabel("安装过程中不会下载其他组件", 28, 458, 360, 22, 9F, false, Muted));

            worker = new BackgroundWorker { WorkerReportsProgress = true };
            worker.DoWork += InstallInBackground;
            worker.ProgressChanged += ProgressChanged;
            worker.RunWorkerCompleted += InstallCompleted;
        }

        private Label NewLabel(string text, int x, int y, int width, int height, float size, bool bold, Color color)
        {
            return new Label
            {
                Text = text,
                Location = new Point(x, y),
                Size = new Size(width, height),
                Font = new Font("Microsoft YaHei UI", size, bold ? FontStyle.Bold : FontStyle.Regular),
                ForeColor = color,
                BackColor = Color.Transparent,
                AutoEllipsis = true
            };
        }

        private Button NewButton(string text, int x, int y, int width, bool primary)
        {
            Button button = new Button
            {
                Text = text,
                Location = new Point(x, y),
                Size = new Size(width, 38),
                Font = new Font("Microsoft YaHei UI", 10F),
                FlatStyle = FlatStyle.Flat,
                BackColor = primary ? Blue : Color.White,
                ForeColor = primary ? Color.White : Ink,
                Cursor = Cursors.Hand
            };
            button.FlatAppearance.BorderColor = primary ? Blue : Line;
            return button;
        }

        private void BrowseClicked(object sender, EventArgs e)
        {
            using (FolderBrowserDialog dialog = new FolderBrowserDialog())
            {
                dialog.Description = "选择数美VPN安装目录";
                dialog.SelectedPath = targetBox.Text;
                dialog.ShowNewFolderButton = true;
                if (dialog.ShowDialog(this) == DialogResult.OK) targetBox.Text = dialog.SelectedPath;
            }
        }

        private void InstallClicked(object sender, EventArgs e)
        {
            string target;
            try { target = Path.GetFullPath(Environment.ExpandEnvironmentVariables(targetBox.Text.Trim())); }
            catch
            {
                MessageBox.Show("安装路径无效，请重新选择。", "数美VPN 安装", MessageBoxButtons.OK, MessageBoxIcon.Warning);
                return;
            }
            if (target.Length < 4 || Path.GetPathRoot(target).Equals(target, StringComparison.OrdinalIgnoreCase))
            {
                MessageBox.Show("不能直接安装到磁盘根目录。", "数美VPN 安装", MessageBoxButtons.OK, MessageBoxIcon.Warning);
                return;
            }

            SetInstallingState(true);
            progressBar.Visible = true;
            progressLabel.Text = "正在准备安装文件...";
            worker.RunWorkerAsync(new InstallOptions { TargetDirectory = target, DesktopShortcut = desktopCheck.Checked, LaunchAfterInstall = launchCheck.Checked });
        }

        private void SetInstallingState(bool installing)
        {
            targetBox.Enabled = !installing;
            browseButton.Enabled = !installing;
            desktopCheck.Enabled = !installing;
            launchCheck.Enabled = !installing;
            installButton.Enabled = !installing;
            closeButton.Enabled = !installing;
            ControlBox = !installing;
        }

        private void InstallInBackground(object sender, DoWorkEventArgs e)
        {
            InstallOptions options = (InstallOptions)e.Argument;
            Assembly assembly = Assembly.GetExecutingAssembly();
            Stream payload = assembly.GetManifestResourceStream(Program.PayloadResource);
            if (payload == null) throw new InvalidOperationException("安装载荷缺失，请重新下载安装程序。");

            Directory.CreateDirectory(options.TargetDirectory);
            string targetRoot = Path.GetFullPath(options.TargetDirectory).TrimEnd(Path.DirectorySeparatorChar) + Path.DirectorySeparatorChar;
            using (payload)
            using (ZipArchive archive = new ZipArchive(payload, ZipArchiveMode.Read, false))
            {
                long total = 0;
                foreach (ZipArchiveEntry item in archive.Entries) total += item.Length;
                long completed = 0;
                byte[] buffer = new byte[1024 * 128];

                foreach (ZipArchiveEntry item in archive.Entries)
                {
                    string relative = item.FullName.Replace('/', Path.DirectorySeparatorChar);
                    string destination = Path.GetFullPath(Path.Combine(options.TargetDirectory, relative));
                    if (!destination.StartsWith(targetRoot, StringComparison.OrdinalIgnoreCase)) throw new InvalidDataException("安装包包含无效路径：" + item.FullName);
                    if (String.IsNullOrEmpty(item.Name))
                    {
                        Directory.CreateDirectory(destination);
                        continue;
                    }
                    Directory.CreateDirectory(Path.GetDirectoryName(destination));
                    if (item.FullName.Equals("shumei-config.json", StringComparison.OrdinalIgnoreCase) && File.Exists(destination))
                    {
                        completed += item.Length;
                        continue;
                    }
                    using (Stream input = item.Open())
                    using (FileStream output = new FileStream(destination, FileMode.Create, FileAccess.Write, FileShare.None))
                    {
                        int read;
                        while ((read = input.Read(buffer, 0, buffer.Length)) > 0)
                        {
                            output.Write(buffer, 0, read);
                            completed += read;
                        }
                    }
                    int percent = total == 0 ? 100 : (int)Math.Min(96, completed * 96 / total);
                    worker.ReportProgress(percent, new InstallProgress { Percent = percent, Text = "正在安装：" + item.FullName });
                }
            }

            worker.ReportProgress(97, new InstallProgress { Percent = 97, Text = "正在创建数美VPN快捷方式..." });
            CreateShortcuts(options.TargetDirectory, options.DesktopShortcut);
            Directory.CreateDirectory(Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData), "ShumeiVPN", "profiles"));
            Directory.CreateDirectory(Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData), "ShumeiVPN", "logs"));
            Directory.CreateDirectory(Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData), "ShumeiVPN", "run"));
            RegisterUninstall(options.TargetDirectory);
            File.WriteAllText(Path.Combine(options.TargetDirectory, "install-location.txt"), options.TargetDirectory, System.Text.Encoding.UTF8);
            worker.ReportProgress(100, new InstallProgress { Percent = 100, Text = "数美VPN安装完成" });
            e.Result = options;
        }

        private void ProgressChanged(object sender, ProgressChangedEventArgs e)
        {
            InstallProgress progress = e.UserState as InstallProgress;
            progressBar.Value = Math.Max(0, Math.Min(100, e.ProgressPercentage));
            progressLabel.Text = progress == null ? "正在安装..." : progress.Text;
        }

        private void InstallCompleted(object sender, RunWorkerCompletedEventArgs e)
        {
            SetInstallingState(false);
            if (e.Error != null)
            {
                progressBar.Visible = false;
                progressLabel.Text = "安装失败";
                stateLabel.Text = e.Error.Message;
                stateLabel.ForeColor = Color.FromArgb(176, 50, 50);
                installButton.Text = "重试安装";
                MessageBox.Show("数美VPN安装失败：\r\n\r\n" + e.Error.Message, "数美VPN 安装", MessageBoxButtons.OK, MessageBoxIcon.Error);
                return;
            }

            InstallOptions options = (InstallOptions)e.Result;
            progressBar.Value = 100;
            progressLabel.Text = "安装完成";
            stateLabel.Text = "数美VPN已安装，可通过桌面或开始菜单启动。";
            stateLabel.ForeColor = Color.FromArgb(30, 132, 73);
            installButton.Text = "完成";
            installButton.Enabled = true;
            installButton.Click -= InstallClicked;
            installButton.Click += delegate { Close(); };
            closeButton.Visible = false;
            if (options.LaunchAfterInstall)
            {
                try { Process.Start(new ProcessStartInfo(Path.Combine(options.TargetDirectory, "ShumeiVPN.exe")) { UseShellExecute = true }); }
                catch { }
            }
        }

        private static void CreateShortcuts(string targetDirectory, bool desktopShortcut)
        {
            string executable = Path.Combine(targetDirectory, "ShumeiVPN.exe");
            string icon = Path.Combine(targetDirectory, "ShumeiVPN.ico");
            string menuDirectory = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.CommonStartMenu), "Programs", "数美VPN");
            Directory.CreateDirectory(menuDirectory);
            CreateShortcut(Path.Combine(menuDirectory, "数美VPN.lnk"), executable, targetDirectory, icon, "数美VPN客户端");
            CreateShortcut(Path.Combine(menuDirectory, "卸载 数美VPN.lnk"), "powershell.exe", targetDirectory, icon, "卸载数美VPN", "-NoProfile -ExecutionPolicy Bypass -File \"" + Path.Combine(targetDirectory, "Uninstall-ShumeiVPN.ps1") + "\"");
            string desktop = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.CommonDesktopDirectory), "数美VPN.lnk");
            if (desktopShortcut) CreateShortcut(desktop, executable, targetDirectory, icon, "数美VPN客户端");
            else if (File.Exists(desktop)) File.Delete(desktop);
        }

        private static void CreateShortcut(string shortcutPath, string targetPath, string workingDirectory, string iconPath, string description, string arguments = "")
        {
            Type shellType = Type.GetTypeFromProgID("WScript.Shell");
            object shell = Activator.CreateInstance(shellType);
            object shortcut = shellType.InvokeMember("CreateShortcut", BindingFlags.InvokeMethod, null, shell, new object[] { shortcutPath });
            Type shortcutType = shortcut.GetType();
            shortcutType.InvokeMember("TargetPath", BindingFlags.SetProperty, null, shortcut, new object[] { targetPath });
            shortcutType.InvokeMember("Arguments", BindingFlags.SetProperty, null, shortcut, new object[] { arguments });
            shortcutType.InvokeMember("WorkingDirectory", BindingFlags.SetProperty, null, shortcut, new object[] { workingDirectory });
            shortcutType.InvokeMember("IconLocation", BindingFlags.SetProperty, null, shortcut, new object[] { iconPath });
            shortcutType.InvokeMember("Description", BindingFlags.SetProperty, null, shortcut, new object[] { description });
            shortcutType.InvokeMember("Save", BindingFlags.InvokeMethod, null, shortcut, null);
        }

        private static void RegisterUninstall(string targetDirectory)
        {
            RegistryKey baseKey = RegistryKey.OpenBaseKey(RegistryHive.LocalMachine, RegistryView.Registry64);
            using (RegistryKey key = baseKey.CreateSubKey(@"SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\ShumeiVPN"))
            {
                string uninstallScript = Path.Combine(targetDirectory, "Uninstall-ShumeiVPN.ps1");
                key.SetValue("DisplayName", "数美VPN");
                key.SetValue("DisplayVersion", "1.0.2");
                key.SetValue("Publisher", "数美科技");
                key.SetValue("InstallLocation", targetDirectory);
                key.SetValue("DisplayIcon", Path.Combine(targetDirectory, "ShumeiVPN.ico"));
                key.SetValue("UninstallString", "powershell.exe -NoProfile -ExecutionPolicy Bypass -File \"" + uninstallScript + "\"");
                key.SetValue("NoModify", 1, RegistryValueKind.DWord);
                key.SetValue("NoRepair", 1, RegistryValueKind.DWord);
            }
        }
    }
}
