# Rebuild installer.ico from the vector mark with Windows PowerShell -STA.
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName PresentationFramework
$xaml = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'mark.xaml'))
$frames = foreach ($size in 16,24,32,48,64,96,128,256) {
    $canvas = [Windows.Markup.XamlReader]::Parse($xaml)
    $canvas.Measure([Windows.Size]::new(100,100))
    $canvas.Arrange([Windows.Rect]::new(0,0,100,100))
    $canvas.UpdateLayout()
    $dpi = 96.0 * $size / 100
    $bmp = [Windows.Media.Imaging.RenderTargetBitmap]::new($size,$size,$dpi,$dpi,[Windows.Media.PixelFormats]::Pbgra32)
    $bmp.Render($canvas)
    $png = [Windows.Media.Imaging.PngBitmapEncoder]::new()
    $png.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($bmp))
    $buffer = [IO.MemoryStream]::new()
    try {
        $png.Save($buffer)
        [pscustomobject]@{ Size = $size % 256; Bytes = $buffer.ToArray() }
    } finally { $buffer.Dispose() }
}
$writer = [IO.BinaryWriter]::new([IO.File]::Create((Join-Path $PSScriptRoot 'installer.ico')))
try {
    $writer.Write([uint16]0)
    $writer.Write([uint16]1)
    $writer.Write([uint16]$frames.Count)
    $offset = 6 + 16 * $frames.Count
    foreach ($frame in $frames) {
        $writer.Write([byte]$frame.Size)
        $writer.Write([byte]$frame.Size)
        $writer.Write([uint16]0)
        $writer.Write([uint16]1)
        $writer.Write([uint16]32)
        $writer.Write([int]$frame.Bytes.Length)
        $writer.Write([int]$offset)
        $offset += $frame.Bytes.Length
    }
    foreach ($frame in $frames) { $writer.Write([byte[]]$frame.Bytes) }
} finally { $writer.Dispose() }
