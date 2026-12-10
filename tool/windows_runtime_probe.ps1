param(
    [Parameter(Mandatory)][string] $ArtifactDirectory,
    [Parameter(Mandatory)][string] $ReportPath
)
$ErrorActionPreference = 'Stop'
$artifact = (Resolve-Path -LiteralPath $ArtifactDirectory).Path
$executable = Join-Path $artifact 'Lantern.exe'
$runtimeNames = @('msvcp140.dll', 'vcruntime140.dll', 'vcruntime140_1.dll')
if (-not (Test-Path -LiteralPath $executable -PathType Leaf)) { throw 'Portable executable is missing.' }
$markerPath = Join-Path $artifact 'cashflow-native-probe.json'
if (-not (Test-Path -LiteralPath $markerPath -PathType Leaf)) {
    throw 'This check requires an isolated native-probe artifact. It never launches a normal app that could open personal data.'
}
$marker = Get-Content -LiteralPath $markerPath -Raw | ConvertFrom-Json
if ($marker.target -ne 'tool/security_native_probe.dart') { throw 'Unexpected native-probe artifact target.' }
foreach ($runtimeName in $runtimeNames) {
    if (-not (Test-Path -LiteralPath (Join-Path $artifact $runtimeName) -PathType Leaf)) {
        throw "Bundled runtime is missing: $runtimeName"
    }
}
$started = [datetime]::UtcNow
$probeProcess = $null
$report = [ordered]@{ startedAt = $started.ToString('o'); executable = $executable; success = $false }
try {
    # Only the process handle returned here is stopped below. Existing previews
    # and all other cashflow.exe processes are left alone.
    $nativeReportPath = Join-Path $artifact ('synthetic-result-' + [guid]::NewGuid().ToString('N') + '.json')
    $probeProcess = Start-Process -FilePath $executable -ArgumentList @('--report', ('"' + $nativeReportPath + '"'), '--inspect-modules') -WorkingDirectory $artifact -PassThru -WindowStyle Hidden
    $report.pid = $probeProcess.Id
    $deadline = [datetime]::UtcNow.AddSeconds(15)
    do {
        $probeProcess.Refresh()
        if ($probeProcess.HasExited) { throw "Portable process exited early with code $($probeProcess.ExitCode)." }
        $runtimeModules = @($probeProcess.Modules | Where-Object { $runtimeNames -contains $_.ModuleName })
        if ($runtimeModules.Count -eq $runtimeNames.Count) { break }
        Start-Sleep -Milliseconds 100
    } while ([datetime]::UtcNow -lt $deadline)
    if ($runtimeModules.Count -ne $runtimeNames.Count) { throw 'The portable process did not load all three runtime DLLs.' }
    $report.modules = @(
        foreach ($module in $runtimeModules) {
            $expectedPath = [IO.Path]::GetFullPath((Join-Path $artifact $module.ModuleName))
            $actualPath = [IO.Path]::GetFullPath($module.FileName)
            if (-not [string]::Equals($expectedPath, $actualPath, [StringComparison]::OrdinalIgnoreCase)) {
                throw "Runtime was loaded outside the portable folder: $actualPath"
            }
            $hashStream = [IO.File]::OpenRead($actualPath)
            $hasher = [Security.Cryptography.SHA256]::Create()
            try { $fileHash = [BitConverter]::ToString($hasher.ComputeHash($hashStream)).Replace('-', '') }
            finally { $hashStream.Dispose(); $hasher.Dispose() }
            [ordered]@{
                name = $module.ModuleName
                path = $actualPath
                version = $module.FileVersionInfo.FileVersion
                sha256 = $fileHash
            }
        }
    )
    while (-not (Test-Path -LiteralPath $nativeReportPath -PathType Leaf) -and [datetime]::UtcNow -lt $deadline) {
        Start-Sleep -Milliseconds 100
        $probeProcess.Refresh()
        if ($probeProcess.HasExited -and -not (Test-Path -LiteralPath $nativeReportPath -PathType Leaf)) {
            throw "Synthetic probe exited before completing native checks (exit $($probeProcess.ExitCode))."
        }
    }
    if (-not (Test-Path -LiteralPath $nativeReportPath -PathType Leaf)) { throw 'Synthetic native checks did not finish.' }
    $report.nativeSecurity = Get-Content -LiteralPath $nativeReportPath -Raw | ConvertFrom-Json
    if (-not $report.nativeSecurity.success -or -not $report.nativeSecurity.syntheticFixturesRemoved) {
        throw 'Synthetic native storage checks or cleanup failed.'
    }
    $manifestPath = Join-Path $artifact 'data\flutter_assets\NativeAssetsManifest.json'
    $manifest = Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json
    $databaseAsset = $manifest.'native-assets'.windows_x64.'package:sqlite3/src/ffi/libsqlite3.g.dart'
    if ($databaseAsset.Count -ne 2 -or $databaseAsset[0] -ne 'absolute' -or $databaseAsset[1] -ne 'sqlcipher.dll') {
        throw 'Unexpected SQLite native-asset mapping; review the package before changing bundled libraries.'
    }
    $report.databaseAsset = $databaseAsset
    $probeProcess.Refresh()
    $databaseModules = @($probeProcess.Modules | Where-Object { $_.ModuleName -in @('sqlcipher.dll', 'sqlite3.dll') })
    if ($databaseModules.Count -ne 1 -or $databaseModules[0].ModuleName -ne 'sqlcipher.dll') {
        throw 'Expected only the SQLCipher database library to be loaded.'
    }
    $databaseModule = $databaseModules[0]
    $expectedCipherPath = [IO.Path]::GetFullPath((Join-Path $artifact 'sqlcipher.dll'))
    if (-not [string]::Equals($expectedCipherPath, [IO.Path]::GetFullPath($databaseModule.FileName), [StringComparison]::OrdinalIgnoreCase)) {
        throw 'SQLCipher was loaded outside the isolated artifact.'
    }
    $databaseHashStream = [IO.File]::OpenRead($databaseModule.FileName)
    $databaseHasher = [Security.Cryptography.SHA256]::Create()
    try { $databaseHash = [BitConverter]::ToString($databaseHasher.ComputeHash($databaseHashStream)).Replace('-', '') }
    finally { $databaseHashStream.Dispose(); $databaseHasher.Dispose() }
    $report.databaseModule = [ordered]@{
        name = $databaseModule.ModuleName.ToLowerInvariant()
        path = $databaseModule.FileName
        sha256 = $databaseHash
    }
    $report.vanillaSqlitePresent = Test-Path -LiteralPath (Join-Path $artifact 'sqlite3.dll') -PathType Leaf
    $report.vanillaSqliteLoaded = $false
    $probeProcess.Refresh()
    if ($probeProcess.HasExited) { throw "Portable process exited during startup with code $($probeProcess.ExitCode)." }
    $report.success = $true
} catch {
    $report.error = $_.Exception.Message
    throw
} finally {
    if ($probeProcess) {
        $probeProcess.Refresh()
        if (-not $probeProcess.HasExited) { $probeProcess.Kill() }
        $report.stoppedOwnProcess = $probeProcess.WaitForExit(5000)
        $probeProcess.Dispose()
    }
    if ($nativeReportPath -and (Test-Path -LiteralPath $nativeReportPath -PathType Leaf)) {
        Remove-Item -LiteralPath $nativeReportPath
    }
    $report.finishedAt = [datetime]::UtcNow.ToString('o')
    $reportDirectory = Split-Path -Parent $ReportPath
    New-Item -ItemType Directory -Force -Path $reportDirectory | Out-Null
    $json = $report | ConvertTo-Json -Depth 5
    [IO.File]::WriteAllText($ReportPath, $json)
    Write-Output $json
}
