[CmdletBinding()]
param([ValidateSet('production', 'sandbox')][string]$Environment = 'production')
. (Join-Path $PSScriptRoot 'Backend.Common.ps1')
Assert-PrivateBackendWindows
$node = Get-PrivateBackendNode
$directory = Get-PrivateBackendDirectory $Environment
$lock = Enter-PrivateBackendLock $Environment
$process = $null
try {
    $configuration = Read-PrivateBackendConfiguration $directory
    if ($configuration.Environment -ne $Environment) { throw 'Configuration environment mismatch.' }
    $server = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\server.mjs'))
    if (-not (Test-Path -LiteralPath $server -PathType Leaf)) { throw 'The backend server file is missing. Keep the complete backend folder together.' }
    $start = New-Object Diagnostics.ProcessStartInfo
    $start.FileName = $node
    $start.Arguments = '"' + $server + '"'
    $start.WorkingDirectory = [IO.Path]::GetDirectoryName($server)
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $false
    foreach ($name in @('NODE_OPTIONS', 'NODE_TLS_REJECT_UNAUTHORIZED')) { $start.EnvironmentVariables.Remove($name) }
    $values = @{
        PLAID_CLIENT_ID = $configuration.ClientId; PLAID_SECRET = $configuration.PlaidSecret; PLAID_ENV = $configuration.Environment
        CASHFLOW_PAIRING_KEY = $configuration.PairingKey; CASHFLOW_VAULT_KEY = $configuration.VaultKey
        CASHFLOW_BACKEND_DATA = $directory; CASHFLOW_BIND = '127.0.0.1'; CASHFLOW_TLS_PROXY = 'false'; PORT = [string]$configuration.Port
    }
    foreach ($entry in $values.GetEnumerator()) { $start.EnvironmentVariables[$entry.Key] = $entry.Value }
    Write-Host "Starting your private $Environment backend at http://127.0.0.1:$($configuration.Port)"
    Write-Host 'Keep this window open while syncing. Press Ctrl+C here to stop cleanly.'
    $process = [Diagnostics.Process]::Start($start)
    foreach ($name in @($values.Keys)) { $start.EnvironmentVariables.Remove($name) }
    $values.Clear(); $configuration = $null
    $process.WaitForExit()
    if ($process.ExitCode -ne 0) { throw 'The backend stopped with an error. Read the message above; saved configuration and bank data were kept.' }
} finally {
    if ($null -ne $process) { $process.Dispose() }
    $lock.ReleaseMutex(); $lock.Dispose()
}
