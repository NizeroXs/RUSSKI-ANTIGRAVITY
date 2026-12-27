function Get-AppVersion([string]$dir) {
    if ([string]::IsNullOrWhiteSpace($dir) -or !(Test-Path -LiteralPath (Join-Path $dir 'Antigravity.exe'))) {
        return ''
    }
    $info = (Get-Item -LiteralPath (Join-Path $dir 'Antigravity.exe')).VersionInfo
    if ($info.ProductPrivatePart -ne 0) {
        return '{0}.{1}.{2}.{3}' -f $info.ProductMajorPart, $info.ProductMinorPart, $info.ProductBuildPart, $info.ProductPrivatePart
    }
    return '{0}.{1}.{2}' -f $info.ProductMajorPart, $info.ProductMinorPart, $info.ProductBuildPart
}

function Get-SiblingPatcherDir([string]$dir) {
    if ([string]::IsNullOrWhiteSpace($dir)) { return '' }
    $full = [IO.Path]::GetFullPath($dir)
    if ($full -match '^[A-Za-z]:\\$') {
        return (Join-Path $full 'RusskiAuto')
    }
    $clean = $full.TrimEnd('\')
    $parent = Split-Path -Parent $clean
    $name = Split-Path -Leaf $clean
    if ($parent -and $name) {
        return (Join-Path $parent ($name + ' Russki'))
    }
    return (Join-Path $clean 'RusskiAuto')
}

function Get-GlassCacheDir([string]$dir) {
    $sib = Get-SiblingPatcherDir $dir
    if ($sib -and (Test-Path -LiteralPath $sib -PathType Container)) {
        return (Join-Path $sib 'cache')
    }
    return (Join-Path $env:TEMP 'RusskiAuto-Cache')
}

function Format-WinArg([string]$arg) {
    if ([string]::IsNullOrEmpty($arg)) { return '""' }
    if ($arg -notmatch '[\s"]') { return $arg }
    $escaped = ($arg -replace '(\\*)"', '$1$1\"') -replace '(\\+)$', '$1$1'
    return '"' + $escaped + '"'
}

function Start-RusskiCli([string[]]$CliArgs) {
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $env:RUSSKI_SOURCE
    $psi.Arguments = (@($CliArgs | ForEach-Object { Format-WinArg $_ }) -join ' ')
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.StandardOutputEncoding = [Text.Encoding]::UTF8
    $psi.StandardErrorEncoding = [Text.Encoding]::UTF8
    return [System.Diagnostics.Process]::Start($psi)
}

function Invoke-RusskiCli([string[]]$CliArgs) {
    $proc = $null
    try {
        $proc = Start-RusskiCli $CliArgs
        if ($null -eq $proc) {
            return [pscustomobject]@{ Code = -1; Out = ''; Err = 'Не удалось запустить процесс.' }
        }
        $stdoutTask = $proc.StandardOutput.ReadToEndAsync()
        $err = $proc.StandardError.ReadToEnd().Trim()
        $out = $stdoutTask.Result.Trim()
        $proc.WaitForExit()
        return [pscustomobject]@{ Code = $proc.ExitCode; Out = $out; Err = $err }
    } finally {
        if ($null -ne $proc) { $proc.Dispose() }
    }
}

if ($Action -in @('install', 'install-force', 'restore', 'restore-force', 'repair-launch')) {
    if (!(Test-AntigravityDir $AppPath)) {
        throw 'Укажите папку Antigravity с установленным приложением.'
    }
    $cliArgs = switch ($Action) {
        'repair-launch' { @('--cli-repair-launch', $AppPath) }
        'restore' { @('--cli-restore', $AppPath) }
        'restore-force' { @('--cli-restore', $AppPath, '--force-close') }
        'install-force' { @('--cli-install', $AppPath, '--force-close') }
        default { @('--cli-install', $AppPath) }
    }
    $res = Invoke-RusskiCli $cliArgs
    if ($res.Code -ne 0) {
        $msg = if (-not [string]::IsNullOrWhiteSpace($res.Out)) { $res.Out } else { $res.Err }
        if ([string]::IsNullOrWhiteSpace($msg)) { $msg = "Ошибка выполнения (код $($res.Code))." }
        if ($res.Code -eq 3) {
            throw ("__CONFIRM_CLOSE__:" + $msg)
        }
        throw $msg
    }
    Write-Output $res.Out
    return
}

$explicitPath = [bool]$AppPath
if (!$explicitPath) {
    $cfgRes = Invoke-RusskiCli @('--cli-config-dir')
    if ($cfgRes.Code -eq 0 -and (Test-AntigravityDir $cfgRes.Out)) {
        $AppPath = $cfgRes.Out
    }
}
$detected = if (Test-AntigravityDir $AppPath) { [pscustomobject]@{Found=$true; Path=$AppPath} } else { Find-AntigravityLocation }
$targetDir = $detected.Path
$script:ExpectedVersion = if ($detected.Found) { Get-AppVersion $targetDir } else { '' }
$WithRussian = $false
$SkipConflictScan = $true
