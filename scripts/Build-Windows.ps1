param([switch] $SkipChecks)
. (Join-Path $PSScriptRoot 'Common.ps1')
. (Join-Path $PSScriptRoot 'Windows-Runtime.ps1')
. (Join-Path $PSScriptRoot 'Node-Runtime.ps1')
$buildTimer = [System.Diagnostics.Stopwatch]::StartNew()
Push-Location -LiteralPath $projectRoot
try {
    Invoke-FlutterChecked -FlutterArguments @('pub', 'get')
    if (-not $SkipChecks) {
        Invoke-FlutterChecked -FlutterArguments @('analyze')
        Invoke-FlutterChecked -FlutterArguments @('test')
    } else {
        Write-Host 'Reusing caller-completed checks; validation was explicitly skipped for this packaging run.'
    }
    Invoke-FlutterChecked -FlutterArguments @('build', 'windows', '--release', '--target', 'lib/main.dart')

    $release = Join-Path $projectRoot 'build\windows\x64\runner\Release'
    if (-not (Test-Path -LiteralPath (Join-Path $release 'Lantern.exe'))) {
        throw "The executable was not found in $release"
    }
    $nativeManifest = Get-Content -LiteralPath (Join-Path $release 'data\flutter_assets\NativeAssetsManifest.json') -Raw | ConvertFrom-Json
    $nativeAssets = $nativeManifest.'native-assets'.windows_x64
    $databaseAsset = $nativeAssets.'package:sqlite3/src/ffi/libsqlite3.g.dart'
    if ($databaseAsset.Count -ne 2 -or $databaseAsset[0] -ne 'absolute' -or $databaseAsset[1] -ne 'sqlcipher.dll') {
        throw 'Expected the encrypted SQLCipher database binding. Review the native assets before packaging.'
    }
    if (-not (Test-Path -LiteralPath (Join-Path $release 'sqlcipher.dll') -PathType Leaf)) {
        throw 'The required SQLCipher runtime is missing.'
    }
    $usesVanillaSqlite = @($nativeAssets.PSObject.Properties | Where-Object {
        @($_.Value | Where-Object { $_ -is [string] -and [IO.Path]::GetFileName($_) -ieq 'sqlite3.dll' }).Count -gt 0
    }).Count -gt 0
    $buildId = (Get-Date -Format 'yyyyMMdd-HHmmss') + '-' + [guid]::NewGuid().ToString('N').Substring(0, 6)
    $versionLine = Select-String -LiteralPath (Join-Path $projectRoot 'pubspec.yaml') -Pattern '^version:\s+([0-9]+\.[0-9]+\.[0-9]+)' | Select-Object -First 1
    if (-not $versionLine) { throw 'The app version could not be read from pubspec.yaml.' }
    $appVersion = $versionLine.Matches[0].Groups[1].Value
    $destination = Join-Path $projectRoot "outputs\Lantern-$appVersion-Windows-$buildId"
    New-Item -ItemType Directory -Path $destination -Force | Out-Null
    # Reused Flutter build folders can contain the old executable or probe marker.
    # Only the current application, runtime libraries and Flutter data ship.
    Copy-Item -LiteralPath (Join-Path $release 'Lantern.exe') -Destination $destination
    # An earlier plaintext build can leave sqlite3.dll behind. The native release
    # probe verified SQLCipher is loaded; retain SQLite if any current asset uses it.
    Get-ChildItem -LiteralPath $release -File -Filter '*.dll' |
        Where-Object { $_.Name -ine 'sqlite3.dll' -or $usesVanillaSqlite } |
        Copy-Item -Destination $destination
    Copy-Item -LiteralPath (Join-Path $release 'data') -Destination $destination -Recurse
    $runtime = Copy-WindowsCppRuntime -Destination $destination
    # Keep the same linked user/developer guides available offline in the ZIP.
    foreach ($document in @('README.md', 'INSTALL.md', 'USER_GUIDE.md', 'DEVELOPING.md', 'IMPLEMENTATION.md', 'MCP.md', 'AGENTS.md', 'SECURITY.md', 'BANK_SETUP.md', 'VALIDATION.md', 'PERFORMANCE.md', 'CHANGELOG.md', 'THIRD_PARTY_NOTICES.md')) {
        Copy-Item -LiteralPath (Join-Path $projectRoot $document) -Destination $destination
    }
    $patchDocsDestination = Join-Path $destination 'third_party\flutter_secure_storage_windows'
    New-Item -ItemType Directory -Path $patchDocsDestination -Force | Out-Null
    Copy-Item -LiteralPath (Join-Path $projectRoot 'third_party\flutter_secure_storage_windows\LANTERN_PATCH.md') -Destination $patchDocsDestination
    $brandingDestination = Join-Path $destination 'assets\branding'
    New-Item -ItemType Directory -Path $brandingDestination -Force | Out-Null
    Copy-Item -LiteralPath (Join-Path $projectRoot 'assets\branding\lantern-icon.png') -Destination $brandingDestination
    $backendDestination = Join-Path $destination 'backend'
    New-Item -ItemType Directory -Path $backendDestination | Out-Null
    foreach ($backendFile in @('package.json', 'server.mjs', 'managed-server.mjs', 'service.mjs', 'plaid.mjs', 'vault.mjs', 'vault-lock.mjs', 'connection-identity.mjs', 'connection-diagnostics.mjs')) {
        Copy-Item -LiteralPath (Join-Path $projectRoot "backend\$backendFile") -Destination $backendDestination
    }
    $backendScriptsDestination = Join-Path $backendDestination 'windows'
    New-Item -ItemType Directory -Path $backendScriptsDestination | Out-Null
    foreach ($backendScript in @('Backend.Common.ps1', 'Setup-Private-Backend.ps1', 'Start-Private-Backend.ps1', 'Get-Private-Backend-Status.ps1', 'Copy-Private-Backend-PairingKey.ps1')) {
        Copy-Item -LiteralPath (Join-Path $projectRoot "backend\windows\$backendScript") -Destination $backendScriptsDestination
    }
    $nodeRuntime = Copy-LanternNodeRuntime -Destination $destination
    Copy-Item -LiteralPath (Join-Path $projectRoot 'licenses') -Destination $destination -Recurse
    $archive = "$destination.zip"
    Compress-Archive -LiteralPath $destination -DestinationPath $archive -CompressionLevel Optimal
    $buildTimer.Stop()
    Write-Host "Executable: $(Join-Path $destination 'Lantern.exe')"
    Write-Host "Portable ZIP: $archive"
    Write-Host "Bundled Microsoft Visual C++ runtime: $($runtime.Version) (x64)"
    Write-Host "Checks, build and packaging: $([math]::Round($buildTimer.Elapsed.TotalSeconds, 1)) seconds"
} finally {
    Pop-Location
}
