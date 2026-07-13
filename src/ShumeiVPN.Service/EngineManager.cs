using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;

namespace ShumeiVPN.ServiceHost
{
    internal sealed class EngineManager : IDisposable
    {
        private const string ExpectedEngineSha256 = "49FF9582D272BC72F39DAB8D34E092508D6900557C6D5309C118B26B7033394F";
        private static readonly Regex ProfileNamePattern = new Regex("^[A-Za-z0-9._-]{1,128}$", RegexOptions.CultureInvariant);
        private static readonly HashSet<string> BlockedDirectives = new HashSet<string>(StringComparer.OrdinalIgnoreCase)
        {
            "auth-user-pass-verify", "cd", "chroot", "client-connect", "client-disconnect",
            "config", "daemon", "down", "engine", "ipchange", "learn-address", "log",
            "log-append", "management", "management-client", "management-client-auth",
            "management-external-cert", "management-external-key", "management-query-passwords",
            "management-query-proxy", "management-query-remote", "plugin", "providers",
            "pkcs11-providers", "route-pre-down", "route-up", "script-security", "service",
            "status", "tls-crypt-v2-verify", "tls-verify", "tmp-dir", "up", "writepid"
        };

        private readonly object _sync = new object();
        private readonly string _enginePath;
        private readonly string _profileDirectory;
        private readonly string _logDirectory;
        private readonly string _runDirectory;
        private readonly string _pidPath;
        private readonly ServiceLog _log;
        private Process _process;
        private string _activeProfile;
        private string _state = "Stopped";
        private string _lastMessage = "Engine is stopped.";

        public EngineManager(string appRoot, ServiceLog log)
        {
            _enginePath = Path.Combine(appRoot, "runtime", "openvpn", "2.7.5", "bin", "openvpn.exe");
            string dataRoot = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData), "ShumeiVPN");
            _profileDirectory = Path.Combine(dataRoot, "profiles");
            _logDirectory = Path.Combine(dataRoot, "logs");
            _runDirectory = Path.Combine(dataRoot, "run");
            _pidPath = Path.Combine(_runDirectory, "openvpn.pid");
            _log = log;
            Directory.CreateDirectory(_profileDirectory);
            Directory.CreateDirectory(_logDirectory);
            Directory.CreateDirectory(_runDirectory);
            AttachExistingProcess();
        }

        public string[] ListProfiles()
        {
            if (!Directory.Exists(_profileDirectory))
            {
                return new string[0];
            }
            string[] files = Directory.GetFiles(_profileDirectory, "*.ovpn", SearchOption.TopDirectoryOnly);
            string[] names = new string[files.Length];
            for (int i = 0; i < files.Length; i++)
            {
                names[i] = Path.GetFileNameWithoutExtension(files[i]);
            }
            Array.Sort(names, StringComparer.OrdinalIgnoreCase);
            return names;
        }

        public EngineStatus GetStatus()
        {
            lock (_sync)
            {
                RefreshExitedProcess();
                return CreateStatus();
            }
        }

        public EngineStatus Connect(string profile, bool restart)
        {
            ValidateProfileName(profile);
            string configPath = Path.Combine(_profileDirectory, profile + ".ovpn");
            if (!File.Exists(configPath))
            {
                throw new FileNotFoundException("VPN profile was not found.", configPath);
            }
            ValidateEngine();
            ValidateProfile(configPath);

            lock (_sync)
            {
                RefreshExitedProcess();
                if (_process != null && !restart && string.Equals(_activeProfile, profile, StringComparison.OrdinalIgnoreCase))
                {
                    return CreateStatus();
                }
                StopInternal();

                string logPath = Path.Combine(_logDirectory, profile + ".log");
                File.WriteAllText(logPath, string.Empty, new UTF8Encoding(false));
                string arguments = string.Format(
                    CultureInfo.InvariantCulture,
                    "--cd {0} --config {1} --log-append {2} --writepid {3} --auth-nocache",
                    Quote(_profileDirectory), Quote(configPath), Quote(logPath), Quote(_pidPath));

                ProcessStartInfo startInfo = new ProcessStartInfo
                {
                    FileName = _enginePath,
                    Arguments = arguments,
                    WorkingDirectory = _profileDirectory,
                    UseShellExecute = false,
                    CreateNoWindow = true,
                    WindowStyle = ProcessWindowStyle.Hidden
                };

                _state = "Starting";
                _lastMessage = "Starting private OpenVPN engine.";
                _activeProfile = profile;
                _process = Process.Start(startInfo);
                if (_process == null)
                {
                    _state = "Failed";
                    throw new InvalidOperationException("The OpenVPN process could not be started.");
                }
                _process.EnableRaisingEvents = true;
                _process.Exited += OnProcessExited;
                File.WriteAllText(_pidPath, _process.Id.ToString(CultureInfo.InvariantCulture), Encoding.ASCII);
                _state = "Running";
                _lastMessage = "Private OpenVPN engine is running.";
                _log.Info(string.Format(CultureInfo.InvariantCulture, "Started OpenVPN PID {0} for profile {1}.", _process.Id, profile));
                return CreateStatus();
            }
        }

        public EngineStatus Disconnect()
        {
            lock (_sync)
            {
                StopInternal();
                return CreateStatus();
            }
        }

        public void Dispose()
        {
            lock (_sync)
            {
                StopInternal();
            }
        }

        private void AttachExistingProcess()
        {
            lock (_sync)
            {
                if (!File.Exists(_pidPath))
                {
                    return;
                }
                try
                {
                    int pid = int.Parse(File.ReadAllText(_pidPath).Trim(), CultureInfo.InvariantCulture);
                    Process candidate = Process.GetProcessById(pid);
                    if (!string.Equals(candidate.ProcessName, "openvpn", StringComparison.OrdinalIgnoreCase))
                    {
                        throw new InvalidOperationException("PID does not belong to OpenVPN.");
                    }
                    try
                    {
                        if (!string.Equals(Path.GetFullPath(candidate.MainModule.FileName), Path.GetFullPath(_enginePath), StringComparison.OrdinalIgnoreCase))
                        {
                            throw new InvalidOperationException("PID belongs to a different OpenVPN binary.");
                        }
                    }
                    catch (System.ComponentModel.Win32Exception)
                    {
                        throw new InvalidOperationException("Unable to validate existing OpenVPN process path.");
                    }
                    _process = candidate;
                    _process.EnableRaisingEvents = true;
                    _process.Exited += OnProcessExited;
                    _state = "Running";
                    _lastMessage = "Attached to an existing private OpenVPN process.";
                    _log.Info(string.Format(CultureInfo.InvariantCulture, "Attached to OpenVPN PID {0}.", pid));
                }
                catch (Exception ex)
                {
                    TryDeletePidFile();
                    _log.Error("Discarded stale PID file: " + ex.Message);
                }
            }
        }

        private void StopInternal()
        {
            RefreshExitedProcess();
            if (_process != null)
            {
                int pid = _process.Id;
                _state = "Stopping";
                try
                {
                    _process.Kill();
                    _process.WaitForExit(10000);
                    _log.Info(string.Format(CultureInfo.InvariantCulture, "Stopped OpenVPN PID {0}.", pid));
                }
                catch (Exception ex)
                {
                    _log.Error(string.Format(CultureInfo.InvariantCulture, "Failed to stop OpenVPN PID {0}: {1}", pid, ex.Message));
                }
                finally
                {
                    _process.Dispose();
                    _process = null;
                }
            }
            TryDeletePidFile();
            _activeProfile = null;
            _state = "Stopped";
            _lastMessage = "Engine is stopped.";
        }

        private void OnProcessExited(object sender, EventArgs args)
        {
            lock (_sync)
            {
                Process exited = sender as Process;
                int exitCode = -1;
                try { exitCode = exited.ExitCode; } catch { }
                if (_process == exited)
                {
                    _process.Dispose();
                    _process = null;
                    TryDeletePidFile();
                    _state = exitCode == 0 ? "Stopped" : "Failed";
                    _lastMessage = "OpenVPN exited with code " + exitCode.ToString(CultureInfo.InvariantCulture) + ".";
                    _log.Info(_lastMessage);
                }
            }
        }

        private void RefreshExitedProcess()
        {
            if (_process != null)
            {
                try
                {
                    if (_process.HasExited)
                    {
                        OnProcessExited(_process, EventArgs.Empty);
                    }
                }
                catch
                {
                    _process = null;
                    TryDeletePidFile();
                    _state = "Failed";
                    _lastMessage = "Lost access to the OpenVPN process.";
                }
            }
        }

        private EngineStatus CreateStatus()
        {
            int pid = 0;
            if (_process != null)
            {
                try { pid = _process.Id; } catch { }
            }
            return new EngineStatus
            {
                State = _state,
                Pid = pid,
                Profile = _activeProfile,
                Message = _lastMessage,
                EngineVersion = "OpenVPN Community 2.7.5 / b25bb2a"
            };
        }

        private void ValidateEngine()
        {
            if (!File.Exists(_enginePath))
            {
                throw new FileNotFoundException("The bundled OpenVPN engine is missing.", _enginePath);
            }
            string actual;
            using (SHA256 sha = SHA256.Create())
            using (FileStream stream = File.OpenRead(_enginePath))
            {
                actual = BitConverter.ToString(sha.ComputeHash(stream)).Replace("-", string.Empty);
            }
            if (!string.Equals(actual, ExpectedEngineSha256, StringComparison.OrdinalIgnoreCase))
            {
                throw new InvalidDataException("The bundled OpenVPN engine failed integrity validation.");
            }
        }

        private static void ValidateProfileName(string profile)
        {
            if (string.IsNullOrWhiteSpace(profile) || !ProfileNamePattern.IsMatch(profile))
            {
                throw new ArgumentException("Invalid VPN profile name.");
            }
        }

        private static void ValidateProfile(string configPath)
        {
            bool inlineBlock = false;
            int lineNumber = 0;
            foreach (string originalLine in File.ReadLines(configPath))
            {
                lineNumber++;
                string line = originalLine.Trim();
                if (line.StartsWith("<", StringComparison.Ordinal) && line.EndsWith(">", StringComparison.Ordinal))
                {
                    inlineBlock = !line.StartsWith("</", StringComparison.Ordinal);
                    continue;
                }
                if (inlineBlock || line.Length == 0 || line.StartsWith("#", StringComparison.Ordinal) || line.StartsWith(";", StringComparison.Ordinal))
                {
                    continue;
                }
                string directive = line.Split(new[] { ' ', '\t' }, 2, StringSplitOptions.RemoveEmptyEntries)[0].TrimStart('-');
                if (BlockedDirectives.Contains(directive))
                {
                    throw new InvalidDataException(string.Format(CultureInfo.InvariantCulture, "Profile directive '{0}' is blocked for service mode (line {1}).", directive, lineNumber));
                }
            }
        }

        private void TryDeletePidFile()
        {
            try
            {
                if (File.Exists(_pidPath)) { File.Delete(_pidPath); }
            }
            catch { }
        }

        private static string Quote(string value)
        {
            return "\"" + value.Replace("\"", "\\\"") + "\"";
        }
    }
}
