$autoRoot = Join-Path $env:LOCALAPPDATA 'Russki Antigravity\Auto'
$launcher = Join-Path $autoRoot 'Russki Auto.exe'
$registration = Join-Path $autoRoot 'launch.txt'
$desktop = [Environment]::GetFolderPath('DesktopDirectory')
$programs = [Environment]::GetFolderPath('Programs')
$links = @{
    desktop = Join-Path $desktop 'Antigravity.lnk'
    programs = Join-Path $programs 'Antigravity.lnk'
}

function Get-AppVersion([string]$dir) {
    $info = (Get-Item -LiteralPath (Join-Path $dir 'Antigravity.exe')).VersionInfo
    return '{0}.{1}.{2}' -f $info.ProductMajorPart, $info.ProductMinorPart, $info.ProductBuildPart
}

function Get-VerifiedBuild([string]$version) {
    $catalog = Get-Content (Join-Path $PSScriptRoot 'catalog.json') -Raw | ConvertFrom-Json
    $record = $catalog | Where-Object version -eq $version | Select-Object -First 1
    if (!$record) {
        throw "Для Antigravity $version нет данных во встроенном каталоге. Установка остановлена."
    }
    $build = $record.windows.x64
    if ($record.version -cne $version -or
        $build.server_original_sha256 -cnotmatch '^[a-f0-9]{64}$' -or
        $build.server_patched_sha256 -cnotmatch '^[a-f0-9]{64}$' -or
        $build.server_original_sha256 -eq $build.server_patched_sha256 -or
        [int]$record.region_replacements -notin (1..256)) {
        throw "Получены некорректные данные для Antigravity $version."
    }
    return $record
}

function Write-AutoFile([string]$path, [string]$text) {
    $stage = $path + '.' + [guid]::NewGuid().ToString()
    try {
        [IO.File]::WriteAllText($stage, $text, (New-Object Text.UTF8Encoding($false)))
        if ([IO.File]::Exists($path)) { [IO.File]::Replace($stage, $path, [NullString]::Value) }
        else { [IO.File]::Move($stage, $path) }
    } finally { [IO.File]::Delete($stage) }
}

function Test-ManagedLink($shortcut) {
    return $shortcut.TargetPath -eq $launcher -and $shortcut.Arguments -eq '--launch'
}

function Remove-AutoShortcut {
    $shell = New-Object -ComObject WScript.Shell
    foreach ($key in $links.Keys) {
        $path = $links[$key]
        $backup = Join-Path $autoRoot "$key.original"
        if (![IO.File]::Exists($backup)) { continue }
        if ([IO.File]::Exists($path) -and (Test-ManagedLink ($shell.CreateShortcut($path)))) {
            Replace-File $backup $path
        }
        [IO.File]::Delete($backup)
    }
}

function Set-AutoShortcut([string]$dir) {
    $shell = New-Object -ComObject WScript.Shell
    $exe = Join-Path $dir 'Antigravity.exe'
    $source = $env:RUSSKI_SOURCE
    if ($source -ne $launcher -and (!(Test-Path -LiteralPath $launcher) -or (Get-FileSha256 $source) -ne (Get-FileSha256 $launcher))) {
        $tmp = Join-Path $autoRoot ([guid]::NewGuid().ToString() + '.tmp')
        try {
            [IO.File]::Copy($source, $tmp)
            if ((Get-FileSha256 $tmp) -ne (Get-FileSha256 $source)) { throw 'Ошибка копирования лаунчера.' }
            if ([IO.File]::Exists($launcher)) { [IO.File]::Replace($tmp, $launcher, [NullString]::Value) }
            else { [IO.File]::Move($tmp,$launcher) }
        } finally { [IO.File]::Delete($tmp) }
    }
    $count = 0
    foreach ($key in $links.Keys) {
        $path = $links[$key]
        if (![IO.File]::Exists($path)) { continue }
        $shortcut = $shell.CreateShortcut($path)
        if (Test-ManagedLink $shortcut) { $count++; continue }
        if ($shortcut.TargetPath -ne $exe -or $shortcut.Arguments) { continue }
        $backup = Join-Path $autoRoot "$key.original"
        [IO.File]::Copy($path,$backup,$true)
        try {
            $shortcut.TargetPath = $launcher
            $shortcut.Arguments = '--launch'
            $shortcut.Description = 'Antigravity с локальной проверкой патча'
            if (!$shortcut.IconLocation -or $shortcut.IconLocation -eq ',0') { $shortcut.IconLocation = "$exe,0" }
            $shortcut.Save()
            if (!(Test-ManagedLink ($shell.CreateShortcut($path)))) { throw 'Не удалось сохранить ярлык.' }
            $count++
        } catch {
            Replace-File $backup $path
            throw
        }
    }
    if (!$count) { throw 'Нужен обычный ярлык Antigravity на рабочем столе или в меню «Пуск».' }
}

function Invoke-AutoAction {
    if (!(Test-AntigravityDir $AppPath)) { throw 'Укажите папку Antigravity с установленным приложением.' }
    $dir = [IO.Path]::GetFullPath($AppPath).TrimEnd('\')
    [IO.Directory]::CreateDirectory($autoRoot) | Out-Null
    try {
        $lock = [IO.File]::Open((Join-Path $autoRoot 'operation.lock'), 'OpenOrCreate','ReadWrite','None')
    } catch [IO.IOException] {
        throw 'Другая проверка уже выполняется. Дождитесь её завершения.'
    }
    try {
        $saved = if ([IO.File]::Exists($registration)) { [IO.File]::ReadAllLines($registration)[0] }
        if ($saved -and $saved -ne $dir) { throw 'Автопатч уже включён в другой папке. Сначала восстановите прежнюю установку.' }
        if ($Action -eq 'sync' -and !$saved) { throw 'Автопатч отключён. Повторите установку.' }
        $script:ExpectedVersion = Get-AppVersion $dir
        try {
            $record = Get-VerifiedBuild $script:ExpectedVersion
        } catch {
            if ($Action -ne 'restore' -or !$saved) { throw }
            Remove-AutoShortcut
            [IO.File]::Delete($registration)
            return 'Автопатч отключён. Для этой версии нет проверенных данных, поэтому файлы Antigravity сохранены как есть.'
        }
        $script:ExpectedReplacements = [int]$record.region_replacements
        $script:RegionBuilds = @($record.windows.x64)
        $server = Join-Path $dir 'resources\bin\language_server.exe'
        $hash = Get-FileSha256 $server
        if ($hash -notin @($record.windows.x64.server_original_sha256, $record.windows.x64.server_patched_sha256)) {
            if ($Action -eq 'restore' -and $saved) {
                Remove-AutoShortcut
                [IO.File]::Delete($registration)
                return 'Автопатч отключён. Файл отличается от проверенной сборки, поэтому восстановление пропущено.'
            }
            throw "Файл language_server.exe отличается от проверенной сборки $script:ExpectedVersion. Дождитесь окончания обновления или восстановите приложение."
        }
        Select-RegionBuild $server $hash | Out-Null
        if ($Action -eq 'restore') {
            if ($hash -eq $script:RegionPatched) { Invoke-PatchRestore $dir $false | Out-Null }
            Remove-AutoShortcut
            [IO.File]::Delete($registration)
            return 'Автопатч отключён. Исходный компонент Antigravity восстановлен.'
        }
        $changed = $hash -eq $script:RegionOriginal
        try {
            if ($changed) { Invoke-PatchInstall $dir $false $PSScriptRoot | Out-Null }
            $script:Sha256Cache = @{}
            if ((Get-FileSha256 $server) -ne $script:RegionPatched) { throw 'Установленный файл не прошёл проверку.' }
            if ($Action -eq 'install') { Set-AutoShortcut $dir }
            Write-AutoFile $registration ($dir + [Environment]::NewLine + $script:RegionPatched)
        } catch {
            if (!$saved -and $Action -eq 'install') { Remove-AutoShortcut }
            if ($changed -and (Get-FileSha256 $server) -eq $script:RegionPatched) { Invoke-PatchRestore $dir $false | Out-Null }
            throw
        }
        return 'Запускайте Antigravity привычным ярлыком. Проверка выполняется локально.'
    } finally { $lock.Dispose() }
}

if ($Action -in @('install','sync','restore')) {
    if ($Action -ne 'sync') { Invoke-AutoAction; return }
    try { Invoke-AutoAction | Out-Null; return }
    catch { $failure = $_.Exception.Message }
}

$explicitPath = [bool]$AppPath
if (!$explicitPath -and [IO.File]::Exists($registration)) {
    $AppPath = [IO.File]::ReadAllLines($registration)[0]
}
$detected = if (Test-AntigravityDir $AppPath) { [pscustomobject]@{Found=$true; Path=$AppPath} } else { Find-AntigravityLocation }
$targetDir = $detected.Path
$script:ExpectedVersion = if ($detected.Found) { Get-AppVersion $targetDir } else { '' }
$WithRussian = $false
$SkipConflictScan = $true
