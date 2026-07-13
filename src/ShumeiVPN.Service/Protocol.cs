using System;
using System.Collections.Generic;

namespace ShumeiVPN.ServiceHost
{
    internal sealed class ServiceRequest
    {
        public string Id { get; set; }
        public string Command { get; set; }
        public string Profile { get; set; }
    }

    internal sealed class ServiceResponse
    {
        public ServiceResponse()
        {
            Profiles = new string[0];
        }

        public string Id { get; set; }
        public bool Ok { get; set; }
        public string Message { get; set; }
        public string State { get; set; }
        public int Pid { get; set; }
        public string Profile { get; set; }
        public string EngineVersion { get; set; }
        public string[] Profiles { get; set; }
        public string TimestampUtc { get; set; }

        public static ServiceResponse Error(ServiceRequest request, string message)
        {
            return new ServiceResponse
            {
                Id = request == null ? null : request.Id,
                Ok = false,
                Message = message,
                State = "Failed",
                TimestampUtc = DateTime.UtcNow.ToString("o")
            };
        }
    }

    internal sealed class EngineStatus
    {
        public string State { get; set; }
        public int Pid { get; set; }
        public string Profile { get; set; }
        public string Message { get; set; }
        public string EngineVersion { get; set; }
    }
}
