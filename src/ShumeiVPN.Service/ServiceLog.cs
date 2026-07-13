using System;
using System.IO;
using System.Text;

namespace ShumeiVPN.ServiceHost
{
    internal sealed class ServiceLog
    {
        private readonly object _sync = new object();
        private readonly string _path;

        public ServiceLog(string path)
        {
            _path = path;
            Directory.CreateDirectory(Path.GetDirectoryName(path));
        }

        public void Info(string message)
        {
            Write("INFO", message);
        }

        public void Error(string message)
        {
            Write("ERROR", message);
        }

        private void Write(string level, string message)
        {
            string safe = (message ?? string.Empty).Replace("\r", " ").Replace("\n", " ");
            string line = string.Format("{0:o} [{1}] {2}{3}", DateTime.UtcNow, level, safe, Environment.NewLine);
            lock (_sync)
            {
                File.AppendAllText(_path, line, new UTF8Encoding(false));
            }
        }
    }
}
