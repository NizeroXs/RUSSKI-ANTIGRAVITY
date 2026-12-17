# Windows PowerShell -STA. Render the WPF textures without running installer actions.
param([Parameter(Mandatory=$true)][string]$Kit, [int]$Samples = 1)
$ErrorActionPreference = 'Stop'
$Kit = (Resolve-Path -LiteralPath $Kit).Path
Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase
$source = [IO.File]::ReadAllText((Join-Path $Kit 'Install.ps1'))
$cs = [regex]::Match($source, "(?s)\`$glassCs\s*=\s*@'\r?\n(.*?)\r?\n'@")
if (!$cs.Success) { throw 'Renderer source missing' }
$refs = @('System.Drawing','System.Windows.Forms','PresentationCore','WindowsBase','PresentationFramework','System.Xaml')
Add-Type -ReferencedAssemblies $refs -TypeDefinition $cs.Groups[1].Value
$ico = [Windows.Media.Imaging.BitmapDecoder]::Create([Uri](Join-Path $Kit 'installer.ico'),[Windows.Media.Imaging.BitmapCreateOptions]::PreservePixelFormat,[Windows.Media.Imaging.BitmapCacheOption]::OnLoad)
if ($ico.Frames.Count -lt 3) { throw 'Missing icon sizes' }
function Get-PixelDigest($Image) {
    $stride = $Image.PixelWidth * 4
    $pixels = New-Object byte[] ($stride * $Image.PixelHeight)
    $Image.CopyPixels($pixels, $stride, 0)
    $hash = [Security.Cryptography.SHA256]::Create()
    try { [BitConverter]::ToString($hash.ComputeHash($pixels)) } finally { $hash.Dispose() }
}
function Test-Set($Set, $Width, $Height, $Scale, $Groups) {
    if ($Set.Length -ne 2 + $Groups -or $Set[0].PixelWidth -ne $Width * $Scale -or $Set[0].PixelHeight -ne $Height * $Scale) { throw 'Bad scene dimensions' }
    foreach ($i in 2..($Groups + 1)) {
        $states = $Set[$i]
        $unique = @($states | ForEach-Object { Get-PixelDigest $_ } | Sort-Object -Unique)
        if ($states.Length -ne 3 -or $unique.Length -ne 3) { throw "Missing or identical button states for group $i" }
    }
}
foreach ($s in 1.5, 2.0) {
    $main = [LiquidGlassRenderer]::RenderAllGuiTextures(660,394,$s,$Kit)
    Test-Set $main 660 394 $s 10
    $other = [LiquidGlassRenderer]::RenderConflictsGuiTextures(780,560,$s,$Kit)
    Test-Set $other 780 560 $s 9
    $button = New-Object Windows.Controls.Button
    $button.Width = 286
    $button.Height = 48
    $surface = New-Object Windows.Controls.Image
    $session = New-Object LiquidWaterSession -ArgumentList $button,$surface,$main[2][0],$main[2][1],$main[2][2]
    $session.OnEnter(30, 20)
    foreach ($x in 30, 39, 51, 74) {
        $session.OnMove($x, 20)
        [void]$session.StepAndRender(16)
    }
    if ((Get-PixelDigest $surface.Source) -eq (Get-PixelDigest $main[2][0])) { throw 'Pointer failed to refract' }
    $session.OnDown(74,20)
    [void]$session.StepAndRender(16)
    $session.OnUp()
    $session.OnLeave()
    for ($i = 0; $i -lt 125 -and $session.IsActive; $i++) { [void]$session.StepAndRender(16) }
    if ($session.IsActive) { throw 'Water did not return to idle' }
    Write-Output "Scale $s passed both windows, 19 controls and pointer. Idle after $i steps."
}
if ($Samples -gt 1) {
    $cache = Join-Path ([IO.Path]::GetTempPath()) ('glass-' + [Guid]::NewGuid().ToString('N') + '.bin')
    try {
        $image = [LiquidGlassRenderer]::LoadOrRenderAllGuiTextures(660,394,1.5,$Kit,$cache)
        for ($i = 0; $i -lt 100 -and !(Test-Path -LiteralPath $cache); $i++) { Start-Sleep -Milliseconds 20 }
        if (!(Test-Path -LiteralPath $cache)) { throw 'No saved cache' }
        $fromDisk = [LiquidGlassRenderer]::LoadOrRenderAllGuiTextures(660,394,1.5,$Kit,$cache)
        if ((Get-PixelDigest $image[0]) -ne (Get-PixelDigest $fromDisk[0])) { throw 'Cached scene differs' }
        $render = @()
        $read = @()
        foreach ($i in 1..$Samples) {
            $render += (Measure-Command { [void][LiquidGlassRenderer]::RenderAllGuiTextures(660,394,1.5,$Kit) }).TotalMilliseconds
            $read += (Measure-Command { [void][LiquidGlassRenderer]::LoadOrRenderAllGuiTextures(660,394,1.5,$Kit,$cache) }).TotalMilliseconds
        }
        $mid = [Math]::Floor($Samples/2)
        Write-Output ('Median of {0} runs at 150% in ms. Render {1:N1}, cached {2:N1}' -f $Samples,($render | Sort-Object)[$mid],($read | Sort-Object)[$mid])
    } finally { if (Test-Path -LiteralPath $cache) { Remove-Item -LiteralPath $cache } }
}
