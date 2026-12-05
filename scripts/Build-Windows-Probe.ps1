# Builds a separate synthetic entry point; this is never a consumer artifact.
. (Join-Path $PSScriptRoot 'Common.ps1')
. (Join-Path $PSScriptRoot 'Windows-Runtime.ps1')
Push-Location -LiteralPath $projectRoot
try {
    Invoke-FlutterChecked -FlutterArguments @('build', 'windows', '--release', '--target=tool/security_native_probe.dart')
    $release = Join-Path $projectRoot 'build\windows\x64\runner\Release'
    $buildId = (Get-Date -Format 'yyyyMMdd-HHmmss') + '-' + [guid]::NewGuid().ToString('N').Substring(0, 6)
    $destination = Join-Path $projectRoot "outputs\Windows-security-probe-$buildId"
    New-Item -ItemType Directory -Path $destination -Force | Out-Null
    Copy-Item -LiteralPath (Join-Path $release 'Lantern.exe') -Destination $destination
    Get-ChildItem -LiteralPath $release -File -Filter '*.dll' | Copy-Item -Destination $destination
    Copy-Item -LiteralPath (Join-Path $release 'data') -Destination $destination -Recurse
    Copy-WindowsCppRuntime -Destination $destination | Out-Null
    [IO.File]::WriteAllText((Join-Path $destination 'cashflow-native-probe.json'), '{"target":"tool/security_native_probe.dart","syntheticOnly":true}')
    Write-Host "Synthetic probe only; do not distribute: $destination"
    Write-Output $destination
} finally {
    Pop-Location
}
