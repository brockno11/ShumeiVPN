using System;
using System.Diagnostics;
using System.IO;
using System.Reflection;
using System.Threading;
using System.Windows.Forms;

[assembly: AssemblyTitle("数美VPN")]
[assembly: AssemblyDescription("数美VPN desktop client, built on OpenVPN Community")]
[assembly: AssemblyCompany("Shumei")]
[assembly: AssemblyProduct("数美VPN")]
[assembly: AssemblyVersion("1.0.1.0")]
[assembly: AssemblyFileVersion("1.0.1.0")]

internal static class ShumeiVpnLauncher
{
    private const string ActivationEventName = @"Global\ShumeiVPN.Desktop.Activate.v1";

    private static bool TryActivateExistingInstance()
    {
        try
        {
            using (EventWaitHandle activationEvent = EventWaitHandle.OpenExisting(ActivationEventName))
            {
                activationEvent.Set();
                return true;
            }
        }
        catch (WaitHandleCannotBeOpenedException)
        {
            return false;
        }
        catch (UnauthorizedAccessException)
        {
            // The elevated PowerShell process will retry the activation signal.
            return false;
        }
    }

    [STAThread]
    private static void Main(string[] args)
    {
        if (TryActivateExistingInstance())
        {
            return;
        }

        string appRoot = AppDomain.CurrentDomain.BaseDirectory;
        string scriptPath = Path.Combine(appRoot, "ShumeiVPN.ps1");

        if (!File.Exists(scriptPath))
        {
            MessageBox.Show(
                "ShumeiVPN script was not found:\n" + scriptPath,
                "数美VPN",
                MessageBoxButtons.OK,
                MessageBoxIcon.Error);
            return;
        }

        string forwarded = "";
        foreach (string arg in args)
        {
            forwarded += " \"" + arg.Replace("\"", "\\\"") + "\"";
        }

        var startInfo = new ProcessStartInfo
        {
            FileName = "powershell.exe",
            Arguments = "-STA -WindowStyle Hidden -NoProfile -ExecutionPolicy Bypass -File \"" + scriptPath + "\"" + forwarded,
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
                "数美VPN",
                MessageBoxButtons.OK,
                MessageBoxIcon.Error);
        }
    }
}
