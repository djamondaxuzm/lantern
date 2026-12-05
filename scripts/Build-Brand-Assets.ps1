# Converts the checked-in original artwork to platform-required icon sizes.
# This only resamples the approved artwork; it does not redraw or fetch images.
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing
$brandRoot = Split-Path -Parent $PSScriptRoot
$sourcePath = Join-Path $brandRoot 'assets\branding\lantern-source.png'
$sourceImage = [Drawing.Image]::FromFile($sourcePath)
function Get-IconPng([int] $Size) {
    $bitmap = New-Object Drawing.Bitmap($Size, $Size, [Drawing.Imaging.PixelFormat]::Format24bppRgb)
    $graphics = [Drawing.Graphics]::FromImage($bitmap)
    $stream = New-Object IO.MemoryStream
    try {
        $graphics.InterpolationMode = [Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
        $graphics.PixelOffsetMode = [Drawing.Drawing2D.PixelOffsetMode]::HighQuality
        $graphics.Clear([Drawing.Color]::FromArgb(2, 7, 32))
        $graphics.DrawImage($sourceImage, 0, 0, $Size, $Size)
        $bitmap.Save($stream, [Drawing.Imaging.ImageFormat]::Png)
        return ,$stream.ToArray()
    } finally { $graphics.Dispose(); $bitmap.Dispose(); $stream.Dispose() }
}
try {
    [IO.File]::WriteAllBytes((Join-Path $brandRoot 'assets\branding\lantern-icon.png'), (Get-IconPng 512))
    $android = @{ 'mdpi' = 48; 'hdpi' = 72; 'xhdpi' = 96; 'xxhdpi' = 144; 'xxxhdpi' = 192 }
    foreach ($density in $android.Keys) {
        [IO.File]::WriteAllBytes((Join-Path $brandRoot "android\app\src\main\res\mipmap-$density\ic_launcher.png"), (Get-IconPng $android[$density]))
    }
    $iosRoot = Join-Path $brandRoot 'ios\Runner\Assets.xcassets\AppIcon.appiconset'
    $iosCatalog = Get-Content -LiteralPath (Join-Path $iosRoot 'Contents.json') -Raw | ConvertFrom-Json
    foreach ($item in $iosCatalog.images) {
        $base = [double]::Parse(($item.size -split 'x')[0], [Globalization.CultureInfo]::InvariantCulture)
        $scale = [int]($item.scale -replace 'x', '')
        [IO.File]::WriteAllBytes((Join-Path $iosRoot $item.filename), (Get-IconPng ([int]($base * $scale))))
    }
    $sizes = @(16, 24, 32, 48, 64, 128, 256)
    $frames = @($sizes | ForEach-Object { ,(Get-IconPng $_) })
    $iconStream = New-Object IO.MemoryStream
    $writer = New-Object IO.BinaryWriter($iconStream)
    try {
        $writer.Write([uint16]0); $writer.Write([uint16]1); $writer.Write([uint16]$sizes.Count)
        $offset = 6 + 16 * $sizes.Count
        for ($i = 0; $i -lt $sizes.Count; $i++) {
            $dimension = if ($sizes[$i] -eq 256) { 0 } else { $sizes[$i] }
            $writer.Write([byte]$dimension); $writer.Write([byte]$dimension)
            $writer.Write([byte]0); $writer.Write([byte]0)
            $writer.Write([uint16]1); $writer.Write([uint16]24)
            $writer.Write([uint32]$frames[$i].Length); $writer.Write([uint32]$offset)
            $offset += $frames[$i].Length
        }
        foreach ($frame in $frames) { $writer.Write([byte[]]$frame) }
        [IO.File]::WriteAllBytes((Join-Path $brandRoot 'windows\runner\resources\app_icon.ico'), $iconStream.ToArray())
    } finally { $writer.Dispose(); $iconStream.Dispose() }
    Write-Host 'Lantern app icons generated for Windows, Android, and iOS.'
} finally { $sourceImage.Dispose() }
