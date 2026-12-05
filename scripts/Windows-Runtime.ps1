function Copy-WindowsCppRuntime {
    <#
    Copies Microsoft's application-local x64 runtime from an installed Visual
    Studio redistributable directory. Never harvest DLLs from Windows/System32.
    https://docs.flutter.dev/platform-integration/windows/building
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string] $Destination)

    $runtimeNames = @('msvcp140.dll', 'vcruntime140.dll', 'vcruntime140_1.dll')
    $destinationPath = (Resolve-Path -LiteralPath $Destination -ErrorAction Stop).Path
    if (-not (Test-Path -LiteralPath (Join-Path $destinationPath 'Lantern.exe') -PathType Leaf)) {
        throw "The portable app executable was not found in $destinationPath"
    }

    $vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
    if (-not (Test-Path -LiteralPath $vswhere -PathType Leaf)) {
        $vswhereCommand = Get-Command vswhere.exe -ErrorAction SilentlyContinue
        if (-not $vswhereCommand) {
            throw 'vswhere.exe was not found. Install Visual Studio with Desktop development with C++ to package the Windows runtime.'
        }
        $vswhere = $vswhereCommand.Source
    }

    $installationJson = & $vswhere -products '*' -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -format json -utf8
    if ($LASTEXITCODE -ne 0) { throw "Visual Studio discovery failed ($LASTEXITCODE)." }
    $installations = @($installationJson | ConvertFrom-Json)
    $candidates = @(
        foreach ($installation in $installations) {
            $redistRoot = Join-Path $installation.installationPath 'VC\Redist\MSVC'
            if (-not (Test-Path -LiteralPath $redistRoot -PathType Container)) { continue }
            foreach ($versionDirectory in (Get-ChildItem -LiteralPath $redistRoot -Directory)) {
                $runtimeVersion = $null
                if (-not [version]::TryParse($versionDirectory.Name, [ref]$runtimeVersion)) { continue }
                $architectureDirectory = Join-Path $versionDirectory.FullName 'x64'
                if (-not (Test-Path -LiteralPath $architectureDirectory -PathType Container)) { continue }
                foreach ($crtDirectory in (Get-ChildItem -LiteralPath $architectureDirectory -Directory | Where-Object Name -Like 'Microsoft.VC*.CRT')) {
                    $complete = $true
                    foreach ($runtimeName in $runtimeNames) {
                        if (-not (Test-Path -LiteralPath (Join-Path $crtDirectory.FullName $runtimeName) -PathType Leaf)) {
                            $complete = $false
                        }
                    }
                    if ($complete) {
                        [pscustomobject]@{ Path = $crtDirectory.FullName; Version = $runtimeVersion }
                    }
                }
            }
        }
    )
    $selected = $candidates | Sort-Object Version -Descending | Select-Object -First 1
    if (-not $selected) {
        throw 'No complete x64 Visual C++ redistributable was found under Visual Studio/VC/Redist/MSVC. Repair the Desktop development with C++ workload.'
    }

    # Validate every destination before copying anything, so an unexpected DLL
    # in a reused output directory is never silently replaced or downgraded.
    foreach ($runtimeName in $runtimeNames) {
        $source = Join-Path $selected.Path $runtimeName
        $target = Join-Path $destinationPath $runtimeName
        if ((Test-Path -LiteralPath $target) -and
            (Get-FileHash -LiteralPath $target -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $source -Algorithm SHA256).Hash) {
            throw "$runtimeName already exists with different contents in $destinationPath. Package into a fresh output directory."
        }
    }
    foreach ($runtimeName in $runtimeNames) {
        $source = Join-Path $selected.Path $runtimeName
        $target = Join-Path $destinationPath $runtimeName
        if (-not (Test-Path -LiteralPath $target)) {
            Copy-Item -LiteralPath $source -Destination $target -ErrorAction Stop
        }
        if ((Get-FileHash -LiteralPath $target -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $source -Algorithm SHA256).Hash) {
            throw "Runtime verification failed for $target"
        }
    }
    [pscustomobject]@{
        SourceDirectory = $selected.Path
        Version = (Get-Item -LiteralPath (Join-Path $selected.Path 'msvcp140.dll')).VersionInfo.FileVersion
        Files = $runtimeNames
    }
}
