using System;
using System.Diagnostics;
using System.IO;
using System.Windows.Forms;

internal static class ShumeiVpnLauncher
{
    [STAThread]
    private static void Main()
    {
        string appRoot = AppDomain.CurrentDomain.BaseDirectory;
        string scriptPath = Path.Combine(appRoot, "ShumeiVPN.ps1");

        if (!File.Exists(scriptPath))
        {
            MessageBox.Show(
                "ShumeiVPN script was not found:\n" + scriptPath,
                "ShumeiVPN",
                MessageBoxButtons.OK,
                MessageBoxIcon.Error);
            return;
        }

        var startInfo = new ProcessStartInfo
        {
            FileName = "powershell.exe",
            Arguments = "-STA -WindowStyle Hidden -NoProfile -ExecutionPolicy Bypass -File \"" + scriptPath + "\"",
            UseShellExecute = true,
            Verb = "runas",
            WindowStyle = ProcessWindowStyle.Hidden,
            WorkingDirectory = Path.GetDirectoryName(scriptPath)
        };

        try
        {
            Process.Start(startInfo);
        }
        catch (Exception ex)
        {
            MessageBox.Show(
                "Failed to start ShumeiVPN:\n" + ex.Message,
                "ShumeiVPN",
                MessageBoxButtons.OK,
                MessageBoxIcon.Error);
        }
    }
}
