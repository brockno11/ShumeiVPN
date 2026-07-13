using System;
using System.Diagnostics;
using System.IO;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Security.Principal;
using System.Text;
using System.Threading;
using System.Windows.Forms;
using System.Management.Automation;
using System.Management.Automation.Runspaces;

[assembly: AssemblyTitle("数美VPN")]
[assembly: AssemblyDescription("数美VPN desktop client, built on OpenVPN Community")]
[assembly: AssemblyCompany("Shumei")]
[assembly: AssemblyProduct("数美VPN")]
[assembly: AssemblyVersion("1.0.3.0")]
[assembly: AssemblyFileVersion("1.0.3.0")]

internal static class ShumeiVpnLauncher
{
    private const string ActivationEventName = @"Global\ShumeiVPN.Desktop.Activate.v1";
    private const string AppUserModelId = "Shumei.ShumeiVPN.Desktop";

    [DllImport("shell32.dll", SetLastError = true)]
    private static extern int SetCurrentProcessExplicitAppUserModelID([MarshalAs(UnmanagedType.LPWStr)] string appId);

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

    private static bool IsAdministrator()
    {
        using (WindowsIdentity identity = WindowsIdentity.GetCurrent())
        {
            WindowsPrincipal principal = new WindowsPrincipal(identity);
            return principal.IsInRole(WindowsBuiltInRole.Administrator);
        }
    }

    private static string QuoteWindowsArgument(string value)
    {
        if (value.Length > 0 && value.IndexOfAny(new[] { ' ', '\t', '\n', '\v', '"' }) < 0)
        {
            return value;
        }

        StringBuilder quoted = new StringBuilder("\"");
        int backslashes = 0;
        foreach (char character in value)
        {
            if (character == '\\')
            {
                backslashes++;
            }
            else if (character == '"')
            {
                quoted.Append('\\', backslashes * 2 + 1);
                quoted.Append('"');
                backslashes = 0;
            }
            else
            {
                quoted.Append('\\', backslashes);
                quoted.Append(character);
                backslashes = 0;
            }
        }
        quoted.Append('\\', backslashes * 2);
        quoted.Append('"');
        return quoted.ToString();
    }

    private static string QuotePowerShellLiteral(string value)
    {
        return "'" + value.Replace("'", "''") + "'";
    }

    private static void RelaunchElevated(string[] args)
    {
        StringBuilder forwarded = new StringBuilder();
        foreach (string arg in args)
        {
            if (forwarded.Length > 0) forwarded.Append(' ');
            forwarded.Append(QuoteWindowsArgument(arg));
        }

        Process.Start(new ProcessStartInfo
        {
            FileName = Application.ExecutablePath,
            Arguments = forwarded.ToString(),
            UseShellExecute = true,
            Verb = "runas",
            WindowStyle = ProcessWindowStyle.Normal,
            WorkingDirectory = AppDomain.CurrentDomain.BaseDirectory
        });
    }

    private static void RunHostedPowerShell(string scriptPath, string[] args)
    {
        InitialSessionState state = InitialSessionState.CreateDefault();
        using (Runspace runspace = RunspaceFactory.CreateRunspace(state))
        {
            runspace.ApartmentState = ApartmentState.STA;
            runspace.ThreadOptions = PSThreadOptions.UseCurrentThread;
            runspace.Open();

            StringBuilder invocation = new StringBuilder("& ");
            invocation.Append(QuotePowerShellLiteral(scriptPath));
            foreach (string arg in args)
            {
                invocation.Append(' ');
                invocation.Append(QuotePowerShellLiteral(arg));
            }

            using (PowerShell shell = PowerShell.Create())
            {
                shell.Runspace = runspace;
                shell.AddScript(invocation.ToString(), true);
                shell.Invoke();
            }
        }
    }

    [STAThread]
    private static void Main(string[] args)
    {
        if (TryActivateExistingInstance())
        {
            return;
        }

        if (!IsAdministrator())
        {
            try
            {
                RelaunchElevated(args);
            }
            catch (Exception ex)
            {
                MessageBox.Show(
                    "无法以管理员身份启动数美VPN：\n" + ex.Message,
                    "数美VPN",
                    MessageBoxButtons.OK,
                    MessageBoxIcon.Error);
            }
            return;
        }

        SetCurrentProcessExplicitAppUserModelID(AppUserModelId);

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

        try
        {
            RunHostedPowerShell(scriptPath, args);
        }
        catch (Exception ex)
        {
            MessageBox.Show(
                "数美VPN运行失败：\n" + ex.Message,
                "数美VPN",
                MessageBoxButtons.OK,
                MessageBoxIcon.Error);
        }
    }
}
