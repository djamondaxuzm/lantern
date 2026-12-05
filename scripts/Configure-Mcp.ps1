. (Join-Path $PSScriptRoot 'Common.ps1')
$flutterSdkPath = Split-Path -Parent (Split-Path -Parent $flutterExecutable)
$dartSdkPath = Join-Path $flutterSdkPath 'bin\cache\dart-sdk'
$dartExecutable = Join-Path $dartSdkPath 'bin\dart.exe'
$mcpCache = if ($env:PUB_CACHE) { $env:PUB_CACHE } else { Join-Path (Split-Path -Parent $flutterSdkPath) 'pub-cache' }
$configDirectory = Join-Path $projectRoot '.codex'
$configFile = Join-Path $configDirectory 'config.toml'

# JSON string quoting is also valid for these TOML basic strings. These values
# are written as configuration, never interpolated into an executable command.
function ConvertTo-TomlString([string] $Value) {
    ConvertTo-Json -InputObject $Value -Compress
}
$dartValue = ConvertTo-TomlString $dartExecutable
$flutterValue = ConvertTo-TomlString $flutterSdkPath
$dartSdkValue = ConvertTo-TomlString $dartSdkPath
$projectValue = ConvertTo-TomlString $projectRoot
$cacheValue = ConvertTo-TomlString $mcpCache
$serverValue = ConvertTo-TomlString (Join-Path $projectRoot 'tool\mcp_server.dart')
$config = @"
# Local configuration for this Cashflow project only. Do not commit machine paths.
[mcp_servers.dart_flutter]
command = $dartValue
args = ["mcp-server", "--flutter-sdk", $flutterValue, "--dart-sdk", $dartSdkValue, "--enable=run_tests", "--enable=launch_app", "--enable=stop_app", "--enable=list_devices", "--enable=list_running_apps", "--enable=get_app_logs"]
cwd = $projectValue
startup_timeout_sec = 60
tool_timeout_sec = 180
env = { PUB_CACHE = $cacheValue, FLUTTER_ROOT = $flutterValue, CI = "true", FLUTTER_SUPPRESS_ANALYTICS = "true" }

[mcp_servers.cashflow_test]
command = $dartValue
args = ["run", "--verbosity=error", $serverValue]
cwd = $projectValue
startup_timeout_sec = 60
tool_timeout_sec = 60
env = { PUB_CACHE = $cacheValue, FLUTTER_ROOT = $flutterValue, CI = "true", FLUTTER_SUPPRESS_ANALYTICS = "true" }
"@

if (Test-Path -LiteralPath $configFile) {
    $existingConfig = [System.IO.File]::ReadAllText($configFile)
    if ($existingConfig -ne $config) {
        throw "A different project config already exists at $configFile. Merge the MCP sections instead of overwriting it."
    }
} else {
    New-Item -ItemType Directory -Path $configDirectory -Force | Out-Null
    [System.IO.File]::WriteAllText($configFile, $config, [System.Text.UTF8Encoding]::new($false))
}
Write-Output "Project MCP configuration: $configFile"
