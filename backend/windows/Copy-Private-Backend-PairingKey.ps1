[CmdletBinding()]
param([ValidateSet('production', 'sandbox')][string]$Environment = 'production')
. (Join-Path $PSScriptRoot 'Backend.Common.ps1')
Assert-PrivateBackendWindows
$configuration = Read-PrivateBackendConfiguration (Get-PrivateBackendDirectory $Environment)
try {
    if ($configuration.Environment -ne $Environment) { throw 'Configuration environment mismatch.' }
    Set-Clipboard -Value $configuration.PairingKey
    Write-Host 'Pairing key copied. Paste it into the app, then clear your clipboard and any clipboard-history entry.'
    Write-Host "Use backend URL: http://127.0.0.1:$($configuration.Port)"
    Write-Host 'Treat this key like a password: it gives access to all connections on this private backend.'
} finally { $configuration = $null }
