# Windows PowerShell -STA. Render the WPF textures without running installer actions.
# Use -CompareOriginal in a checkout with the v2.41.2 tag to compare water frames.
param([Parameter(Mandatory=$true)][string]$Kit, [int]$Samples = 1, [switch]$CompareOriginal)
$ErrorActionPreference = 'Stop'
$Kit = (Resolve-Path -LiteralPath $Kit).Path
Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase
$source = [IO.File]::ReadAllText((Join-Path $Kit 'Install.ps1'))
$csPattern = "(?s)\`$glassCs\s*=\s*@'\r?\n(.*?)\r?\n'@"
$cs = [regex]::Match($source, $csPattern)
if (!$cs.Success) { throw 'Renderer source missing' }
$refs = @('System.Drawing','System.Windows.Forms','PresentationCore','WindowsBase','PresentationFramework','System.Xaml')
Add-Type -ReferencedAssemblies $refs -TypeDefinition $cs.Groups[1].Value
$ico = [Windows.Media.Imaging.BitmapDecoder]::Create([Uri](Join-Path $Kit 'installer.ico'),[Windows.Media.Imaging.BitmapCreateOptions]::PreservePixelFormat,[Windows.Media.Imaging.BitmapCacheOption]::OnLoad)
if ($ico.Frames.Count -lt 3) { throw 'Missing icon sizes' }
if ($CompareOriginal) {
    # Optional comparison from a checkout with the first 2.41.2 release tag.
    $reference = git -C $PSScriptRoot show v2.41.2:installer/Install.ps1
    if ($LASTEXITCODE) { throw 'Reference tag v2.41.2 missing' }
    $original = [regex]::Match(($reference -join "`n"), $csPattern)
    if (!$original.Success) { throw 'Reference renderer missing' }
    $referenceCode = 'namespace Reference {' + $original.Groups[1].Value + '}'
    Add-Type -ReferencedAssemblies $refs -TypeDefinition $referenceCode
}
function Get-PixelDigest($Image) {
    $stride = $Image.PixelWidth * 4
    $pixels = New-Object byte[] ($stride * $Image.PixelHeight)
    $Image.CopyPixels($pixels, $stride, 0)
    $hash = [Security.Cryptography.SHA256]::Create()
    try { [BitConverter]::ToString($hash.ComputeHash($pixels)) } finally { $hash.Dispose() }
}
# Feed both water implementations identical textures and input. Only the
# optical effect is compared, so a new background cannot mask a regression.
function Test-WaterFrames($Layers, $Scale) {
    $oldImage = New-Object Windows.Controls.Image
    $newImage = New-Object Windows.Controls.Image
    $button = New-Object Windows.Controls.Button
    $button.Width = 286
    $button.Height = 48
    $old = New-Object Reference.LiquidWaterSession -ArgumentList $button,$oldImage,$Layers[0],$Layers[1],$Layers[2]
    $new = New-Object LiquidWaterSession -ArgumentList $button,$newImage,$Layers[0],$Layers[1],$Layers[2]
    for ($i = 0; $i -lt 180; $i++) {
        foreach ($sim in $old, $new) {
            if ($i -eq 0) { $sim.OnEnter(30, 20) }
            if ($i -lt 54) { $sim.OnMove(30 + $i * 4.25, 22 + 15 * [Math]::Sin($i / 9)) }
            if ($i -eq 31) { $sim.OnDown(162, 18) }
            if ($i -eq 38) { $sim.OnUp() }
            if ($i -eq 54) { $sim.OnLeave() }
            [void]$sim.StepAndRender(16)
        }
        if (!$new.IsActive -or !$old.IsActive) { throw "Early idle at frame $i" }
        if ((Get-PixelDigest $oldImage.Source) -ne (Get-PixelDigest $newImage.Source)) {
            throw "Water changed at scale $Scale, frame $i"
        }
    }
    Write-Output "Scale $Scale matched 180 water frames from v2.41.2"
}

# Constant colour makes a painted dark rim detectable independently of
# refraction. Use an uncoloured control and check the whole top cross-section.
function Test-ClearEdges {
    $sw = 360
    $sh = 108
    $bg = New-Object 'single[]' ([int]($sw * 1.5) * [int]($sh * 1.5) * 3)
    for ($i = 0; $i -lt $bg.Length; $i++) { $bg[$i] = 45 }
    $pill = [LiquidGlassRenderer]::RenderGlassPillAt($bg,$sw,$sh,37,30,286,48,1.5,3)
    $stride = $pill.PixelWidth * 4
    $bytes = New-Object byte[] ($stride * $pill.PixelHeight)
    $pill.CopyPixels($bytes,$stride,0)
    $start = [int]([LiquidGlassRenderer]::PillBleed * 1.5)
    for ($y=0; $y -lt $pill.PixelHeight; $y++) {
        $p = $stride * $y + [int]($pill.PixelWidth / 2) * 4
        if ($y -lt $start -or $y -ge $pill.PixelHeight - $start) {
            if ($bytes[$p + 3] -ne 0) { throw "Outer shadow at y=$y" }
        } elseif ($bytes[$p + 1] -lt 43) { throw "Dark band inside lens at y=$y" }
    }

    $scene = [LiquidGlassRenderer]::RenderScene($sw,$sh,1.5,$bg,
        18,18,324,72,16, 0,0,0,0,1, 0,0,0,0,1, 37,30,286,48,20, 0,0,0,0,1)
    $stride = $scene.PixelWidth * 4
    $bytes = New-Object byte[] ($stride * $scene.PixelHeight)
    $scene.CopyPixels($bytes,$stride,0)
    for ($y=0; $y -lt $scene.PixelHeight; $y++) {
        $p = $stride * $y + [int]($scene.PixelWidth / 2) * 4
        if ($y -lt 27 -or $y -gt 135) {
            if ($bytes[$p + 3] -ne 0) { throw "Window shadow at y=$y" }
        } elseif ($bytes[$p + 1] -lt 43) { throw "Dark band around the panel at y=$y" }
    }
    Write-Output 'Window, card and button edges passed'
}
Test-ClearEdges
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
    if ($CompareOriginal) { Test-WaterFrames $main[2] $s }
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
    # Original waves need about 13 s to settle. Detect both short fades and stuck edges.
    for ($i = 0; $i -lt 1125 -and $session.IsActive; $i++) { [void]$session.StepAndRender(16) }
    if ($i -lt 500) { throw 'Water damped too quickly' }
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
