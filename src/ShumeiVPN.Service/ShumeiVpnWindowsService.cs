using System;
using System.IO;
using System.ServiceProcess;

namespace ShumeiVPN.ServiceHost
{
    internal sealed class ShumeiVpnWindowsService : ServiceBase
    {
        public const string InternalServiceName = "ShumeiVPN.Service";
        private ServiceLog _log;
        private EngineManager _engine;
        private PipeServer _pipe;

        public ShumeiVpnWindowsService()
        {
            ServiceName = InternalServiceName;
            CanStop = true;
            CanShutdown = true;
            AutoLog = false;
        }

        protected override void OnStart(string[] args)
        {
            StartCore();
        }

        protected override void OnStop()
        {
            StopCore();
        }

        protected override void OnShutdown()
        {
            StopCore();
            base.OnShutdown();
        }

        internal void DebugStart()
        {
            StartCore();
        }

        internal void DebugStop()
        {
            StopCore();
        }

        private void StartCore()
        {
            string appRoot = AppDomain.CurrentDomain.BaseDirectory.TrimEnd(Path.DirectorySeparatorChar);
            string dataRoot = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData), "ShumeiVPN");
            _log = new ServiceLog(Path.Combine(dataRoot, "logs", "service.log"));
            _log.Info("ShumeiVPN.Service 1.0.2 starting from " + appRoot + ".");
            _engine = new EngineManager(appRoot, _log);
            _pipe = new PipeServer(HandleRequest, _log);
            _pipe.Start();
            _log.Info("ShumeiVPN.Service started.");
        }

        private void StopCore()
        {
            if (_log != null) { _log.Info("ShumeiVPN.Service stopping."); }
            if (_pipe != null) { _pipe.Dispose(); _pipe = null; }
            if (_engine != null) { _engine.Dispose(); _engine = null; }
            if (_log != null) { _log.Info("ShumeiVPN.Service stopped."); }
        }

        private ServiceResponse HandleRequest(ServiceRequest request)
        {
            if (request == null || string.IsNullOrWhiteSpace(request.Command))
            {
                return ServiceResponse.Error(request, "A command is required.");
            }
            try
            {
                string command = request.Command.Trim().ToLowerInvariant();
                EngineStatus status;
                if (command == "ping" || command == "status")
                {
                    status = _engine.GetStatus();
                }
                else if (command == "connect")
                {
                    status = _engine.Connect(request.Profile, false);
                }
                else if (command == "reconnect")
                {
                    status = _engine.Connect(request.Profile, true);
                }
                else if (command == "disconnect")
                {
                    status = _engine.Disconnect();
                }
                else if (command == "list-profiles")
                {
                    status = _engine.GetStatus();
                }
                else
                {
                    return ServiceResponse.Error(request, "Unsupported command: " + request.Command);
                }

                return new ServiceResponse
                {
                    Id = request.Id,
                    Ok = true,
                    Message = status.Message,
                    State = status.State,
                    Pid = status.Pid,
                    Profile = status.Profile,
                    EngineVersion = status.EngineVersion,
                    Profiles = command == "list-profiles" ? _engine.ListProfiles() : new string[0],
                    TimestampUtc = DateTime.UtcNow.ToString("o")
                };
            }
            catch (Exception ex)
            {
                _log.Error("Command failed: " + ex.Message);
                return ServiceResponse.Error(request, ex.Message);
            }
        }
    }
}
