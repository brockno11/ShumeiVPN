[CmdletBinding()]
param(
    [ValidateSet('ping','status','list-profiles','connect','reconnect','disconnect')]
    [string]$Command = 'status',
    [string]$Profile,
    [int]$TimeoutMs = 3000
)

$ErrorActionPreference = 'Stop'
$pipe = New-Object System.IO.Pipes.NamedPipeClientStream('.', 'ShumeiVPN.Service.v1', [IO.Pipes.PipeDirection]::InOut, [IO.Pipes.PipeOptions]::None)
try {
    $pipe.Connect($TimeoutMs)
    $writer = New-Object IO.StreamWriter($pipe, (New-Object Text.UTF8Encoding($false)), 4096, $true)
    $reader = New-Object IO.StreamReader($pipe, (New-Object Text.UTF8Encoding($false)), $false, 4096, $true)
    $writer.AutoFlush = $true
    $request = [ordered]@{ Id = [Guid]::NewGuid().ToString('N'); Command = $Command }
    if ($Profile) { $request.Profile = $Profile }
    $writer.WriteLine(($request | ConvertTo-Json -Compress))
    $line = $reader.ReadLine()
    if (-not $line) { throw 'ShumeiVPN.Service returned an empty response.' }
    $line | ConvertFrom-Json
} finally {
    if ($reader) { $reader.Dispose() }
    if ($writer) { $writer.Dispose() }
    $pipe.Dispose()
}
