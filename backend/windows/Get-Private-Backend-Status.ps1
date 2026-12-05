[CmdletBinding()]
param([ValidateSet('production', 'sandbox')][string]$Environment = 'production')
. (Join-Path $PSScriptRoot 'Backend.Common.ps1')
Assert-PrivateBackendWindows
$configuration = Read-PrivateBackendConfiguration (Get-PrivateBackendDirectory $Environment)
try {
    if ($configuration.Environment -ne $Environment) { throw 'Configuration environment mismatch.' }
    $uri = "http://127.0.0.1:$($configuration.Port)/v1/status"
    $status = Invoke-RestMethod -Uri $uri -Method Get -Headers @{Authorization = "Bearer $($configuration.PairingKey)"} -TimeoutSec 5 -UseBasicParsing
    if ($status.version -ne 1 -or $status.provider -ne 'plaid' -or $status.environment -ne $Environment) { throw 'Unexpected backend protocol.' }
    Write-Host "Running: $Environment, $($status.connections) saved bank connection(s), http://127.0.0.1:$($configuration.Port)"
} catch { throw 'The configured backend is not responding correctly. Start it in another PowerShell window and check its messages.' }
finally { $configuration = $null }
