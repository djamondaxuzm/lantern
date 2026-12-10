$ErrorActionPreference = 'Stop'
$projectRoot = Split-Path -Parent $PSScriptRoot
$localSdk = Join-Path (Split-Path -Parent (Split-Path -Parent $projectRoot)) 'tools\flutter'
$flutterExecutable = $null

if ($env:FLUTTER_ROOT -and (Test-Path -LiteralPath (Join-Path $env:FLUTTER_ROOT 'bin\flutter.bat'))) {
    $flutterExecutable = Join-Path $env:FLUTTER_ROOT 'bin\flutter.bat'
} elseif (Get-Command flutter -ErrorAction SilentlyContinue) {
    $flutterExecutable = (Get-Command flutter).Source
} elseif (Test-Path -LiteralPath (Join-Path $localSdk 'bin\flutter.bat')) {
    $flutterExecutable = Join-Path $localSdk 'bin\flutter.bat'
    $env:PUB_CACHE = Join-Path (Split-Path -Parent $localSdk) 'pub-cache'
} else {
    throw 'Flutter was not found. Install the Windows Flutter SDK and add its bin folder to PATH, or set FLUTTER_ROOT.'
}

$env:FLUTTER_SUPPRESS_ANALYTICS = 'true'

function Invoke-FlutterChecked {
    param([Parameter(Mandatory)][string[]] $FlutterArguments)
    # Building with the installed SDK must not fetch its full upstream history.
    & $flutterExecutable --no-version-check @FlutterArguments
    if ($LASTEXITCODE -ne 0) {
        throw "Flutter failed ($LASTEXITCODE): $($FlutterArguments -join ' ')"
    }
}
