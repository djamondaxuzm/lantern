# Synthetic DPAPI/atomic-file checks only. Does not run setup prompts, read the
# user's backend configuration, change clipboard contents or contact Plaid.
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '..\windows\Backend.Common.ps1')
Assert-PrivateBackendWindows
$base = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\')
$directory = Join-Path $base ('cashflow-backend-setup-test-' + [Guid]::NewGuid().ToString('N'))
function Assert-Test([bool]$Condition, [string]$Message) { if (-not $Condition) { throw $Message } }
try {
    Initialize-PrivateBackendDirectory $directory
    $configuration = [pscustomobject]@{Version = 1; Environment = 'sandbox'; ClientId = 'synthetic-client-id'; PlaidSecret = 'synthetic-plaids-secret-only'; PairingKey = New-PrivateBackendKey; VaultKey = New-PrivateBackendKey; Port = 8788}
    Assert-Test ($configuration.PairingKey -ne $configuration.VaultKey) 'Keys must be independently generated.'
    Write-PrivateBackendConfiguration $directory $configuration
    $file = Join-Path $directory 'config.dpapi'
    $bytes = [IO.File]::ReadAllBytes($file)
    Assert-Test (-not [Text.Encoding]::UTF8.GetString($bytes).Contains($configuration.PlaidSecret)) 'Plaintext secret leaked to disk.'
    $loaded = Read-PrivateBackendConfiguration $directory
    Assert-Test ($loaded.PlaidSecret -eq $configuration.PlaidSecret -and $loaded.VaultKey -eq $configuration.VaultKey) 'DPAPI roundtrip failed.'
    $configuration.PlaidSecret = 'another-synthetic-secret-only'
    Write-PrivateBackendConfiguration $directory $configuration
    $loaded = Read-PrivateBackendConfiguration $directory
    Assert-Test ($loaded.PlaidSecret -eq $configuration.PlaidSecret -and $loaded.PairingKey -eq $configuration.PairingKey) 'Atomic credential update lost keys.'
    $before = [Convert]::ToBase64String([IO.File]::ReadAllBytes($file))
    $configuration.Version = 2
    $refused = $false
    try { Write-PrivateBackendConfiguration $directory $configuration } catch { $refused = $true }
    Assert-Test $refused 'Incompatible configuration must be refused.'
    Assert-Test ([Convert]::ToBase64String([IO.File]::ReadAllBytes($file)) -eq $before) 'Failed write changed saved configuration.'
    $corrupted = [IO.File]::ReadAllBytes($file)
    $corrupted[$corrupted.Length - 1] = $corrupted[$corrupted.Length - 1] -bxor 1
    [IO.File]::WriteAllBytes($file, $corrupted)
    $refused = $false
    try { [void](Read-PrivateBackendConfiguration $directory) } catch { $refused = $true }
    Assert-Test $refused 'Corrupted DPAPI data must be refused.'
    Assert-Test ([Convert]::ToBase64String([IO.File]::ReadAllBytes($file)) -eq [Convert]::ToBase64String($corrupted)) 'Corruption was silently reset.'
    Assert-Test (@(Get-ChildItem -LiteralPath $directory -Filter '*.tmp').Count -eq 0) 'A temporary configuration file was left behind.'
    Write-Output 'PASS: Windows setup DPAPI roundtrip, independent keys, atomic rotation, schema refusal and corruption preservation.'
} finally {
    $resolved = [IO.Path]::GetFullPath($directory)
    if ([IO.Path]::GetDirectoryName($resolved).TrimEnd('\') -ne $base -or -not [IO.Path]::GetFileName($resolved).StartsWith('cashflow-backend-setup-test-')) { throw 'Refusing cleanup outside the owned temporary test directory.' }
    if (Test-Path -LiteralPath $resolved) { Remove-Item -LiteralPath $resolved -Recurse -Force }
}
