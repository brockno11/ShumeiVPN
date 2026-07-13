using System;
using System.Linq;
using System.ServiceProcess;
using System.Threading;

namespace ShumeiVPN.ServiceHost
{
    internal static class Program
    {
        private static int Main(string[] args)
        {
            if (args.Any(a => string.Equals(a, "--version", StringComparison.OrdinalIgnoreCase)))
            {
                Console.WriteLine("ShumeiVPN.Service 1.0.1 / OpenVPN Community 2.7.5");
                return 0;
            }

            bool console = args.Any(a => string.Equals(a, "--console", StringComparison.OrdinalIgnoreCase));
            if (console)
            {
                return RunConsole();
            }

            ServiceBase.Run(new ServiceBase[] { new ShumeiVpnWindowsService() });
            return 0;
        }

        private static int RunConsole()
        {
            ShumeiVpnWindowsService service = new ShumeiVpnWindowsService();
            ManualResetEvent stop = new ManualResetEvent(false);
            Console.CancelKeyPress += delegate(object sender, ConsoleCancelEventArgs eventArgs)
            {
                eventArgs.Cancel = true;
                stop.Set();
            };
            service.DebugStart();
            Console.WriteLine("ShumeiVPN.Service console host is running. Press Ctrl+C to stop.");
            stop.WaitOne();
            service.DebugStop();
            stop.Dispose();
            return 0;
        }
    }
}
