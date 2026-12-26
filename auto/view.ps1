function Start-LiveStatusCheck {
    $dir = $PathBox.Text.Trim()
    if (!(Test-AntigravityDir $dir)) {
        Set-StatusView '#FF9F0A' 'Укажите папку Antigravity' 'Нажмите «Папка» и выберите каталог приложения.'
        return
    }
    $title = 'Antigravity ' + (Get-AppVersion $dir)
    $active = (Test-Path -LiteralPath $link) -and [IO.File]::Exists($registration) -and [IO.File]::ReadAllLines($registration)[0] -eq $dir
    if ($active) {
        Set-StatusView '#30D158' $title 'Запускайте через ярлык «Antigravity (автопатч)» на рабочем столе.' 'Автопатч включён'
    } else {
        Set-StatusView '#64D2FF' $title 'На рабочем столе появится ярлык «Antigravity (автопатч)».'
    }
}
$InstallBtn.Add_Click({ Start-Action $false })
$RestoreBtn.Add_Click({ Start-Action $true })
$ConflictsBtn.Add_Click({ if (Select-AntigravityFolder) { Start-LiveStatusCheck } })
$RestoreBtn.ToolTip = 'Отключить автопатч, убрать его ярлык и восстановить оригинал'
$InstallUiState.InstallLabel.FontSize = 15
Start-LiveStatusCheck
$win.Add_ContentRendered({
    if ($InstallUiState.WinOpenAnimated) { return }
    $InstallUiState.WinOpenAnimated = $true
    [LiquidWaterManager]::AnimateSurfaceOpen($WinGlassShell, 0.93, 14.0, 260)
    if ($failure) {
        Set-StatusView '#FF9F0A' 'Не удалось применить патч' $failure '' 'warn' $true
        Show-ResultModal 'Не удалось применить патч' $failure $true
    } elseif (!$detected.Found) {
        [LiquidWaterManager]::AnimateModalOpen($NotFoundOverlay, $NotFoundCardShell)
    }
})
