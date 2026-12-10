function Copy-LanternNodeRuntime {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string] $Destination)

    $version = '24.23.0'
    $expected = '7f8cb5585b380e593928948c25f94dedea987f5f5a8d51fbbf3b2a1511cc8772'
    $archiveName = "node-v$version-win-x64.zip"
    $cache = Join-Path $projectRoot "outputs\runtime-cache\node-$version"
    [void][IO.Directory]::CreateDirectory($cache)
    $archive = Join-Path $cache $archiveName
    if (-not (Test-Path -LiteralPath $archive -PathType Leaf)) {
        $download = Join-Path $cache ($archiveName + '.' + [guid]::NewGuid().ToString('N') + '.download')
        try {
            Invoke-WebRequest -Uri "https://nodejs.org/dist/v$version/$archiveName" -OutFile $download -UseBasicParsing -ErrorAction Stop
            if ((Get-FileHash -LiteralPath $download -Algorithm SHA256).Hash.ToLowerInvariant() -ne $expected) {
                throw 'The bundled Node runtime did not match the pinned official checksum.'
            }
            Move-Item -LiteralPath $download -Destination $archive
        } finally {
            if (Test-Path -LiteralPath $download) { Remove-Item -LiteralPath $download -Force }
        }
    }
    if ((Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash.ToLowerInvariant() -ne $expected) {
        throw 'The cached Node runtime checksum does not match. Keep the file for investigation; packaging stopped.'
    }
    $runtime = Join-Path $Destination 'runtime'
    [void][IO.Directory]::CreateDirectory($runtime)
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $zip = [IO.Compression.ZipFile]::OpenRead($archive)
    try {
        foreach ($entry in @(@('node.exe', 'node.exe'), @('LICENSE', 'NODE-LICENSE.txt'))) {
            $member = $zip.GetEntry("node-v$version-win-x64/" + $entry[0])
            if ($null -eq $member) { throw 'The verified Node package is missing a required file.' }
            $target = Join-Path $runtime $entry[1]
            if (Test-Path -LiteralPath $target) { throw 'Package the runtime into a fresh application output folder.' }
            [IO.Compression.ZipFileExtensions]::ExtractToFile($member, $target)
        }
    } finally { $zip.Dispose() }
    # Deliberately copy only the runtime and license; npm, headers, and global
    # dependencies are not needed by the built-in-module-only bank connector.
    [pscustomobject]@{Version = $version; ArchiveSha256 = $expected}
}
