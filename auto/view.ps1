function Show-GitHubErrorModal([string]$Title, [string]$Message) {
    $body = $Message + "`r`nПроверьте наличие новой версии патчера на GitHub."
    $openGitHub = {
        try { Start-Process 'https://github.com/NizeroXs/RUSSKI-ANTIGRAVITY/releases/latest' } catch {}
    }.GetNewClosure()
    Show-ResultModal $Title $body $true $openGitHub 'GitHub ↗' 'Закрыть'
}

$script:statusProc = $null
$script:statusTimer = New-Object System.Windows.Threading.DispatcherTimer
$script:statusTimer.Interval = [TimeSpan]::FromMilliseconds(40)
$script:statusDir = ''

function Stop-StatusProbe {
    $script:statusTimer.Stop()
    if ($null -ne $script:statusProc) {
        try {
            if (-not $script:statusProc.HasExited) { $script:statusProc.Kill() }
        } catch {}
        try { $script:statusProc.Dispose() } catch {}
        $script:statusProc = $null
    }
}

$script:statusTimer.Add_Tick({
    if ($null -eq $script:statusProc -or -not $script:statusProc.HasExited) { return }
    $proc = $script:statusProc
    $script:statusTimer.Stop()
    $script:statusProc = $null
    try {
        $out = $proc.StandardOutput.ReadToEnd().Trim()
        $code = $proc.ExitCode
        if ($code -ne 0) {
            $errTxt = if (-not [string]::IsNullOrWhiteSpace($out)) { $out } else { 'Не удалось проверить файлы Antigravity.' }
            Set-StatusView '#FF453A' 'Ошибка проверки' $errTxt '' 'warn' $true
            return
        }
        $lines = $out -split "\r?\n"
        $ver = if ($lines.Count -ge 1 -and $lines[0]) { $lines[0] } else { Get-AppVersion $script:statusDir }
        $hook = ($lines.Count -ge 2 -and $lines[1] -eq '1')
        $status = if ($lines.Count -ge 3) { $lines[2] } else { 'unknown' }
        $origCount = if ($lines.Count -ge 4) { $lines[3] } else { '0' }
        $chgCount = if ($lines.Count -ge 5) { $lines[4] } else { '0' }
        $detail = if ($lines.Count -ge 6) { ($lines[5..($lines.Count - 1)] -join ' ').Trim() } else { '' }
        $title = "Antigravity $ver"
        $sibName = Split-Path -Leaf (Get-SiblingPatcherDir $script:statusDir)

        if ($status -eq 'patched' -and $hook) {
            $InstallUiState.InstallLabel.Text = 'Обновить перехват'
            Set-StatusView '#30D158' $title "Автоперехват активен ($sibName). Патч установлен ($chgCount)." 'Автопатч включён' 'ok' $false
        } elseif ($status -eq 'original' -and $hook) {
            $InstallUiState.InstallLabel.Text = 'Пропатчить сейчас'
            Set-StatusView '#64D2FF' $title "Автоперехват активен ($sibName). Патч применится при запуске ($origCount)." 'Автопатч включён' 'neutral' $false
        } elseif ($status -eq 'patched') {
            $InstallUiState.InstallLabel.Text = 'Установить и включить автопатч'
            Set-StatusView '#64D2FF' $title "Патч уже установлен ($chgCount), осталось включить автоперехват запуска." 'Без автопатча' 'neutral' $false
        } elseif ($status -eq 'original') {
            $InstallUiState.InstallLabel.Text = 'Установить и включить автопатч'
            Set-StatusView '#64D2FF' $title "Автономная проверка готова к установке (фрагментов: $origCount)." '' 'neutral' $false
        } else {
            $InstallUiState.InstallLabel.Text = 'Установить и включить автопатч'
            $msg = if (-not [string]::IsNullOrWhiteSpace($detail)) { $detail } else { 'Не удалось распознать структуру language_server.exe.' }
            Set-StatusView '#FF9F0A' $title $msg 'Требуется обновление' 'warn' $true
        }
    } catch {
        Set-StatusView '#FF453A' 'Ошибка проверки' $_.Exception.Message '' 'warn' $true
    } finally {
        try { $proc.Dispose() } catch {}
    }
})

function Start-LiveStatusCheck {
    Stop-StatusProbe
    $dir = $PathBox.Text.Trim()
    if (!(Test-AntigravityDir $dir)) {
        Set-StatusView '#FF9F0A' 'Antigravity не найдена' 'Повторите поиск или укажите расположение приложения.'
        return
    }
    $script:statusDir = $dir
    $ver = Get-AppVersion $dir
    Set-StatusView '#64D2FF' "Antigravity $ver" 'Проверка состояния файлов…' '' 'neutral' $false
    try {
        $script:statusProc = Start-RusskiCli @('--cli-status', $dir)
        $script:statusTimer.Start()
    } catch {
        Set-StatusView '#FF453A' 'Ошибка проверки' $_.Exception.Message '' 'warn' $true
    }
}

$InstallBtn.Add_Click({ Start-Action $false })
$RestoreBtn.Add_Click({ Start-Action $true })
$ConflictsBtn.Add_Click({
    if ($InstallUiState.InChildDialog -or $InstallUiState.Worker) { return }
    $InstallUiState.InChildDialog = $true
    try {
        & (Join-Path $PSScriptRoot 'Conflicts.ps1') -OwnerWindow $win -AppPath $PathBox.Text.Trim() -EngineDll $glassDllPath -Bundled
    } catch {
        Show-ResultModal 'Ошибка поиска старых патчей' $_.Exception.Message $true
    } finally {
        $InstallUiState.InChildDialog = $false
    }
})
$RestoreBtn.ToolTip = 'Отключить перехват запуска, восстановить language_server.exe и удалить папку «Antigravity Russki»'
$InstallUiState.InstallLabel.FontSize = 15
$win.Add_Closing({ Stop-StatusProbe })
$win.Add_ContentRendered({
    if ($InstallUiState.WinOpenAnimated) { return }
    $InstallUiState.WinOpenAnimated = $true
    [LiquidWaterManager]::AnimateSurfaceOpen($WinGlassShell, 0.93, 14.0, 260)
    if ($Action -eq 'error' -and -not [string]::IsNullOrWhiteSpace($ErrorMessage)) {
        Set-StatusView '#FF9F0A' 'Не удалось применить патч' $ErrorMessage 'Требуется обновление' 'warn' $true
        Show-GitHubErrorModal 'Не удалось применить патч' $ErrorMessage
    } elseif ($detected.Found) {
        Start-LiveStatusCheck
    } else {
        [LiquidWaterManager]::AnimateModalOpen($NotFoundOverlay, $NotFoundCardShell)
    }
})
