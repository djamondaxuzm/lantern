[CmdletBinding()]
param(
    [ValidateSet('production', 'sandbox')][string]$Environment = 'production',
    [ValidateRange(1024, 65535)][int]$Port = 8787,
    [switch]$UpdatePlaidSecret
)
. (Join-Path $PSScriptRoot 'Backend.Common.ps1')
Assert-PrivateBackendWindows
[void](Get-PrivateBackendNode)
$directory = Get-PrivateBackendDirectory $Environment
$lock = Enter-PrivateBackendLock $Environment
$secret = $null
try {
    $file = Join-Path $directory 'config.dpapi'
    if (Test-Path -LiteralPath $file) {
        if (-not $UpdatePlaidSecret) {
            Write-Host 'This environment is already configured. Its keys and bank connections were kept.'
            Write-Host 'Run Start-Private-Backend.ps1, or use -UpdatePlaidSecret to rotate only your Plaid secret while stopped.'
            return
        }
        $configuration = Read-PrivateBackendConfiguration $directory
        if ($configuration.Environment -ne $Environment) { throw 'Configuration environment mismatch.' }
        if ($PSBoundParameters.ContainsKey('Port') -and $Port -ne $configuration.Port) { throw 'Secret rotation does not change the existing port.' }
    } else {
        if ($UpdatePlaidSecret) { throw 'There is no existing configuration to update.' }
        if (Test-Path -LiteralPath (Join-Path $directory 'bank-credentials.enc')) { throw 'An encrypted bank vault already exists but its protected configuration is missing. Restore the existing configuration; generating new keys would not recover those connections.' }
        if (-not $PSBoundParameters.ContainsKey('Port')) { $Port = if ($Environment -eq 'sandbox') { 8788 } else { 8787 } }
        $clientId = (Read-Host 'Plaid client_id (from your own Plaid dashboard)').Trim()
        if ($clientId -notmatch '^[A-Za-z0-9_-]{10,256}$') { throw 'The Plaid client_id has an unexpected format.' }
        $configuration = [pscustomobject]@{Version = 1; Environment = $Environment; ClientId = $clientId; PlaidSecret = ''; PairingKey = New-PrivateBackendKey; VaultKey = New-PrivateBackendKey; Port = $Port}
    }
    $secret = Read-Host "Plaid $Environment secret (hidden; never paste this into chat)" -AsSecureString
    $configuration.PlaidSecret = ConvertFrom-PrivateBackendSecureString $secret
    Assert-PrivateBackendConfiguration $configuration
    Initialize-PrivateBackendDirectory $directory
    Write-PrivateBackendConfiguration $directory $configuration
    Write-Host "Protected configuration saved for $Environment under $directory"
    Write-Host "Backend URL on this PC: http://127.0.0.1:$($configuration.Port)"
    Write-Host 'No bank request was made. Start the backend, then copy its pairing key with Copy-Private-Backend-PairingKey.ps1.'
} finally {
    if ($null -ne $secret) { $secret.Dispose() }
    if (Get-Variable configuration -ErrorAction SilentlyContinue) { $configuration = $null }
    $lock.ReleaseMutex(); $lock.Dispose()
}
