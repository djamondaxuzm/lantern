Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Assert-PrivateBackendWindows {
    if ($env:OS -ne 'Windows_NT') { throw 'These setup scripts require Windows and its current-user data protection.' }
    Add-Type -AssemblyName System.Security
}

function Get-PrivateBackendDirectory([string]$Environment) {
    if ([string]::IsNullOrWhiteSpace($env:LOCALAPPDATA)) { throw 'Windows LOCALAPPDATA is unavailable.' }
    return Join-Path (Join-Path $env:LOCALAPPDATA 'Cashflow\PrivateBackend') $Environment
}

function Enter-PrivateBackendLock([string]$Environment) {
    $sid = [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    $mutex = New-Object System.Threading.Mutex($false, "Local\CashflowPrivateBackend-$sid-$Environment")
    $acquired = $false
    try {
        try { $acquired = $mutex.WaitOne(0) }
        catch [System.Threading.AbandonedMutexException] { $acquired = $true }
        if (-not $acquired) { throw 'This backend is already running or being configured. Use its existing window; stop it with Ctrl+C before changing credentials.' }
        return $mutex
    } catch { $mutex.Dispose(); throw }
}

function Initialize-PrivateBackendDirectory([string]$Directory) {
    if (-not [System.IO.Path]::IsPathRooted($Directory)) { throw 'A private absolute data directory is required.' }
    if (Test-Path -LiteralPath $Directory) {
        if ((Get-Item -LiteralPath $Directory).Attributes -band [System.IO.FileAttributes]::ReparsePoint) { throw 'The private data directory cannot be a junction or symbolic link.' }
    } else { [void][System.IO.Directory]::CreateDirectory($Directory) }
    $owner = [System.Security.Principal.WindowsIdentity]::GetCurrent().User
    $system = New-Object System.Security.Principal.SecurityIdentifier('S-1-5-18')
    $acl = New-Object System.Security.AccessControl.DirectorySecurity
    $acl.SetOwner($owner)
    $acl.SetAccessRuleProtection($true, $false)
    foreach ($identity in @($owner, $system)) {
        $rule = New-Object System.Security.AccessControl.FileSystemAccessRule($identity, 'FullControl', 'ContainerInherit,ObjectInherit', 'None', 'Allow')
        $acl.AddAccessRule($rule)
    }
    Set-Acl -LiteralPath $Directory -AclObject $acl
}

function New-PrivateBackendKey {
    $bytes = New-Object byte[] 32
    $generator = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    try { $generator.GetBytes($bytes); return [Convert]::ToBase64String($bytes).TrimEnd('=').Replace('+', '-').Replace('/', '_') }
    finally { [Array]::Clear($bytes, 0, $bytes.Length); $generator.Dispose() }
}

function ConvertFrom-PrivateBackendSecureString([Security.SecureString]$Value) {
    $pointer = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($Value)
    try { return [Runtime.InteropServices.Marshal]::PtrToStringBSTR($pointer) }
    finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($pointer) }
}

function Assert-PrivateBackendConfiguration($Configuration) {
    $names = @($Configuration.PSObject.Properties.Name)
    foreach ($required in @('Version', 'Environment', 'ClientId', 'PlaidSecret', 'PairingKey', 'VaultKey', 'Port')) {
        if ($names -notcontains $required) { throw 'The protected configuration is incomplete. Existing data was not reset.' }
    }
    if ($Configuration.Version -ne 1 -or $Configuration.Environment -notin @('sandbox', 'production') -or
        $Configuration.ClientId -notmatch '^[A-Za-z0-9_-]{10,256}$' -or $Configuration.PlaidSecret -notmatch '^[A-Za-z0-9_-]{20,256}$' -or
        $Configuration.PairingKey -notmatch '^[A-Za-z0-9_-]{43}$' -or $Configuration.VaultKey -notmatch '^[A-Za-z0-9_-]{43}$' -or
        ($Configuration.Port -isnot [int] -and $Configuration.Port -isnot [long]) -or $Configuration.Port -lt 1024 -or $Configuration.Port -gt 65535) {
        throw 'The protected configuration is invalid or incompatible. Existing data was not reset.'
    }
}

function Read-PrivateBackendConfiguration([string]$Directory) {
    $file = Join-Path $Directory 'config.dpapi'
    if (-not (Test-Path -LiteralPath $file -PathType Leaf)) { throw 'Backend setup has not been completed for this environment. Run Setup-Private-Backend.ps1 first.' }
    $plain = $null
    try {
        if ((Get-Item -LiteralPath $file).Length -gt 65536) { throw 'Invalid configuration size.' }
        $entropy = [Text.Encoding]::UTF8.GetBytes('cashflow-private-backend-config:v1')
        $plain = [Security.Cryptography.ProtectedData]::Unprotect([IO.File]::ReadAllBytes($file), $entropy, [Security.Cryptography.DataProtectionScope]::CurrentUser)
        $configuration = [Text.Encoding]::UTF8.GetString($plain) | ConvertFrom-Json
        Assert-PrivateBackendConfiguration $configuration
        return $configuration
    } catch { throw 'The protected backend configuration could not be read using this Windows profile. Existing files were not changed.' }
    finally { if ($null -ne $plain) { [Array]::Clear($plain, 0, $plain.Length) } }
}

function Write-PrivateBackendConfiguration([string]$Directory, $Configuration) {
    Assert-PrivateBackendConfiguration $Configuration
    $file = Join-Path $Directory 'config.dpapi'
    $temporary = Join-Path $Directory ('.config-' + [Guid]::NewGuid().ToString('N') + '.tmp')
    $plain = [Text.Encoding]::UTF8.GetBytes(($Configuration | ConvertTo-Json -Compress))
    try {
        $entropy = [Text.Encoding]::UTF8.GetBytes('cashflow-private-backend-config:v1')
        $protected = [Security.Cryptography.ProtectedData]::Protect($plain, $entropy, [Security.Cryptography.DataProtectionScope]::CurrentUser)
        $stream = [IO.File]::Open($temporary, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
        try { $stream.Write($protected, 0, $protected.Length); $stream.Flush($true) } finally { $stream.Dispose() }
        if (Test-Path -LiteralPath $file) { [IO.File]::Replace($temporary, $file, [NullString]::Value) }
        else { [IO.File]::Move($temporary, $file) }
    } finally {
        [Array]::Clear($plain, 0, $plain.Length)
        if (Test-Path -LiteralPath $temporary) { Remove-Item -LiteralPath $temporary -Force }
    }
}

function Get-PrivateBackendNode {
    $command = Get-Command node.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($null -eq $command) { throw 'Install Node.js 24 LTS from https://nodejs.org/en/download, then open a new PowerShell window.' }
    $version = & $command.Source --version 2>$null
    if ($LASTEXITCODE -ne 0 -or $version -notmatch '^v24\.\d+\.\d+$') { throw 'These Windows scripts require Node.js 24 LTS on PATH. Install it from https://nodejs.org/en/download and open a new PowerShell window.' }
    return $command.Source
}
