using System;
using System.IO;
using System.IO.Pipes;
using System.Security.AccessControl;
using System.Security.Principal;
using System.Text;
using System.Threading;
using System.Web.Script.Serialization;

namespace ShumeiVPN.ServiceHost
{
    internal sealed class PipeServer : IDisposable
    {
        public const string PipeName = "ShumeiVPN.Service.v1";
        private readonly Func<ServiceRequest, ServiceResponse> _handler;
        private readonly ServiceLog _log;
        private readonly ManualResetEvent _stopping = new ManualResetEvent(false);
        private Thread _thread;
        private NamedPipeServerStream _current;

        public PipeServer(Func<ServiceRequest, ServiceResponse> handler, ServiceLog log)
        {
            _handler = handler;
            _log = log;
        }

        public void Start()
        {
            _thread = new Thread(Run);
            _thread.IsBackground = true;
            _thread.Name = "ShumeiVPN Pipe Server";
            _thread.Start();
        }

        public void Stop()
        {
            _stopping.Set();
            lock (this)
            {
                if (_current != null)
                {
                    try { _current.Dispose(); } catch { }
                }
            }
            try
            {
                using (NamedPipeClientStream wake = new NamedPipeClientStream(".", PipeName, PipeDirection.Out))
                {
                    wake.Connect(100);
                }
            }
            catch { }
            if (_thread != null && !_thread.Join(5000))
            {
                _log.Error("Pipe server did not stop within five seconds.");
            }
        }

        public void Dispose()
        {
            Stop();
            _stopping.Dispose();
        }

        private void Run()
        {
            _log.Info("Named pipe server started: " + PipeName);
            while (!_stopping.WaitOne(0))
            {
                NamedPipeServerStream server = null;
                try
                {
                    server = CreateServer();
                    lock (this) { _current = server; }
                    server.WaitForConnection();
                    if (_stopping.WaitOne(0)) { break; }
                    ProcessClient(server);
                }
                catch (ObjectDisposedException)
                {
                    if (!_stopping.WaitOne(0)) { _log.Error("Named pipe was disposed unexpectedly."); }
                }
                catch (Exception ex)
                {
                    _log.Error("Named pipe failure: " + ex.Message);
                    Thread.Sleep(250);
                }
                finally
                {
                    lock (this) { if (_current == server) { _current = null; } }
                    if (server != null) { server.Dispose(); }
                }
            }
            _log.Info("Named pipe server stopped.");
        }

        private void ProcessClient(NamedPipeServerStream server)
        {
            JavaScriptSerializer json = new JavaScriptSerializer { MaxJsonLength = 65536 };
            string caller = "unknown";
            try { caller = server.GetImpersonationUserName(); } catch { }
            using (StreamReader reader = new StreamReader(server, new UTF8Encoding(false), false, 4096, true))
            using (StreamWriter writer = new StreamWriter(server, new UTF8Encoding(false), 4096, true))
            {
                writer.AutoFlush = true;
                string line = reader.ReadLine();
                ServiceResponse response;
                if (string.IsNullOrEmpty(line) || line.Length > 65536)
                {
                    response = ServiceResponse.Error(null, "Invalid or oversized request.");
                }
                else
                {
                    try
                    {
                        ServiceRequest request = json.Deserialize<ServiceRequest>(line);
                        _log.Info(string.Format("IPC command {0} from {1}.", request == null ? "null" : request.Command, caller));
                        response = _handler(request);
                    }
                    catch (Exception ex)
                    {
                        response = ServiceResponse.Error(null, ex.Message);
                    }
                }
                writer.WriteLine(json.Serialize(response));
            }
        }

        private static NamedPipeServerStream CreateServer()
        {
            PipeSecurity security = new PipeSecurity();
            SecurityIdentifier system = new SecurityIdentifier(WellKnownSidType.LocalSystemSid, null);
            SecurityIdentifier administrators = new SecurityIdentifier(WellKnownSidType.BuiltinAdministratorsSid, null);
            SecurityIdentifier authenticatedUsers = new SecurityIdentifier(WellKnownSidType.AuthenticatedUserSid, null);
            SecurityIdentifier network = new SecurityIdentifier(WellKnownSidType.NetworkSid, null);
            security.AddAccessRule(new PipeAccessRule(network, PipeAccessRights.FullControl, AccessControlType.Deny));
            security.AddAccessRule(new PipeAccessRule(system, PipeAccessRights.FullControl, AccessControlType.Allow));
            security.AddAccessRule(new PipeAccessRule(administrators, PipeAccessRights.FullControl, AccessControlType.Allow));
            security.AddAccessRule(new PipeAccessRule(authenticatedUsers, PipeAccessRights.ReadWrite, AccessControlType.Allow));
            return new NamedPipeServerStream(PipeName, PipeDirection.InOut, 4, PipeTransmissionMode.Byte, PipeOptions.None, 4096, 4096, security);
        }
    }
}
