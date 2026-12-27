function Show-GitHubErrorModal([string]$Title, [string]$Message) {
    $body = $Message + "`r`nПроверьте наличие новой версии на GitHub."
    $openGitHub = {
        try { Start-Process 'https://github.com/NizeroXs/RUSSKI-ANTIGRAVITY/releases/latest' } catch {}
    }.GetNewClosure()
    Show-ResultModal $Title $body $true $openGitHub 'GitHub ↗' 'Закрыть'
}

$script:statusProc = $null
$script:statusOutTask = $null
$script:statusErrTask = $null
$script:statusTimer = New-Object System.Windows.Threading.DispatcherTimer
$script:statusTimer.Interval = [TimeSpan]::FromMilliseconds(40)
$script:statusDir = ''
$script:ifeoDetected = $false

function Stop-StatusProbe {
    $script:statusTimer.Stop()
    if ($null -ne $script:statusProc) {
        try {
            if (-not $script:statusProc.HasExited) { $script:statusProc.Kill() }
        } catch {}
        try { $script:statusProc.Dispose() } catch {}
        $script:statusProc = $null
        $script:statusOutTask = $null
        $script:statusErrTask = $null
    }
}

function Start-AutoAction([string]$Mode) {
    $ui = $InstallUiState
    if ($null -ne $ui.Worker -or $ui.IsClosing) { return }
    Stop-StatusProbe
    $chosen = $ui.PathBox.Text.Trim()
    Set-Busy $true
    $opMsg = switch ($Mode) {
        'repair-launch' { 'Удаление старого IFEO и восстановление штатного запуска…' }
        'restore' { 'Восстановление исходного language_server.exe и запуска…' }
        'restore-force' { 'Закрытие Antigravity и восстановление файлов…' }
        'install-force' { 'Закрытие Antigravity и установка автозапуска…' }
        default { 'Проверка файлов и настройка безопасного автозапуска…' }
    }
    Set-StatusView '#64D2FF' 'Выполнение операции…' $opMsg '' 'neutral' $false
    try {
        $pool = [RunspaceFactory]::CreateRunspacePool(1, 1)
        $pool.Open()
        $ps = [PowerShell]::Create()
        $ps.RunspacePool = $pool
        [void]$ps.AddScript({
            param($scriptFile, $dir, $act)
            $ErrorActionPreference = 'Stop'
            & $scriptFile -Action $act -AppPath $dir
        }).AddArgument($ui.ScriptFile).AddArgument($chosen).AddArgument($Mode)
        $handle = $ps.BeginInvoke()
        $ui.Worker = @{ Ps = $ps; Pool = $pool; Handle = $handle; Mode = $Mode }
        $ui.Timer.Start()
    } catch {
        Set-Busy $false
        Set-StatusView '#FF453A' 'Ошибка запуска' $_.Exception.Message '' 'warn' $true
        Show-ResultModal 'Не удалось выполнить действие' $_.Exception.Message $true
    }
}

$script:statusTimer.Add_Tick({
    if ($null -eq $script:statusProc -or -not $script:statusProc.HasExited) { return }
    $proc = $script:statusProc
    $outTask = $script:statusOutTask
    $errTask = $script:statusErrTask
    $script:statusTimer.Stop()
    $script:statusProc = $null
    $script:statusOutTask = $null
    $script:statusErrTask = $null
    try {
        $out = if ($null -ne $outTask) { $outTask.GetAwaiter().GetResult().Trim() } else { '' }
        $err = if ($null -ne $errTask) { $errTask.GetAwaiter().GetResult().Trim() } else { '' }
        $code = $proc.ExitCode
        if ($code -ne 0) {
            $script:ifeoDetected = $false
            $InstallUiState.InstallLabel.Text = 'Установить автозапуск'
            $errTxt = if (-not [string]::IsNullOrWhiteSpace($out)) { $out } elseif (-not [string]::IsNullOrWhiteSpace($err)) { $err } else { 'Не удалось проверить файлы Antigravity.' }
            Set-StatusView '#FF453A' 'Ошибка проверки' $errTxt '' 'warn' $true
            return
        }
        $lines = $out -split "\r?\n"
        $ver = if ($lines.Count -ge 1 -and $lines[0]) { $lines[0] } else { Get-AppVersion $script:statusDir }
        $wrap = ($lines.Count -ge 2 -and $lines[1] -eq '1')
        $status = if ($lines.Count -ge 3) { $lines[2] } else { 'unknown' }
        $origCount = if ($lines.Count -ge 4) { $lines[3] } else { '0' }
        $chgCount = if ($lines.Count -ge 5) { $lines[4] } else { '0' }
        $ifeoFlag = ($lines.Count -ge 6 -and $lines[5] -eq '1')
        $runCount = if ($lines.Count -ge 7) { [int]$lines[6] } else { 0 }
        $detail = if ($lines.Count -ge 8) { ($lines[7..($lines.Count - 1)] -join ' ').Trim() } else { '' }
        $script:ifeoDetected = $ifeoFlag
        $title = "Antigravity $ver"
        $sibName = Split-Path -Leaf (Get-SiblingPatcherDir $script:statusDir)
        $runSuffix = if ($runCount -gt 0) { " Работает (процессов: $runCount)." } else { '' }

        if ($ifeoFlag) {
            $InstallUiState.InstallLabel.Text = 'Исправить запуск'
            Set-StatusView '#FF9F0A' $title "Найден старый перехват IFEO (ломает запуск, exitCode=57). Нажмите «Исправить запуск» — патч и чаты сохранятся." 'Нужен ремонт' 'warn' $true
        } elseif ($status -eq 'patched' -and $wrap) {
            $InstallUiState.InstallLabel.Text = 'Обновить автозапуск'
            $info = if ($detail) { "$detail$runSuffix" } else { "Файлы в «$sibName» (без IFEO).$runSuffix" }
            Set-StatusView '#30D158' $title "Патч активен ($chgCount). $info" 'Автозапуск включён' 'ok' $false
        } elseif ($status -eq 'original' -and $wrap) {
            $InstallUiState.InstallLabel.Text = 'Пропатчить сейчас'
            Set-StatusView '#64D2FF' $title "Безопасный автозапуск активен ($sibName). Фрагментов для патча: $origCount.$runSuffix" 'Автозапуск включён' 'neutral' $false
        } elseif ($status -eq 'patched') {
            $InstallUiState.InstallLabel.Text = 'Установить автозапуск'
            Set-StatusView '#64D2FF' $title "Патч уже установлен ($chgCount). Можно включить автозапуск через ярлыки (без IFEO).$runSuffix" 'Без автозапуска' 'neutral' $false
        } elseif ($status -eq 'original') {
            $InstallUiState.InstallLabel.Text = 'Установить автозапуск'
            Set-StatusView '#64D2FF' $title "Готово к установке (фрагментов: $origCount). Запуск без IFEO.$runSuffix" '' 'neutral' $false
        } elseif ($status -eq 'mixed') {
            $InstallUiState.InstallLabel.Text = 'Установить автозапуск'
            $msg = if (-not [string]::IsNullOrWhiteSpace($detail)) { $detail } else { 'Обнаружен частичный патч language_server.exe.' }
            Set-StatusView '#FF9F0A' $title $msg 'Частичный патч' 'warn' $true
        } elseif ($status -eq 'error') {
            $InstallUiState.InstallLabel.Text = 'Установить автозапуск'
            $msg = if (-not [string]::IsNullOrWhiteSpace($detail)) { $detail } else { 'Ошибка чтения language_server.exe.' }
            Set-StatusView '#FF453A' $title $msg 'Ошибка чтения' 'warn' $true
        } else {
            $InstallUiState.InstallLabel.Text = 'Установить автозапуск'
            $msg = if (-not [string]::IsNullOrWhiteSpace($detail)) { $detail } else { 'Не удалось распознать структуру language_server.exe.' }
            Set-StatusView '#FF9F0A' $title $msg 'Требуется обновление' 'warn' $true
        }
    } catch {
        $script:ifeoDetected = $false
        $InstallUiState.InstallLabel.Text = 'Установить автозапуск'
        Set-StatusView '#FF453A' 'Ошибка проверки' $_.Exception.Message '' 'warn' $true
    } finally {
        try { $proc.Dispose() } catch {}
    }
})

function Start-LiveStatusCheck {
    Stop-StatusProbe
    $dir = $PathBox.Text.Trim()
    if (!(Test-AntigravityDir $dir)) {
        $script:ifeoDetected = $false
        $InstallUiState.InstallLabel.Text = 'Установить автозапуск'
        Set-StatusView '#FF9F0A' 'Antigravity не найдена' 'Повторите поиск или проверьте установку приложения.'
        return
    }
    $script:statusDir = $dir
    $ver = Get-AppVersion $dir
    Set-StatusView '#64D2FF' "Antigravity $ver" 'Проверка состояния файлов и запуска…' '' 'neutral' $false
    try {
        $p = Start-RusskiCli @('--cli-status', $dir)
        if ($null -eq $p) {
            $script:ifeoDetected = $false
            $InstallUiState.InstallLabel.Text = 'Установить автозапуск'
            Set-StatusView '#FF453A' 'Ошибка проверки' 'Не удалось запустить процесс проверки.' '' 'warn' $true
            return
        }
        $script:statusProc = $p
        $script:statusOutTask = $p.StandardOutput.ReadToEndAsync()
        $script:statusErrTask = $p.StandardError.ReadToEndAsync()
        $script:statusTimer.Start()
    } catch {
        $script:ifeoDetected = $false
        $InstallUiState.InstallLabel.Text = 'Установить автозапуск'
        Set-StatusView '#FF453A' 'Ошибка проверки' $_.Exception.Message '' 'warn' $true
    }
}

$InstallBtn.Add_Click({
    if ($script:ifeoDetected) {
        Start-AutoAction 'repair-launch'
    } else {
        Start-AutoAction 'install'
    }
})

$RestoreBtn.Add_Click({
    $ui = $InstallUiState
    if ($null -ne $ui.Worker -or $ui.IsClosing) { return }
    $onlyLaunch = { Start-AutoAction 'repair-launch' }.GetNewClosure()
    $fullRestore = { Start-AutoAction 'restore' }.GetNewClosure()
    $msg = "«Только запуск» — убирает старый перехват IFEO (с копией .reg), возвращает исходные ярлыки и удаляет «Russki Antigravity»; патч, русский язык, бэкапы и чаты сохраняются.`r`n«Файлы + запуск» — дополнительно возвращает исходный language_server.exe (app.asar и чаты не трогает)."
    Show-ResultModal 'Что восстановить?' $msg $false $onlyLaunch 'Только запуск' 'Файлы + запуск' $fullRestore
})

$ConflictsBtn.Add_Click({
    if ($InstallUiState.InChildDialog -or $InstallUiState.Worker -or $InstallUiState.IsClosing) { return }
    $InstallUiState.InChildDialog = $true
    try {
        $cDir = Get-GlassCacheDir $PathBox.Text.Trim()
        & (Join-Path $PSScriptRoot 'Conflicts.ps1') -OwnerWindow $win -AppPath $PathBox.Text.Trim() -EngineDll $glassDllPath -CacheDir $cDir -Bundled
    } catch {
        Show-ResultModal 'Ошибка поиска старых патчей' $_.Exception.Message $true
    } finally {
        $InstallUiState.InChildDialog = $false
    }
})
$RestoreBtn.ToolTip = 'Восстановить только штатный запуск или также вернуть исходный language_server.exe'
$InstallUiState.InstallLabel.FontSize = 15
$win.Add_Closing({ Stop-StatusProbe })
$win.Add_ContentRendered({
    if ($InstallUiState.WinOpenAnimated) { return }
    $InstallUiState.WinOpenAnimated = $true
    [LiquidWaterManager]::AnimateSurfaceOpen($WinGlassShell, 0.93, 14.0, 260)
    if ($Action -eq 'ifeo-broken') {
        $script:ifeoDetected = $true
        $InstallUiState.InstallLabel.Text = 'Исправить запуск'
        $msg = if (-not [string]::IsNullOrWhiteSpace($ErrorMessage)) { $ErrorMessage } else { 'Обнаружен старый перехват IFEO (exitCode=57). Нажмите «Исправить запуск».' }
        Set-StatusView '#FF9F0A' 'Требуется ремонт запуска' $msg 'Нужен ремонт' 'warn' $true
        $fixNow = { Start-AutoAction 'repair-launch' }.GetNewClosure()
        Show-ResultModal 'Обнаружен старый перехват IFEO' $msg $true $fixNow 'Исправить запуск' 'Позже'
    } elseif ($Action -eq 'error' -and -not [string]::IsNullOrWhiteSpace($ErrorMessage)) {
        Set-StatusView '#FF9F0A' 'Не удалось выполнить операцию' $ErrorMessage 'Требуется обновление' 'warn' $true
        Show-GitHubErrorModal 'Не удалось выполнить операцию' $ErrorMessage
    } elseif ($detected.Found) {
        Start-LiveStatusCheck
    } else {
        [LiquidWaterManager]::AnimateModalOpen($NotFoundOverlay, $NotFoundCardShell)
    }
})
