. (Join-Path $PSScriptRoot 'Common.ps1')
$env:FLUTTER_ROOT = Split-Path -Parent (Split-Path -Parent $flutterExecutable)
$dartExecutable = Join-Path $env:FLUTTER_ROOT 'bin\cache\dart-sdk\bin\dart.exe'
$env:CI = 'true'
[Console]::InputEncoding = [System.Text.UTF8Encoding]::new($false)
[Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)
Push-Location -LiteralPath $projectRoot
try {
    # Tool settings must never appear on the JSON-RPC stdout channel.
    & $dartExecutable --disable-analytics *> $null
    if ($LASTEXITCODE -ne 0) { throw 'Could not initialize Dart tool settings.' }
    & $dartExecutable run --verbosity=error tool/mcp_server.dart
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
} finally {
    Pop-Location
}
