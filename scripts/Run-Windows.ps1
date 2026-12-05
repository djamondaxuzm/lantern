. (Join-Path $PSScriptRoot 'Common.ps1')
Push-Location -LiteralPath $projectRoot
try {
    Invoke-FlutterChecked -FlutterArguments @('pub', 'get')
    Invoke-FlutterChecked -FlutterArguments @('run', '-d', 'windows')
} finally {
    Pop-Location
}
