function Start-LiveStatusCheck {
    $dir = $PathBox.Text.Trim()
    if (!(Test-AntigravityDir $dir)) {
        Set-StatusView '#FF9F0A' 'Выберите папку Antigravity' 'Для проверки нужен файл resources\bin\language_server.exe.'
        return
    }
    $vi = (Get-Item -LiteralPath (Join-Path $dir 'Antigravity.exe')).VersionInfo
    $version = '{0}.{1}.{2}' -f $vi.ProductMajorPart, $vi.ProductMinorPart, $vi.ProductBuildPart
    $title = "Antigravity $version"
    $file = Join-Path $dir 'resources\bin\language_server.exe'
    $InstallBtn.IsEnabled = $false
    $ConflictsBtn.IsEnabled = $false
    $RestoreBtn.IsEnabled = $false
    $BusyBar.Visibility = 'Visible'
    $script:details = $file
    Set-StatusView '#64D2FF' $title 'Читаем файл и проверяем фрагменты…'
    try {
        $params = New-Object Diagnostics.ProcessStartInfo
        $params.FileName = $env:RUSSKI_CHECK
        $params.Arguments = '--scan "' + $file + '"'
        $params.UseShellExecute = $false
        $params.RedirectStandardOutput = $true
        $params.CreateNoWindow = $true
        $script:readerProcess = [Diagnostics.Process]::Start($params)
        $script:checkedTitle = $title
        $InstallUiState.Timer.Start()
    } catch {
        Set-StatusView '#FF9F0A' $title $_.Exception.Message 'Ошибка чтения' 'warn' $true
        Finish-Check
    }
}

function Finish-Check {
    $InstallUiState.Timer.Stop()
    $BusyBar.Visibility = 'Collapsed'
    $InstallBtn.IsEnabled = $true
    $ConflictsBtn.IsEnabled = $true
    $RestoreBtn.IsEnabled = $true
    if ($script:readerProcess) {
        $script:readerProcess.Dispose()
        $script:readerProcess = $null
    }
}

$InstallUiState.Timer.Interval = [TimeSpan]::FromMilliseconds(40)
$InstallUiState.Timer.Add_Tick({
    if ($null -eq $script:readerProcess -or !$script:readerProcess.HasExited) { return }
    try {
        $result = $script:readerProcess.StandardOutput.ReadToEnd().Trim()
        if ($result -notmatch '^(patched|original|mixed|unknown|error) (\d+) (\d+)$') {
            throw 'Проверка прервалась. Попробуйте ещё раз.'
        }
        $state, $original, $changed = $Matches[1], $Matches[2], $Matches[3]
        $summary = "Изменённых фрагментов — $changed. Исходных — $original."
        switch ($state) {
            'patched' { Set-StatusView '#30D158' $script:checkedTitle $summary 'Патч обнаружен' }
            'original' { Set-StatusView '#64D2FF' $script:checkedTitle $summary 'Патч не обнаружен' 'neutral' }
            'mixed' { Set-StatusView '#FF9F0A' $script:checkedTitle $summary 'Частичная замена' 'warn' $true }
            'unknown' {
                $summary = 'Не удалось распознать структуру файла. Проверьте обновления утилиты на GitHub.'
                Set-StatusView '#FF9F0A' $script:checkedTitle $summary 'Результат неясен' 'warn' $true
            }
            'error' {
                $summary = if ($original -eq '32') { 'Файл занят. Дождитесь окончания обновления и повторите проверку.' }
                           elseif ($original -eq '5') { 'Нет доступа к файлу. Проверьте права на чтение.' }
                           else { "Не удалось прочитать файл. Код Windows — $original." }
                Set-StatusView '#FF9F0A' $script:checkedTitle $summary 'Ошибка чтения' 'warn' $true
            }
        }
        $script:details = $summary + [Environment]::NewLine + $script:details
    } catch {
        Set-StatusView '#FF9F0A' $script:checkedTitle $_.Exception.Message 'Ошибка' 'warn' $true
    } finally { Finish-Check }
})
$InstallBtn.Add_Click({ Start-LiveStatusCheck })
$RestoreBtn.Add_Click({ Show-ResultModal 'Результат проверки' $script:details $false })
$ConflictsBtn.Add_Click({ [void](Select-AntigravityFolder) })
$win.Add_Closing({
    $InstallUiState.Timer.Stop()
    if ($null -ne $script:readerProcess) {
        try { if (-not $script:readerProcess.HasExited) { $script:readerProcess.Kill() } } catch {}
        try { $script:readerProcess.Dispose() } catch {}
        $script:readerProcess = $null
    }
})
$win.Add_ContentRendered({
    if ($InstallUiState.WinOpenAnimated) { return }
    $InstallUiState.WinOpenAnimated = $true
    [LiquidWaterManager]::AnimateSurfaceOpen($WinGlassShell, 0.93, 14.0, 260)
    if ($detected.Found) { Start-LiveStatusCheck }
    else { [LiquidWaterManager]::AnimateModalOpen($NotFoundOverlay, $NotFoundCardShell) }
})
