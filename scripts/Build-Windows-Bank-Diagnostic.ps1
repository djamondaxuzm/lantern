# Development-only read-only bank diagnostic. Never a consumer artifact.
. (Join-Path $PSScriptRoot 'Common.ps1')
. (Join-Path $PSScriptRoot 'Windows-Runtime.ps1')
. (Join-Path $PSScriptRoot 'Node-Runtime.ps1')
Push-Location -LiteralPath $projectRoot
try {
    Invoke-FlutterChecked -FlutterArguments @('pub', 'get')
    Invoke-FlutterChecked -FlutterArguments @('build', 'windows', '--release', '--target=tool/bank_diagnostic_probe.dart')
    $release = Join-Path $projectRoot 'build\windows\x64\runner\Release'
    $buildId = (Get-Date -Format 'yyyyMMdd-HHmmss') + '-' + [guid]::NewGuid().ToString('N').Substring(0, 6)
    $destination = Join-Path $projectRoot "outputs\Windows-bank-diagnostic-$buildId"
    New-Item -ItemType Directory -Path $destination | Out-Null
    Copy-Item -LiteralPath (Join-Path $release 'Lantern.exe') -Destination $destination
    Get-ChildItem -LiteralPath $release -File -Filter '*.dll' | Copy-Item -Destination $destination
    Copy-Item -LiteralPath (Join-Path $release 'data') -Destination $destination -Recurse
    Copy-WindowsCppRuntime -Destination $destination | Out-Null
    Copy-LanternNodeRuntime -Destination $destination | Out-Null
    $backendDestination = Join-Path $destination 'backend'
    New-Item -ItemType Directory -Path $backendDestination | Out-Null
    foreach ($name in @('bank-diagnostic-probe.mjs', 'connection-diagnostics.mjs', 'plaid.mjs')) {
        Copy-Item -LiteralPath (Join-Path $projectRoot "backend\$name") -Destination $backendDestination
    }
    [IO.File]::WriteAllText((Join-Path $destination 'lantern-bank-diagnostic.json'), '{"target":"tool/bank_diagnostic_probe.dart","readOnly":true,"requiresExplicitArgument":"--read-existing-monterey"}')
    Write-Host "Development diagnostic only; do not distribute: $destination"
    Write-Output $destination
} finally {
    Pop-Location
}
