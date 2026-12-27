param(
    [switch]$ReadOnly,
    [switch]$AutoSelect,
    [switch]$Bundled,
    [string]$AppPath,
    [string]$EngineDll,
    [string]$CacheDir = '',
    $OwnerWindow = $null
)
# Optional legacy Antigravity mod / DNS-patch detector. Changes nothing without explicit user confirmation.
$ErrorActionPreference = 'Stop'
function Get-FileSha256([string]$Path) {
    $sha = [Security.Cryptography.SHA256]::Create()
    $stream = [IO.File]::OpenRead($Path)
    try {
        ([BitConverter]::ToString($sha.ComputeHash($stream)) -replace '-', '').ToLowerInvariant()
    } finally {
        $stream.Dispose()
        $sha.Dispose()
    }
}

function Normalize-FullPath([string]$RawPath) {
    if ([string]::IsNullOrWhiteSpace($RawPath)) { return '' }
    $clean = $RawPath.Trim()
    if ($clean.StartsWith('"')) {
        $q = $clean.IndexOf('"', 1)
        if ($q -gt 1) { $clean = $clean.Substring(1, $q - 1) }
    } elseif ($clean -match '^([^,]+\.exe)(?:\s|,|$)') {
        $clean = $Matches[1]
    }
    $clean = $clean.Trim('"', ' ')
    try { return ([IO.Path]::GetFullPath($clean).TrimEnd('\')) } catch { return '' }
}

function Test-IsReparsePoint([string]$Path) {
    try {
        $item = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
        return (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0)
    } catch {
        return $true
    }
}

function Get-Win32Processes([string]$Filter) {
    if (Get-Command Get-CimInstance -ErrorAction SilentlyContinue) {
        return @(Get-CimInstance Win32_Process -Filter $Filter -ErrorAction Stop)
    }
    return @(Get-WmiObject Win32_Process -Filter $Filter -ErrorAction Stop)
}

function Get-DirSnapshot([string]$DirPath) {
    $pending = New-Object 'System.Collections.Generic.Stack[string]'
    $pending.Push($DirPath)
    $files = @(while ($pending.Count) {
        foreach ($entry in Get-ChildItem -LiteralPath ($pending.Pop()) -Force -ErrorAction Stop) {
            if ($entry.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Вложенная ссылка в каталоге.' }
            if ($entry.PSIsContainer) { $pending.Push($entry.FullName) } else { $entry }
        }
    })
    $names = @($files | Sort-Object FullName | ForEach-Object {
        $_.FullName.Substring($DirPath.Length) + ':' + $_.Length + ':' + (Get-FileSha256 $_.FullName)
    })
    return ("$($files.Count)|" + ($names -join ';'))
}

$oldTasks = @('AG Unlocker DNS', 'AG Unlocker Watchdog')

$progDataAGUnlocker = [IO.Path]::GetFullPath((Join-Path $env:ProgramData 'AGUnlocker')).TrimEnd('\')
$progDataBypassRu   = [IO.Path]::GetFullPath((Join-Path $env:ProgramData 'AntigravityBypassRussia')).TrimEnd('\')
$localAGUnlocker    = [IO.Path]::GetFullPath((Join-Path $env:LOCALAPPDATA 'AGUnlocker')).TrimEnd('\')
$localBypass        = [IO.Path]::GetFullPath((Join-Path $env:LOCALAPPDATA 'AntigravityBypass')).TrimEnd('\')
$localAgyUnlock     = [IO.Path]::GetFullPath((Join-Path $env:LOCALAPPDATA 'agy-unlock')).TrimEnd('\')

$helper = [IO.Path]::GetFullPath((Join-Path $progDataAGUnlocker 'ag_dns.exe'))
$knownHelpers = @(
    $helper,
    [IO.Path]::GetFullPath((Join-Path $progDataBypassRu 'ag_dns.exe')),
    [IO.Path]::GetFullPath((Join-Path $localAGUnlocker 'ag_dns.exe'))
)

$knownModDirs = @(
    @{ Path = $progDataBypassRu;  Tag = 'AntigravityBypassRussia';            NeedsAdmin = $true },
    @{ Path = $progDataAGUnlocker; Tag = 'AG Unlocker (ProgramData)';         NeedsAdmin = $true },
    @{ Path = $localAGUnlocker;    Tag = 'AG Unlocker (LocalAppData)';        NeedsAdmin = $false },
    @{ Path = $localBypass;        Tag = 'AntigravityBypass (LocalAppData)';  NeedsAdmin = $false },
    @{ Path = $localAgyUnlock;     Tag = 'agy-unlock (LocalAppData)';         NeedsAdmin = $false }
)

function Test-KnownHelperPath([string]$CandidatePath, [string[]]$Helpers = $script:knownHelpers) {
    $norm = Normalize-FullPath $CandidatePath
    if ([string]::IsNullOrWhiteSpace($norm)) { return $false }
    foreach ($kh in $Helpers) {
        if ($norm.Equals($kh, [StringComparison]::OrdinalIgnoreCase)) { return $true }
    }
    return $false
}

$oldDomains = @(
    'aicode.googleapis.com', 'daily-cloudcode-pa.googleapis.com', 'cloudcode-pa.googleapis.com',
    'generativelanguage.googleapis.com', '.generativelanguage.googleapis.com',
    '.gemini.google.com', 'gemini.google.com', '.gemini.google', 'gemini.google',
    '.gemini.gstatic.com', '.bard.google.com', '.generativeai.google', '.aistudio.google.com',
    'aistudio.google.com', '.ai.studio', 'ai.studio', '.ai.google.dev', 'ai.google.dev',
    '.makersuite.google.com', 'makersuite.google.com', '.alkalicore-pa.clients6.google.com',
    '.alkalimakersuite-pa.clients6.google.com', '.webchannel-alkalimakersuite-pa.clients6.google.com',
    '.alkalimakersuite-pa.googleapis.com', '.alkalimakersuiteapplets.pa.googleapis.com',
    '.notebooklm-pa.googleapis.com', '.notebooklm.googleapis.com', '.notebooklm.google',
    '.notebooklm.google.com', '.jules.google', '.jules.google.com', '.aisandbox-pa.googleapis.com',
    '.deepmind.com', '.deepmind.google', 'deepmind.google', '.aiplatform.googleapis.com',
    '.s-aiplatform.googleapis.com'
)
$comments = @('AG_UNLOCKER_NRPT_V2', 'ANTIGRAVITY-BYPASS-RUSSIA')
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
$hosts = Join-Path $env:SystemRoot 'System32\drivers\etc\hosts'
$blockPattern = '(?ms)^# BEGIN ANTIGRAVITY-BYPASS-RUSSIA\r?\n.*?^# END ANTIGRAVITY-BYPASS-RUSSIA(?:\r?\n|$)'
$items = New-Object System.Collections.ArrayList
$warnings = New-Object System.Collections.ArrayList

function Add-Candidate([string]$Kind, [string]$Id, [string]$Label, [string]$Snapshot, [bool]$NeedsAdmin) {
    [void]$items.Add([pscustomobject]@{ Kind = $Kind; Id = $Id; Label = $Label; Snapshot = $Snapshot; NeedsAdmin = $NeedsAdmin })
}

function Task-Matches($Task, [string]$Name, [string[]]$Helpers = $script:knownHelpers) {
    if (!$Task -or @($Task.Actions).Count -ne 1) { return $false }
    $execPath = Normalize-FullPath ([string]$Task.Actions[0].Execute)
    if (-not (Test-KnownHelperPath $execPath $Helpers)) { return $false }
    if ($Name -eq 'AG Unlocker DNS') { return ([string]$Task.Actions[0].Arguments -ceq '--dns-forwarder') }
    if ($Name -eq 'AG Unlocker Watchdog') { return ([string]$Task.Actions[0].Arguments -ceq '--watchdog') }
    return $true
}

function Rule-Snapshot($Rule) {
    return ([ordered]@{
        Name = [string]$Rule.Name
        Comment = [string]$Rule.Comment
        Namespace = @($Rule.Namespace | ForEach-Object { [string]$_ })
        NameServers = @($Rule.NameServers | ForEach-Object { [string]$_ })
    } | ConvertTo-Json -Compress -Depth 5)
}

function Invoke-ConflictScan([string]$TargetAppPath, [bool]$AdminFlag, [string[]]$TasksToCheck, [string[]]$HelpersToCheck, [object[]]$ModDirsToCheck, [string[]]$DomainsToCheck, [string[]]$NrptComments, [string]$HostsPath, [string]$HostsBlockPattern) {
    $scanItems = New-Object System.Collections.ArrayList
    $scanWarnings = New-Object System.Collections.ArrayList

    $addCand = {
        param([string]$Kind, [string]$Id, [string]$Label, [string]$Snapshot, [bool]$NeedsAdmin)
        [void]$scanItems.Add([pscustomobject]@{ Kind = $Kind; Id = $Id; Label = $Label; Snapshot = $Snapshot; NeedsAdmin = $NeedsAdmin })
    }

    # 1. Detect active ag_dns.exe processes first so user sees running task-manager binaries immediately
    try {
        $procs = Get-Win32Processes "Name = 'ag_dns.exe'"
        foreach ($process in @($procs)) {
            if (!$process) { continue }
            $procId = [string]$process.ProcessId
            if ($process.ExecutablePath) {
                $exeFull = Normalize-FullPath ([string]$process.ExecutablePath)
                if (Test-KnownHelperPath $exeFull $HelpersToCheck) {
                    & $addCand 'process' $procId "Запущенный процесс ag_dns.exe (PID $procId): $exeFull" $exeFull $true
                    [void]$scanWarnings.Add("Процесс ag_dns.exe запущен (PID $procId). Отметьте его для остановки перед удалением файлов.")
                }
            } else {
                [void]$scanWarnings.Add("Найден процесс ag_dns.exe (PID $procId), но путь недоступен.")
                if (-not $AdminFlag) {
                    & $addCand 'process-unverified' $procId "Процесс ag_dns.exe (PID $procId) — проверка и остановка" 'unverified-nonadmin' $true
                }
            }
        }
    } catch { [void]$scanWarnings.Add('Не удалось проверить запущенный процесс ag_dns.exe.') }

    # 2. Scheduled tasks (known AG Unlocker tasks + any task executing a known ag_dns.exe helper)
    if (Get-Command Get-ScheduledTask -ErrorAction SilentlyContinue) {
        $seenTasks = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
        foreach ($name in $TasksToCheck) {
            try {
                $task = Get-ScheduledTask -TaskName $name -TaskPath '\' -ErrorAction SilentlyContinue
                if (Task-Matches $task $name $HelpersToCheck) {
                    $xml = Export-ScheduledTask -TaskName $name -TaskPath '\' -ErrorAction Stop
                    $taskKey = "\|$name"
                    if ($seenTasks.Add($taskKey)) {
                        & $addCand 'task' $taskKey "Задание планировщика: $name" $xml $true
                    }
                }
            } catch { [void]$scanWarnings.Add("Не удалось проверить задание $name.") }
        }

        try {
            $allTasks = @(Get-ScheduledTask -ErrorAction SilentlyContinue)
            foreach ($t in $allTasks) {
                if (!$t -or !$t.TaskName) { continue }
                $tPath = if ($t.TaskPath) { [string]$t.TaskPath } else { '\' }
                $taskKey = "$tPath|$($t.TaskName)"
                if ($seenTasks.Contains($taskKey)) { continue }
                $execMatches = $false
                foreach ($act in @($t.Actions)) {
                    if ($act -and $act.Execute -and (Test-KnownHelperPath ([string]$act.Execute) $HelpersToCheck)) {
                        $execMatches = $true
                        break
                    }
                }
                if ($execMatches) {
                    try {
                        $xml = Export-ScheduledTask -TaskName $t.TaskName -TaskPath $tPath -ErrorAction Stop
                        if ($seenTasks.Add($taskKey)) {
                            & $addCand 'task' $taskKey "Задание планировщика: $tPath$($t.TaskName)" $xml $true
                        }
                    } catch {}
                }
            }
        } catch {}
    } else { [void]$scanWarnings.Add('Проверка заданий планировщика недоступна.') }

    # 3. Windows Services pointing strictly to known ag_dns.exe paths
    try {
        $svcs = if (Get-Command Get-CimInstance -ErrorAction SilentlyContinue) {
            Get-CimInstance Win32_Service -Filter "PathName LIKE '%ag_dns%'" -ErrorAction SilentlyContinue
        } else {
            Get-WmiObject Win32_Service -Filter "PathName LIKE '%ag_dns%'" -ErrorAction SilentlyContinue
        }
        foreach ($svc in @($svcs)) {
            if (!$svc -or -not ($svc.PSObject.Properties['PathName']) -or [string]::IsNullOrWhiteSpace($svc.PathName)) { continue }
            $svcPath = Normalize-FullPath ([string]$svc.PathName)
            if (Test-KnownHelperPath $svcPath $HelpersToCheck) {
                $svcSnap = (@{ Name = [string]$svc.Name; DisplayName = [string]$svc.DisplayName; PathName = [string]$svc.PathName; StartMode = [string]$svc.StartMode } | ConvertTo-Json -Compress)
                & $addCand 'service' ([string]$svc.Name) "Служба Windows: $($svc.Name) ($svcPath)" $svcSnap $true
            }
        }
    } catch {}

    # 4. Known NRPT DNS rules (avoid loading heavy DnsClient module if registry has no NRPT policies, unless mocked)
    $nrptReg = 'HKLM:\SYSTEM\CurrentControlSet\Services\Dnscache\Parameters\DnsPolicyConfig'
    $nrptHasReg = (Test-Path -LiteralPath $nrptReg) -and (@(Get-ChildItem -LiteralPath $nrptReg -ErrorAction SilentlyContinue).Count -gt 0)
    $nrptMocked = (Test-Path 'Function:\Get-DnsClientNrptRule')
    if ($nrptHasReg -or $nrptMocked) {
        if (Get-Command Get-DnsClientNrptRule -ErrorAction SilentlyContinue) {
            try {
                foreach ($rule in @(Get-DnsClientNrptRule -ErrorAction Stop)) {
                    $domains = @($rule.Namespace | ForEach-Object { [string]$_ })
                    if ($rule.Comment -in $NrptComments -and $domains.Count -eq 1 -and $domains[0] -in $DomainsToCheck) {
                        $label = "DNS-правило NRPT: $($domains[0]) ($($rule.Comment))"
                        & $addCand 'nrpt' ([string]$rule.Name) $label (Rule-Snapshot $rule) $true
                    }
                }
            } catch { [void]$scanWarnings.Add('Не удалось проверить DNS-правила. Запустите проверку от имени администратора.') }
        } else { [void]$scanWarnings.Add('Проверка DNS-правил недоступна.') }
    }

    # 5. Proxy environment variables
    foreach ($scopeInfo in @(
        @{ Scope = 'User'; Kind = 'env'; NeedsAdmin = $false; Prefix = 'Переменная пользователя' },
        @{ Scope = 'Machine'; Kind = 'env-machine'; NeedsAdmin = $true; Prefix = 'Системная переменная' }
    )) {
        try {
            $envValue = [Environment]::GetEnvironmentVariable('AG_LS_PROXY', $scopeInfo.Scope)
            if ($envValue -ceq 'http://127.0.0.1:53129') {
                & $addCand $scopeInfo.Kind 'AG_LS_PROXY' "$($scopeInfo.Prefix) AG_LS_PROXY (127.0.0.1:53129)" $envValue $scopeInfo.NeedsAdmin
            }
        } catch { [void]$scanWarnings.Add("Не удалось проверить переменную AG_LS_PROXY ($($scopeInfo.Scope)).") }
    }

    # 6. Marked ANTIGRAVITY-BYPASS-RUSSIA hosts block
    try {
        if (Test-Path -LiteralPath $HostsPath -PathType Leaf) {
            $bytes = [IO.File]::ReadAllBytes($HostsPath)
            $text = [Text.Encoding]::GetEncoding(28591).GetString($bytes)
            $hostsMatches = [regex]::Matches($text, $HostsBlockPattern)
            if ($hostsMatches.Count -eq 1) {
                & $addCand 'hosts' 'hosts' 'Отмеченный блок ANTIGRAVITY-BYPASS-RUSSIA в hosts' (Get-FileSha256 $HostsPath) $true
            } elseif ($hostsMatches.Count -gt 1) {
                [void]$scanWarnings.Add('Найдено несколько блоков ANTIGRAVITY-BYPASS-RUSSIA в hosts. Автоматическое изменение отключено.')
            }
        }
    } catch { [void]$scanWarnings.Add('Не удалось проверить файл hosts.') }

    # 7. Dedicated legacy mod directories (AntigravityBypassRussia, AGUnlocker, AntigravityBypass, agy-unlock)
    foreach ($entry in $ModDirsToCheck) {
        $dirPath = $entry.Path
        if (-not (Test-Path -LiteralPath $dirPath -PathType Container)) { continue }
        if (Test-IsReparsePoint $dirPath) {
            [void]$scanWarnings.Add("Папка $dirPath является ссылкой и пропущена в целях безопасности.")
            continue
        }
        try {
            $snap = Get-DirSnapshot $dirPath
            $hasDnsExe = Test-Path -LiteralPath (Join-Path $dirPath 'ag_dns.exe') -PathType Leaf
            $fileCount = @($snap.Split('|')[0])[0]
            $detail = if ($hasDnsExe) { "включая ag_dns.exe, файлов: $fileCount" } else { "файлов: $fileCount" }
            & $addCand 'dir' $dirPath "Папка $($entry.Tag) ($detail): $dirPath" $snap ([bool]$entry.NeedsAdmin)
        } catch {
            [void]$scanWarnings.Add("Папку $dirPath оставлено без изменений; проверьте её вручную.")
        }
    }

    # 8. Detect explicit markers of third-party patchers safely (never delete unknown tools)
    try {
        $regionFixBin = Join-Path $env:LOCALAPPDATA 'Programs\AntigravityRegionFix\bin'
        if (Test-Path -LiteralPath $regionFixBin -PathType Container) {
            foreach ($scriptFile in @(Get-ChildItem -LiteralPath $regionFixBin -File -ErrorAction SilentlyContinue)) {
                if ($scriptFile.Length -le 65536) {
                    $content = [IO.File]::ReadAllText($scriptFile.FullName, [Text.Encoding]::UTF8)
                    if ($content -match '# antigravity-region-fix launcher') {
                        [void]$scanWarnings.Add("Обнаружен сторонний загрузчик antigravity-region-fix: $($scriptFile.FullName). Он не удаляется автоматически.")
                        break
                    }
                }
            }
        }
    } catch {}

    if (-not [string]::IsNullOrWhiteSpace($TargetAppPath)) {
        try {
            $srvDir = Join-Path $TargetAppPath 'resources\bin'
            if (Test-Path -LiteralPath $srvDir -PathType Container) {
                $sidecars = @('language_server.exe.agybak', 'language_server.exe.pagy.json') | Where-Object { Test-Path -LiteralPath (Join-Path $srvDir $_) -PathType Leaf }
                if ($sidecars.Count -gt 0) {
                    [void]$scanWarnings.Add('Обнаружены файлы стороннего патча рядом с language_server.exe (' + ($sidecars -join ', ') + '). Если основной файл изменён, сначала восстановите оригинал прежним патчером.')
                }
            }
        } catch {}
    }

    return @{ Items = [object[]]$scanItems.ToArray(); Warnings = [object[]]$scanWarnings.ToArray() }
}

if ($ReadOnly) {
    $scanRes = Invoke-ConflictScan $AppPath $isAdmin $oldTasks $knownHelpers $knownModDirs $oldDomains $comments $hosts $blockPattern
    [pscustomobject]@{
        Administrator = $isAdmin
        Candidates = @($scanRes.Items | ForEach-Object { [pscustomobject]@{ Type = $_.Kind; Id = $_.Id; Label = $_.Label; NeedsAdmin = $_.NeedsAdmin } })
        Warnings = @($scanRes.Warnings)
    } | ConvertTo-Json -Depth 6
    return
}
Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase

if (-not [string]::IsNullOrWhiteSpace($CacheDir)) {
    $glassCacheDir = $CacheDir
} elseif ($Bundled) {
    $glassCacheDir = Join-Path $env:TEMP 'RusskiAuto-Cache'
} else {
    $glassCacheDir = Join-Path $env:LOCALAPPDATA 'Antigravity-RU-Patcher\cache'
}
$loadedDllPath = ''
$glassLoaded = $false
$testLoaded = {
    return (($null -ne ('LiquidGlassRenderer' -as [Type])) -and
            ($null -ne ([LiquidGlassRenderer].GetField('PillBleed'))) -and
            ($null -ne ([LiquidGlassRenderer].GetField('LensRevision'))) -and
            ($null -ne ([LiquidGlassRenderer].GetMethod('LoadOrRenderConflictsTextures'))) -and
            ($null -ne ([LiquidWaterManager].GetMethod('AnimateWindowClose'))) -and
            ($null -ne ([LiquidWaterManager].GetMethod('DisposeWorkerAsync'))))
}

if (& $testLoaded) {
    $glassLoaded = $true
    if (-not [string]::IsNullOrWhiteSpace($EngineDll) -and (Test-Path -LiteralPath $EngineDll -PathType Leaf)) {
        $loadedDllPath = $EngineDll
    }
} elseif (-not [string]::IsNullOrWhiteSpace($EngineDll) -and (Test-Path -LiteralPath $EngineDll -PathType Leaf)) {
    try {
        [void][Reflection.Assembly]::LoadFrom($EngineDll)
        if (& $testLoaded) {
            $glassLoaded = $true
            $loadedDllPath = $EngineDll
        }
    } catch { $glassLoaded = $false }
}
if (-not $glassLoaded) {
    $installScriptPath = Join-Path $PSScriptRoot 'Install.ps1'
    if (!(Test-Path -LiteralPath $installScriptPath)) {
        throw 'Не найден файл Install.ps1 для загрузки движка интерфейса.'
    }
    $installText = [IO.File]::ReadAllText($installScriptPath, [Text.Encoding]::UTF8)
    $csMatch = [regex]::Match($installText, "(?s)\`$glassCs\s*=\s*@'\r?\n(.*?)\r?\n'@")
    if (-not $csMatch.Success) {
        throw 'Не удалось загрузить модуль LiquidGlassRenderer из Install.ps1.'
    }
    $glassCs = $csMatch.Groups[1].Value
    $csSha = [Security.Cryptography.SHA256]::Create()
    try {
        $csTag = ([BitConverter]::ToString($csSha.ComputeHash([Text.Encoding]::UTF8.GetBytes($glassCs))) -replace '-', '').Substring(0, 16).ToLowerInvariant()
    } finally {
        $csSha.Dispose()
    }
    $glassDllPath = Join-Path $glassCacheDir ("GlassEngine_" + $csTag + ".dll")
    if (Test-Path -LiteralPath $glassDllPath -PathType Leaf) {
        try {
            [void][Reflection.Assembly]::LoadFrom($glassDllPath)
            if (& $testLoaded) {
                $glassLoaded = $true
                $loadedDllPath = $glassDllPath
            }
        } catch { $glassLoaded = $false }
    }
    if (-not $glassLoaded) {
        $refs = @('System.Drawing', 'System.Windows.Forms', 'PresentationCore', 'WindowsBase', 'PresentationFramework', 'System.Xaml')
        try {
            New-Item -ItemType Directory -Force -Path $glassCacheDir | Out-Null
            if (Test-Path -LiteralPath $glassDllPath) { Remove-Item -LiteralPath $glassDllPath -Force -ErrorAction SilentlyContinue }
            Add-Type -ReferencedAssemblies $refs -OutputAssembly $glassDllPath -TypeDefinition $glassCs
            [void][Reflection.Assembly]::LoadFrom($glassDllPath)
            $loadedDllPath = $glassDllPath
        } catch {
            Add-Type -ReferencedAssemblies $refs -TypeDefinition $glassCs
            $loadedDllPath = $csTag
        }
    }
}
$dllTag = if (-not [string]::IsNullOrWhiteSpace($loadedDllPath)) { ([IO.Path]::GetFileNameWithoutExtension($loadedDllPath) -replace '^GlassEngine_', '') } else { 'mem' }

$dpiScale = 1.25
try {
    $appliedDpi = [Microsoft.Win32.Registry]::GetValue('HKEY_CURRENT_USER\Control Panel\Desktop\WindowMetrics', 'AppliedDPI', $null)
    if ($null -eq $appliedDpi) {
        $appliedDpi = [Microsoft.Win32.Registry]::GetValue('HKEY_CURRENT_USER\Control Panel\Desktop', 'LogPixels', 96)
    }
    if ($null -ne $appliedDpi -and [int]$appliedDpi -ge 96) {
        $dpiScale = [Math]::Max(1.0, [Math]::Min(2.0, ([double][int]$appliedDpi) / 96.0))
    }
} catch {}
$renderScale = [Math]::Max(1.5, $dpiScale)

$W = 780; $H = 560
$confTexTag = ($dllTag + '_' + $W + 'x' + $H + '_' + ([int][Math]::Round($renderScale * 100)).ToString())
$confCachePath = Join-Path $glassCacheDir ("TexCache_Conflicts_" + $confTexTag + ".bin")
$tex = [LiquidGlassRenderer]::LoadOrRenderConflictsTextures($W, $H, $renderScale, $PSScriptRoot, $confCachePath)
$sceneBmp          = $tex[0]
$resultCardBmp     = $tex[1]
$btnApplyNorm      = $tex[2][0];  $btnApplyHov      = $tex[2][1];  $btnApplyPress      = $tex[2][2]
$btnSelNorm        = $tex[3][0];  $btnSelHov        = $tex[3][1];  $btnSelPress        = $tex[3][2]
$btnCloseFootNorm  = $tex[4][0];  $btnCloseFootHov  = $tex[4][1];  $btnCloseFootPress  = $tex[4][2]
$btnElevNorm       = $tex[5][0];  $btnElevHov       = $tex[5][1];  $btnElevPress       = $tex[5][2]
$btnWinCloseNorm   = $tex[6][0];  $btnWinCloseHov   = $tex[6][1];  $btnWinClosePress   = $tex[6][2]
$btnResultOkNorm   = $tex[7][0];  $btnResultOkHov   = $tex[7][1];  $btnResultOkPress   = $tex[7][2]
$btnResultYesNorm  = $tex[8][0];  $btnResultYesHov  = $tex[8][1];  $btnResultYesPress  = $tex[8][2]
$btnResultNoNorm   = $tex[9][0];  $btnResultNoHov   = $tex[9][1];  $btnResultNoPress   = $tex[9][2]
$btnResultClsNorm  = $tex[10][0]; $btnResultClsHov  = $tex[10][1]; $btnResultClsPress  = $tex[10][2]

$elevateVisibility = 'Collapsed'
$statusDotColor = '#64D2FF'

[xml]$xaml = @"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Поиск и удаление прошлых патчеров Antigravity"
        Width="$W" Height="$H"
        WindowStartupLocation="CenterScreen"
        WindowStyle="None"
        AllowsTransparency="True"
        Background="Transparent"
        ResizeMode="NoResize"
        TextOptions.TextFormattingMode="Ideal"
        TextOptions.TextRenderingMode="Grayscale"
        RenderOptions.EdgeMode="Unspecified"
        FontFamily="SF Pro Display, SF Pro Text, Segoe UI Variable Display, Segoe UI Variable Text, Inter, Segoe UI">
    <Window.Resources>
        <ControlTemplate x:Key="GlassButtonTemplate" TargetType="Button">
            <Grid x:Name="BtnRoot" Background="Transparent" ClipToBounds="False" UseLayoutRounding="False">
                <Border x:Name="BtnGlow" CornerRadius="21" Margin="1" Opacity="0" IsHitTestVisible="False" Background="#300071EF"/>
                <Image x:Name="ImgNorm" Margin="-8" Stretch="Fill" IsHitTestVisible="False" RenderOptions.BitmapScalingMode="HighQuality" Source="{Binding Tag.Normal, RelativeSource={RelativeSource TemplatedParent}}"/>
                <Image x:Name="ImgHov" Margin="-8" Stretch="Fill" Opacity="0" IsHitTestVisible="False" RenderOptions.BitmapScalingMode="HighQuality" Source="{Binding Tag.Hover, RelativeSource={RelativeSource TemplatedParent}}"/>
                <Image x:Name="ImgPress" Margin="-8" Stretch="Fill" Opacity="0" IsHitTestVisible="False" RenderOptions.BitmapScalingMode="HighQuality" Source="{Binding Tag.Pressed, RelativeSource={RelativeSource TemplatedParent}}"/>
                <Image x:Name="ImgWater" Margin="-8" Stretch="Fill" Visibility="Collapsed" IsHitTestVisible="False" RenderOptions.BitmapScalingMode="LowQuality"/>
                <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center" RecognizesAccessKey="True"/>
            </Grid>
            <ControlTemplate.Triggers>
                <Trigger Property="IsMouseOver" Value="True">
                    <Trigger.EnterActions>
                        <BeginStoryboard>
                            <Storyboard>
                                <DoubleAnimation Storyboard.TargetName="ImgHov" Storyboard.TargetProperty="Opacity" To="1" Duration="0:0:0.15"/>
                            </Storyboard>
                        </BeginStoryboard>
                    </Trigger.EnterActions>
                    <Trigger.ExitActions>
                        <BeginStoryboard>
                            <Storyboard>
                                <DoubleAnimation Storyboard.TargetName="ImgHov" Storyboard.TargetProperty="Opacity" To="0" Duration="0:0:0.16"/>
                            </Storyboard>
                        </BeginStoryboard>
                    </Trigger.ExitActions>
                </Trigger>
                <Trigger Property="IsPressed" Value="True">
                    <Trigger.EnterActions>
                        <BeginStoryboard>
                            <Storyboard>
                                <DoubleAnimation Storyboard.TargetName="ImgPress" Storyboard.TargetProperty="Opacity" To="1" Duration="0:0:0.10"/>
                            </Storyboard>
                        </BeginStoryboard>
                    </Trigger.EnterActions>
                    <Trigger.ExitActions>
                        <BeginStoryboard>
                            <Storyboard>
                                <DoubleAnimation Storyboard.TargetName="ImgPress" Storyboard.TargetProperty="Opacity" To="0" Duration="0:0:0.15"/>
                            </Storyboard>
                        </BeginStoryboard>
                    </Trigger.ExitActions>
                </Trigger>
                <Trigger Property="IsEnabled" Value="False">
                    <Setter TargetName="BtnRoot" Property="Opacity" Value="0.52"/>
                </Trigger>
            </ControlTemplate.Triggers>
        </ControlTemplate>
        <Style x:Key="GlassCheckBoxStyle" TargetType="CheckBox">
            <Setter Property="Foreground" Value="#F2F8FF"/>
            <Setter Property="FontSize" Value="12.5"/>
            <Setter Property="Padding" Value="8,4,8,4"/>
            <Setter Property="Cursor" Value="Hand"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="CheckBox">
                        <Border Background="Transparent" Padding="{TemplateBinding Padding}">
                            <StackPanel Orientation="Horizontal" VerticalAlignment="Center">
                                <Border x:Name="Box" Width="18" Height="18" CornerRadius="6" BorderThickness="1.2"
                                        BorderBrush="#99DCEEFF" Background="#2809152B" VerticalAlignment="Center" Margin="0,0,10,0">
                                    <TextBlock x:Name="Mark" Text="✓" Foreground="#FFFFFFFF" FontSize="12" FontWeight="Bold"
                                               HorizontalAlignment="Center" VerticalAlignment="Center" Visibility="Collapsed"/>
                                </Border>
                                <ContentPresenter VerticalAlignment="Center"/>
                            </StackPanel>
                        </Border>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsChecked" Value="True">
                                <Setter TargetName="Box" Property="Background" Value="#CC0A84FF"/>
                                <Setter TargetName="Box" Property="BorderBrush" Value="#E6FFFFFF"/>
                                <Setter TargetName="Mark" Property="Visibility" Value="Visible"/>
                            </Trigger>
                            <Trigger Property="IsMouseOver" Value="True">
                                <Setter TargetName="Box" Property="BorderBrush" Value="#FFFFFFFF"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>
        <Style x:Key="IosScrollThumbStyle" TargetType="Thumb">
            <Setter Property="IsTabStop" Value="False"/>
            <Setter Property="Focusable" Value="False"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="Thumb">
                        <Border x:Name="ThumbPill" CornerRadius="3" Background="#48E6F4FF" Margin="1"/>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsMouseOver" Value="True">
                                <Setter TargetName="ThumbPill" Property="Background" Value="#88E6F4FF"/>
                            </Trigger>
                            <Trigger Property="IsDragging" Value="True">
                                <Setter TargetName="ThumbPill" Property="Background" Value="#C0FFFFFF"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>
        <Style x:Key="IosScrollPageBtnStyle" TargetType="RepeatButton">
            <Setter Property="IsTabStop" Value="False"/>
            <Setter Property="Focusable" Value="False"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="RepeatButton">
                        <Border Background="Transparent"/>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>
        <Style TargetType="ScrollBar">
            <Setter Property="Stylus.IsFlicksEnabled" Value="False"/>
            <Setter Property="Foreground" Value="#48E6F4FF"/>
            <Setter Property="Background" Value="Transparent"/>
            <Setter Property="Width" Value="7"/>
            <Setter Property="MinWidth" Value="7"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="ScrollBar">
                        <Grid Background="Transparent" Margin="1,2,1,2">
                            <Track x:Name="PART_Track" IsDirectionReversed="True" Focusable="False">
                                <Track.DecreaseRepeatButton>
                                    <RepeatButton Command="{x:Static ScrollBar.PageUpCommand}" Style="{StaticResource IosScrollPageBtnStyle}"/>
                                </Track.DecreaseRepeatButton>
                                <Track.IncreaseRepeatButton>
                                    <RepeatButton Command="{x:Static ScrollBar.PageDownCommand}" Style="{StaticResource IosScrollPageBtnStyle}"/>
                                </Track.IncreaseRepeatButton>
                                <Track.Thumb>
                                    <Thumb Style="{StaticResource IosScrollThumbStyle}"/>
                                </Track.Thumb>
                            </Track>
                        </Grid>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
            <Style.Triggers>
                <Trigger Property="Orientation" Value="Horizontal">
                    <Setter Property="Width" Value="Auto"/>
                    <Setter Property="MinWidth" Value="0"/>
                    <Setter Property="Height" Value="7"/>
                    <Setter Property="MinHeight" Value="7"/>
                    <Setter Property="Template">
                        <Setter.Value>
                            <ControlTemplate TargetType="ScrollBar">
                                <Grid Background="Transparent" Margin="2,1,2,1">
                                    <Track x:Name="PART_Track" IsDirectionReversed="False" Focusable="False">
                                        <Track.DecreaseRepeatButton>
                                            <RepeatButton Command="{x:Static ScrollBar.PageLeftCommand}" Style="{StaticResource IosScrollPageBtnStyle}"/>
                                        </Track.DecreaseRepeatButton>
                                        <Track.IncreaseRepeatButton>
                                            <RepeatButton Command="{x:Static ScrollBar.PageRightCommand}" Style="{StaticResource IosScrollPageBtnStyle}"/>
                                        </Track.IncreaseRepeatButton>
                                        <Track.Thumb>
                                            <Thumb Style="{StaticResource IosScrollThumbStyle}"/>
                                        </Track.Thumb>
                                    </Track>
                                </Grid>
                            </ControlTemplate>
                        </Setter.Value>
                    </Setter>
                </Trigger>
            </Style.Triggers>
        </Style>
    </Window.Resources>
    <Grid x:Name="DragSurface" Width="$W" Height="$H" Background="Transparent" ClipToBounds="False" UseLayoutRounding="False" SnapsToDevicePixels="False">
        <Grid x:Name="WinGlassShell" Opacity="0" ClipToBounds="False" RenderTransformOrigin="0.5,0.5">
        <Image x:Name="SceneImg" Stretch="Fill" RenderOptions.BitmapScalingMode="HighQuality"/>
        <Border Margin="18" CornerRadius="28" Background="Transparent" ClipToBounds="False">
            <Grid ClipToBounds="False">
                <Grid Margin="38,40,38,38" ClipToBounds="False">
                    <!-- Header -->
                    <Grid VerticalAlignment="Top" MinHeight="64" ClipToBounds="False">
                        <Grid.ColumnDefinitions>
                            <ColumnDefinition Width="*"/>
                            <ColumnDefinition Width="Auto"/>
                        </Grid.ColumnDefinitions>
                        <StackPanel Grid.Column="0" VerticalAlignment="Top">
                            <TextBlock Text="Старые патчи Antigravity" Foreground="#FFFFFFFF" FontSize="19" FontWeight="SemiBold"/>
                            <TextBlock Text="Отметьте только точно распознанные следы старых патчей. VPN-клиенты и неизвестные настройки не затрагиваются."
                                       Foreground="#D6E9FA" FontSize="12" Margin="0,4,14,0" TextWrapping="Wrap"/>
                        </StackPanel>
                        <Button Grid.Column="1" Width="36" Height="36" VerticalAlignment="Top" Cursor="Hand"
                                x:Name="WinCloseBtn" Template="{StaticResource GlassButtonTemplate}"
                                FocusVisualStyle="{x:Null}" Background="Transparent" BorderThickness="0" ToolTip="Закрыть">
                            <Path Width="10" Height="10" Stroke="#F2F8FF" StrokeThickness="1.65"
                                  StrokeStartLineCap="Round" StrokeEndLineCap="Round" Stretch="Uniform"
                                  Data="M 1,1 L 9,9 M 9,1 L 1,9"/>
                        </Button>
                    </Grid>

                    <!-- Scrollable items glass card -->
                    <Grid VerticalAlignment="Top" Margin="0,76,0,0" Height="254">
                        <ScrollViewer Margin="10,10,10,10" VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Auto">
                            <StackPanel x:Name="ItemsHost"/>
                        </ScrollViewer>
                        <TextBlock x:Name="EmptyHint" Visibility="Collapsed" HorizontalAlignment="Center" VerticalAlignment="Center"
                                   Text="Сторонние или старые патчеры не обнаружены" Foreground="#DCEEFF" FontSize="13.5"/>
                    </Grid>

                    <!-- Status pill -->
                    <Grid VerticalAlignment="Top" Margin="0,340,0,0" Height="48">
                        <Grid Margin="16,4,16,4">
                            <Grid.RowDefinitions>
                                <RowDefinition Height="*"/>
                                <RowDefinition Height="Auto"/>
                            </Grid.RowDefinitions>
                            <StackPanel Orientation="Horizontal" VerticalAlignment="Center">
                                <Ellipse x:Name="StatusDot" Width="8" Height="8" Fill="$statusDotColor" Margin="0,1,10,0" VerticalAlignment="Center"/>
                                <TextBlock x:Name="StatusText" TextWrapping="Wrap" Foreground="#FFFFFFFF" FontSize="12.2"
                                           MaxWidth="612" MaxHeight="34" TextTrimming="CharacterEllipsis"
                                           ToolTip="{Binding Text, RelativeSource={RelativeSource Self}}"
                                           VerticalAlignment="Center"
                                           Text="Ищем следы старых патчеров…"/>
                            </StackPanel>
                            <ProgressBar x:Name="ScanBusyBar" Grid.Row="1" Height="3.5" Margin="0,4,0,0"
                                         IsIndeterminate="True" Visibility="Visible"
                                         Foreground="#5AC8FA" Background="#33FFFFFF" BorderThickness="0"/>
                        </Grid>
                    </Grid>

                    <!-- Action buttons -->
                    <StackPanel Orientation="Horizontal" VerticalAlignment="Bottom" ClipToBounds="False">
                        <Button Width="166" Height="42" Cursor="Hand"
                                x:Name="ApplyBtn" Template="{StaticResource GlassButtonTemplate}"
                                FocusVisualStyle="{x:Null}" Background="Transparent" BorderThickness="0">
                            <TextBlock Text="Удалить выбранное" Foreground="#FFFFFFFF" FontSize="13" FontWeight="SemiBold"/>
                        </Button>
                        <Button Width="152" Height="42" Margin="10,0,0,0" Cursor="Hand"
                                x:Name="SelectAllBtn" Template="{StaticResource GlassButtonTemplate}"
                                FocusVisualStyle="{x:Null}" Background="Transparent" BorderThickness="0">
                            <TextBlock Text="Выбрать доступные" Foreground="#FFFFFFFF" FontSize="12.8" FontWeight="SemiBold"/>
                        </Button>
                        <Button Width="96" Height="42" Margin="10,0,0,0" Cursor="Hand"
                                x:Name="CloseFootBtn" Template="{StaticResource GlassButtonTemplate}"
                                FocusVisualStyle="{x:Null}" Background="Transparent" BorderThickness="0">
                            <TextBlock Text="Закрыть" Foreground="#FFFFFFFF" FontSize="13" FontWeight="SemiBold"/>
                        </Button>
                        <Button Width="224" Height="42" Margin="10,0,0,0" Cursor="Hand" Visibility="$elevateVisibility"
                                x:Name="ElevateBtn" Template="{StaticResource GlassButtonTemplate}"
                                FocusVisualStyle="{x:Null}" Background="Transparent" BorderThickness="0">
                            <TextBlock Text="Перезапустить от администратора" Foreground="#FFFFFFFF" FontSize="12" FontWeight="SemiBold"/>
                        </Button>
                    </StackPanel>
                </Grid>

                <!-- iOS 27 Liquid Glass modal -->
                <Grid x:Name="ResultOverlay" Visibility="Collapsed" ClipToBounds="False">
                    <Border CornerRadius="28" Background="#9E030610"/>
                    <Grid x:Name="ResultCardShell" Width="500" Height="290" HorizontalAlignment="Center" VerticalAlignment="Center" ClipToBounds="False">
                        <Image x:Name="ResultCardImg" Stretch="Fill" RenderOptions.BitmapScalingMode="HighQuality"/>
                        <Button Width="32" Height="32" HorizontalAlignment="Right" VerticalAlignment="Top" Margin="0,20,20,0" Cursor="Hand"
                                x:Name="ResultCloseBtn" Template="{StaticResource GlassButtonTemplate}"
                                FocusVisualStyle="{x:Null}" Background="Transparent" BorderThickness="0" ToolTip="Закрыть">
                            <Path Width="10" Height="10" Stroke="#F0F7FF" StrokeThickness="1.65"
                                  StrokeStartLineCap="Round" StrokeEndLineCap="Round" Stretch="Uniform"
                                  Data="M 1,1 L 9,9 M 9,1 L 1,9"/>
                        </Button>
                        <StackPanel VerticalAlignment="Center" HorizontalAlignment="Center" MaxWidth="432" Margin="32,12,32,84">
                            <Border x:Name="ResultIconBadge" Width="48" Height="48" CornerRadius="15" HorizontalAlignment="Center"
                                    BorderThickness="0" Margin="0,0,0,12">
                                <Border.Background>
                                    <LinearGradientBrush StartPoint="0,0" EndPoint="1,1">
                                        <GradientStop Color="#F234C759" Offset="0"/>
                                        <GradientStop Color="#F200C7BE" Offset="1"/>
                                    </LinearGradientBrush>
                                </Border.Background>
                                <TextBlock x:Name="ResultIconGlyph" Text="✓" Foreground="#FFFFFFFF" FontSize="22" FontWeight="Bold"
                                           HorizontalAlignment="Center" VerticalAlignment="Center"/>
                            </Border>
                            <TextBlock x:Name="ResultTitleText" Text="Готово" Foreground="#FFFFFFFF"
                                       FontSize="19" FontWeight="SemiBold" HorizontalAlignment="Center"
                                       TextAlignment="Center"/>
                            <TextBlock x:Name="ResultMessageText" Text=""
                                       Foreground="#E2F0FC" FontSize="12.2" LineHeight="16.5" TextWrapping="Wrap" TextAlignment="Center"
                                       MaxHeight="106" TextTrimming="CharacterEllipsis"
                                       Margin="0,8,0,0"/>
                        </StackPanel>
                        <StackPanel Orientation="Horizontal" HorizontalAlignment="Center" VerticalAlignment="Bottom" Margin="0,0,0,24" ClipToBounds="False">
                            <Button Width="208" Height="44" Cursor="Hand"
                                    x:Name="ResultOkBtn" Template="{StaticResource GlassButtonTemplate}"
                                    FocusVisualStyle="{x:Null}" Background="Transparent" BorderThickness="0">
                                <TextBlock Text="ОК" Foreground="#FFFFFFFF" FontSize="14.5" FontWeight="SemiBold"/>
                            </Button>
                            <Button Width="212" Height="44" Cursor="Hand" Visibility="Collapsed"
                                    x:Name="ResultYesBtn" Template="{StaticResource GlassButtonTemplate}"
                                    FocusVisualStyle="{x:Null}" Background="Transparent" BorderThickness="0">
                                <TextBlock Text="Удалить" Foreground="#FFFFFFFF" FontSize="14" FontWeight="SemiBold"/>
                            </Button>
                            <Button Width="168" Height="44" Margin="14,0,0,0" Cursor="Hand" Visibility="Collapsed"
                                    x:Name="ResultNoBtn" Template="{StaticResource GlassButtonTemplate}"
                                    FocusVisualStyle="{x:Null}" Background="Transparent" BorderThickness="0">
                                <TextBlock Text="Отмена" Foreground="#F2F8FF" FontSize="14" FontWeight="SemiBold"/>
                            </Button>
                        </StackPanel>
                    </Grid>
                </Grid>
            </Grid>
        </Border>
        </Grid>
    </Grid>
</Window>
"@

$reader = New-Object System.Xml.XmlNodeReader $xaml
$win = [Windows.Markup.XamlReader]::Load($reader)
try {
    $icoCand = Join-Path $PSScriptRoot 'installer.ico'
    if (!(Test-Path -LiteralPath $icoCand -PathType Leaf)) {
        $icoCand = Join-Path (Split-Path -Parent $PSScriptRoot) 'assets\installer.ico'
    }
    if (Test-Path -LiteralPath $icoCand -PathType Leaf) {
        $fsIco = [IO.File]::OpenRead($icoCand)
        try {
            $icons = [System.Windows.Media.Imaging.IconBitmapDecoder]::Create($fsIco, [System.Windows.Media.Imaging.BitmapCreateOptions]::PreservePixelFormat, [System.Windows.Media.Imaging.BitmapCacheOption]::OnLoad)
            $win.Icon = $icons.Frames | Sort-Object PixelWidth | Select-Object -Last 1
        } finally { $fsIco.Dispose() }
    }
} catch {}

$SceneImg = $win.FindName('SceneImg'); $SceneImg.Source = $sceneBmp
$DragSurface = $win.FindName('DragSurface')
$WinGlassShell = $win.FindName('WinGlassShell')
$WinCloseBtn = $win.FindName('WinCloseBtn')
$ItemsHost = $win.FindName('ItemsHost')
$EmptyHint = $win.FindName('EmptyHint')
$StatusDot = $win.FindName('StatusDot')
$StatusText = $win.FindName('StatusText')
$ScanBusyBar = $win.FindName('ScanBusyBar')
$ApplyBtn = $win.FindName('ApplyBtn'); $ApplyBtn.IsEnabled = $false
$SelectAllBtn = $win.FindName('SelectAllBtn'); $SelectAllBtn.IsEnabled = $false
$CloseFootBtn = $win.FindName('CloseFootBtn')
$ElevateBtn = $win.FindName('ElevateBtn')
$ResultOverlay = $win.FindName('ResultOverlay')
$ResultCardShell = $win.FindName('ResultCardShell')
$ResultCardImg = $win.FindName('ResultCardImg'); $ResultCardImg.Source = $resultCardBmp
$ResultCloseBtn = $win.FindName('ResultCloseBtn')
$ResultIconBadge = $win.FindName('ResultIconBadge')
$ResultIconGlyph = $win.FindName('ResultIconGlyph')
$ResultTitleText = $win.FindName('ResultTitleText')
$ResultMessageText = $win.FindName('ResultMessageText')
$ResultOkBtn = $win.FindName('ResultOkBtn')
$ResultYesBtn = $win.FindName('ResultYesBtn')
$ResultNoBtn = $win.FindName('ResultNoBtn')

$ApplyBtn.Tag       = [pscustomobject]@{ Normal = $btnApplyNorm;     Hover = $btnApplyHov;     Pressed = $btnApplyPress }
$SelectAllBtn.Tag   = [pscustomobject]@{ Normal = $btnSelNorm;       Hover = $btnSelHov;       Pressed = $btnSelPress }
$CloseFootBtn.Tag   = [pscustomobject]@{ Normal = $btnCloseFootNorm; Hover = $btnCloseFootHov; Pressed = $btnCloseFootPress }
$ElevateBtn.Tag     = [pscustomobject]@{ Normal = $btnElevNorm;      Hover = $btnElevHov;      Pressed = $btnElevPress }
$WinCloseBtn.Tag    = [pscustomobject]@{ Normal = $btnWinCloseNorm;  Hover = $btnWinCloseHov;  Pressed = $btnWinClosePress }
$ResultCloseBtn.Tag = [pscustomobject]@{ Normal = $btnResultClsNorm; Hover = $btnResultClsHov; Pressed = $btnResultClsPress }
$ResultOkBtn.Tag    = [pscustomobject]@{ Normal = $btnResultOkNorm;  Hover = $btnResultOkHov;  Pressed = $btnResultOkPress }
$ResultYesBtn.Tag   = [pscustomobject]@{ Normal = $btnResultYesNorm; Hover = $btnResultYesHov; Pressed = $btnResultYesPress }
$ResultNoBtn.Tag    = [pscustomobject]@{ Normal = $btnResultNoNorm;  Hover = $btnResultNoHov;  Pressed = $btnResultNoPress }

$glowBlue = [System.Windows.Media.Color]::FromRgb(40, 155, 255)
$glowCris = [System.Windows.Media.Color]::FromRgb(185, 225, 255)
foreach ($gb in @($ApplyBtn, $ResultOkBtn, $ResultYesBtn)) {
    [LiquidWaterManager]::Attach($gb, $gb.Tag.Normal, $gb.Tag.Hover, $gb.Tag.Pressed, $glowBlue)
}
foreach ($gb in @($SelectAllBtn, $CloseFootBtn, $ElevateBtn, $WinCloseBtn, $ResultCloseBtn, $ResultNoBtn)) {
    [LiquidWaterManager]::Attach($gb, $gb.Tag.Normal, $gb.Tag.Hover, $gb.Tag.Pressed, $glowCris)
}

$checkBoxes = New-Object 'System.Collections.Generic.List[object]'
$checkStyle = $win.Resources['GlassCheckBoxStyle']

$script:ScanHelperScript = @(
    (Get-Item Function:\Get-FileSha256).ScriptBlock.Ast.Extent.Text,
    (Get-Item Function:\Normalize-FullPath).ScriptBlock.Ast.Extent.Text,
    (Get-Item Function:\Test-IsReparsePoint).ScriptBlock.Ast.Extent.Text,
    (Get-Item Function:\Get-Win32Processes).ScriptBlock.Ast.Extent.Text,
    (Get-Item Function:\Get-DirSnapshot).ScriptBlock.Ast.Extent.Text,
    (Get-Item Function:\Test-KnownHelperPath).ScriptBlock.Ast.Extent.Text,
    (Get-Item Function:\Task-Matches).ScriptBlock.Ast.Extent.Text,
    (Get-Item Function:\Rule-Snapshot).ScriptBlock.Ast.Extent.Text,
    (Get-Item Function:\Invoke-ConflictScan).ScriptBlock.Ast.Extent.Text
) -join "`r`n"

$script:ScanWorker = $null
$script:ScanTimer = New-Object System.Windows.Threading.DispatcherTimer
$script:ScanTimer.Interval = [TimeSpan]::FromMilliseconds(60)
$script:ScanTimer.Add_Tick({
    try {
        if ($null -eq $script:ScanWorker -or -not $script:ScanWorker.Handle.IsCompleted) { return }
        $script:ScanTimer.Stop()
        $sw = $script:ScanWorker
        $script:ScanWorker = $null
        $ScanBusyBar.Visibility = 'Collapsed'
        try {
            $out = $sw.Ps.EndInvoke($sw.Handle)
            $res = $out | Select-Object -Last 1
            if ($null -eq $res -or $sw.Ps.HadErrors) { throw 'Сканирование завершилось с ошибкой. Повторите проверку.' }
        $items.Clear()
        $warnings.Clear()
        if ($null -ne $res) {
            foreach ($it in @($res.Items)) { if ($null -ne $it) { [void]$items.Add($it) } }
            foreach ($w in @($res.Warnings)) { if (-not [string]::IsNullOrWhiteSpace($w)) { [void]$warnings.Add($w) } }
        }

        $showElevate = (-not $isAdmin -and @($items | Where-Object { $_.NeedsAdmin }).Count -gt 0)
        $ElevateBtn.Visibility = if ($showElevate) { 'Visible' } else { 'Collapsed' }

        $okDotBrush = New-Object System.Windows.Media.SolidColorBrush ([System.Windows.Media.Color]::FromRgb(48, 209, 88)); $okDotBrush.Freeze()
        $warnDotBrush = New-Object System.Windows.Media.SolidColorBrush ([System.Windows.Media.Color]::FromRgb(255, 159, 10)); $warnDotBrush.Freeze()
        $itemBrush = New-Object System.Windows.Media.SolidColorBrush ([System.Windows.Media.Color]::FromRgb(242, 248, 255)); $itemBrush.Freeze()
        if ($items.Count -eq 0) {
            $EmptyHint.Visibility = 'Visible'
            $SelectAllBtn.IsEnabled = $false
            $ApplyBtn.IsEnabled = $false
            $StatusDot.Fill = $okDotBrush
            $msgText = 'Известные следы прошлых патчеров и DNS-патчей не найдены.'
        } else {
            $EmptyHint.Visibility = 'Collapsed'
            $SelectAllBtn.IsEnabled = $true
            $ApplyBtn.IsEnabled = $true
            $StatusDot.Fill = $warnDotBrush
            $msgText = if ($AutoSelect) {
                "Найдено компонентов: $($items.Count). Доступные проверенные элементы отмечены — проверьте список и подтвердите удаление."
            } else {
                "Найдено компонентов: $($items.Count). По умолчанию ничего не отмечено."
            }
            for ($idx = 0; $idx -lt $items.Count; $idx++) {
                $item = $items[$idx]
                $suffix = if ($item.NeedsAdmin -and !$isAdmin) { ' [нужны права администратора]' } else { '' }
                $cb = New-Object System.Windows.Controls.CheckBox
                $cb.Style = $checkStyle
                $cb.Tag = $idx
                $cb.IsChecked = [bool]($AutoSelect -and $item.Kind -ne 'process-unverified' -and ($isAdmin -or -not $item.NeedsAdmin))
                $tb = New-Object System.Windows.Controls.TextBlock
                $tb.Text = ($item.Label + $suffix)
                $tb.Foreground = $itemBrush
                $cb.Content = $tb
                [void]$ItemsHost.Children.Add($cb)
                [void]$checkBoxes.Add($cb)
            }
        }
        if ($warnings.Count) { $msgText += ' ' + ($warnings -join ' ') }
        $StatusText.Text = $msgText
    } catch {
        $StatusDot.Fill = (New-Object System.Windows.Media.BrushConverter).ConvertFromString('#FF453A')
        $StatusText.Text = 'Ошибка проверки: ' + $_.Exception.Message
    } finally {
        try { $sw.Ps.Dispose() } catch {}
        try { $sw.Pool.Close() } catch {}
        try { $sw.Pool.Dispose() } catch {}
    }
    } catch {}
})

$win.Add_ContentRendered({
    if (-not $script:WinOpened) {
        $script:WinOpened = $true
        [LiquidWaterManager]::AnimateSurfaceOpen($WinGlassShell, 0.93, 14.0, 260)
        try {
            $pool = [RunspaceFactory]::CreateRunspacePool(1, 1)
            $pool.Open()
            $ps = [PowerShell]::Create()
            $ps.RunspacePool = $pool
            [void]$ps.AddScript({
                param($helperCode, $appDir, $adm, $tList, $hList, $dList, $domList, $nrptComms, $hFile, $hPat)
                $ErrorActionPreference = 'Stop'
                . ([scriptblock]::Create($helperCode))
                return (Invoke-ConflictScan $appDir $adm $tList $hList $dList $domList $nrptComms $hFile $hPat)
            }).AddArgument($script:ScanHelperScript).AddArgument($AppPath).AddArgument([bool]$isAdmin).AddArgument($oldTasks).AddArgument($knownHelpers).AddArgument($knownModDirs).AddArgument($oldDomains).AddArgument($comments).AddArgument($hosts).AddArgument($blockPattern)
            $handle = $ps.BeginInvoke()
            $script:ScanWorker = @{ Ps = $ps; Pool = $pool; Handle = $handle }
            $script:ScanTimer.Start()
        } catch {
            $ScanBusyBar.Visibility = 'Collapsed'
            $StatusText.Text = 'Не удалось запустить фоновую проверку.'
        }
    }
})

$script:ModalYesAction = $null
$script:ModalCloseAfter = $false
$script:ClosingConflictWin = $false
function Hide-ConflictsModal {
    $script:PendingRemoval = $null
    if ($script:ClosingConflictWin) { return }
    $shouldClose = $script:ModalCloseAfter
    $script:ModalYesAction = $null
    $script:ModalCloseAfter = $false
    if ($shouldClose) {
        $script:ClosingConflictWin = $true
        [LiquidWaterManager]::AnimateModalClose($ResultOverlay, [Action]{ [LiquidWaterManager]::AnimateWindowClose($WinGlassShell, $win) })
    } else {
        [LiquidWaterManager]::AnimateModalClose($ResultOverlay, $null)
    }
}
function Show-ConflictsModal([string]$Title, [string]$Message, [bool]$IsWarn = $false, [scriptblock]$OnYes = $null, [bool]$CloseAfter = $false) {
    $ResultTitleText.Text = $Title
    $ResultMessageText.Text = $Message
    $ResultIconGlyph.Text = if ($IsWarn) { '!' } else { '✓' }

    $badgeBrush = New-Object System.Windows.Media.LinearGradientBrush
    $badgeBrush.StartPoint = New-Object System.Windows.Point 0, 0
    $badgeBrush.EndPoint = New-Object System.Windows.Point 1, 1
    if ($IsWarn) {
        $badgeBrush.GradientStops.Add((New-Object System.Windows.Media.GradientStop ([System.Windows.Media.Color]::FromArgb(230, 255, 159, 10)), 0.0))
        $badgeBrush.GradientStops.Add((New-Object System.Windows.Media.GradientStop ([System.Windows.Media.Color]::FromArgb(230, 255, 69, 58)), 1.0))
    } else {
        $badgeBrush.GradientStops.Add((New-Object System.Windows.Media.GradientStop ([System.Windows.Media.Color]::FromArgb(230, 52, 199, 89)), 0.0))
        $badgeBrush.GradientStops.Add((New-Object System.Windows.Media.GradientStop ([System.Windows.Media.Color]::FromArgb(230, 0, 199, 190)), 1.0))
    }
    $badgeBrush.Freeze()
    $ResultIconBadge.Background = $badgeBrush

    $script:ModalYesAction = $OnYes
    $script:ModalCloseAfter = $CloseAfter
    if ($null -ne $OnYes) {
        $ResultOkBtn.Visibility = 'Collapsed'
        $ResultYesBtn.Visibility = 'Visible'
        $ResultNoBtn.Visibility = 'Visible'
    } else {
        $ResultOkBtn.Visibility = 'Visible'
        $ResultYesBtn.Visibility = 'Collapsed'
        $ResultNoBtn.Visibility = 'Collapsed'
    }
    [LiquidWaterManager]::AnimateModalOpen($ResultOverlay, $ResultCardShell)
}

$ResultCloseBtn.Add_Click({ Hide-ConflictsModal })
$ResultOkBtn.Add_Click({ Hide-ConflictsModal })
$ResultNoBtn.Add_Click({ Hide-ConflictsModal })
$ResultYesBtn.Add_Click({
    $cb = $script:ModalYesAction
    $script:ModalYesAction = $null
    $script:ModalCloseAfter = $false
    [LiquidWaterManager]::AnimateModalClose($ResultOverlay, $null)
    if ($null -ne $cb) { & $cb }
})

function Test-InteractiveNode($node) {
    $cur = $node
    while ($null -ne $cur) {
        if ($cur -is [System.Windows.Controls.Primitives.ButtonBase] -or
            $cur -is [System.Windows.Controls.ScrollViewer] -or
            $cur -is [System.Windows.Controls.Primitives.ScrollBar]) {
            return $true
        }
        if ($cur -is [System.Windows.Media.Visual] -or $cur -is [System.Windows.Media.Media3D.Visual3D]) {
            $cur = [System.Windows.Media.VisualTreeHelper]::GetParent($cur)
        } elseif ($cur -is [System.Windows.DependencyObject]) {
            $cur = [System.Windows.LogicalTreeHelper]::GetParent($cur)
        } else {
            break
        }
    }
    return $false
}
$DragSurface.Add_MouseLeftButtonDown({
    if ($_.Handled -or $_.ChangedButton -ne [System.Windows.Input.MouseButton]::Left -or $_.ButtonState -ne [System.Windows.Input.MouseButtonState]::Pressed) { return }
    if (Test-InteractiveNode $_.OriginalSource) { return }
    try { $win.DragMove() } catch {}
})
$WinCloseBtn.Add_Click({ [LiquidWaterManager]::AnimateWindowClose($WinGlassShell, $win) })
$CloseFootBtn.Add_Click({ [LiquidWaterManager]::AnimateWindowClose($WinGlassShell, $win) })
$win.Add_Closing({
    if ($null -ne $script:ScanTimer) { try { $script:ScanTimer.Stop() } catch {} }
    if ($null -ne $script:ScanWorker) {
        $sw = $script:ScanWorker
        $script:ScanWorker = $null
        [LiquidWaterManager]::DisposeWorkerAsync($sw.Ps, $sw.Pool)
    }
})
$win.Add_Closed({
    try {
        [LiquidWaterManager]::Detach($ApplyBtn, $SelectAllBtn, $CloseFootBtn, $ElevateBtn, $WinCloseBtn, $ResultCloseBtn, $ResultOkBtn, $ResultYesBtn, $ResultNoBtn)
        [LiquidWaterManager]::CleanupWindow($win, $ResultOverlay)
    } catch {}
})

if ($null -ne $OwnerWindow) {
    $win.Owner = $OwnerWindow
    $win.ShowInTaskbar = $false
}

$SelectAllBtn.Add_Click({
    for ($i = 0; $i -lt $checkBoxes.Count; $i++) {
        $it = $items[$i]
        if ($it.Kind -ne 'process-unverified' -and ($isAdmin -or -not $it.NeedsAdmin)) {
            $checkBoxes[$i].IsChecked = $true
        }
    }
})

$ElevateBtn.Add_Click({
    try {
        if ($Bundled) {
            $argStr = '--conflicts'
            if (-not [string]::IsNullOrWhiteSpace($AppPath)) {
                $trimApp = $AppPath.Trim()
                if ($trimApp -notmatch '^[A-Za-z]:\\$') { $trimApp = $trimApp.TrimEnd('\') }
                if (-not [string]::IsNullOrWhiteSpace($trimApp)) {
                    $esc = ($trimApp -replace '(\\*)"', '$1$1\"') -replace '(\\+)$', '$1$1'
                    $argStr = '--conflicts "' + $esc + '"'
                }
            }
            Start-Process -FilePath $env:RUSSKI_SOURCE -ArgumentList $argStr -Verb RunAs -ErrorAction Stop
            [LiquidWaterManager]::AnimateWindowClose($WinGlassShell, $win)
            return
        }
        $argList = @('-NoProfile', '-WindowStyle', 'Hidden', '-ExecutionPolicy', 'Bypass', '-File', "`"$PSCommandPath`"")
        if ($AutoSelect) { $argList += '-AutoSelect' }
        if (-not [string]::IsNullOrWhiteSpace($AppPath)) {
            $trimApp = $AppPath.Trim().TrimEnd('\')
            if (-not [string]::IsNullOrWhiteSpace($trimApp)) { $argList += @('-AppPath', "`"$trimApp`"") }
        }
        if (-not [string]::IsNullOrWhiteSpace($loadedDllPath) -and (Test-Path -LiteralPath $loadedDllPath)) { $argList += @('-EngineDll', "`"$loadedDllPath`"") }
        Start-Process -FilePath 'powershell.exe' -ArgumentList $argList -Verb RunAs -WindowStyle Hidden
        [LiquidWaterManager]::AnimateWindowClose($WinGlassShell, $win)
    } catch {
        Show-ConflictsModal 'Не удалось открыть с правами администратора' $_.Exception.Message $true
    }
})

function Get-KindPriority([string]$Kind) {
    switch ($Kind) {
        'process' { return 1 }
        'service' { return 2 }
        'task'    { return 3 }
        'dir'     { return 4 }
        'file'    { return 4 }
        'nrpt'    { return 5 }
        'hosts'   { return 6 }
        default   { return 7 }
    }
}

$ApplyBtn.Add_Click({
    try {
        $selected = @($checkBoxes | Where-Object { $_.IsChecked } | ForEach-Object { $items[[int]$_.Tag] } | Sort-Object { Get-KindPriority $_.Kind })
        if (!$selected.Count) { throw 'Сначала отметьте нужные компоненты.' }
        if (@($selected | Where-Object { $_.Kind -eq 'process-unverified' }).Count -gt 0 -or
            (!$isAdmin -and @($selected | Where-Object NeedsAdmin).Count -gt 0)) {
            throw 'Для проверки пути запущенного ag_dns.exe и удаления системных компонентов нажмите «Перезапустить от администратора».'
        }

        $description = ($selected | Select-Object -First 4 | ForEach-Object { '• ' + $_.Label }) -join [Environment]::NewLine
        if ($selected.Count -gt 4) { $description += [Environment]::NewLine + "• … и ещё $($selected.Count - 4)" }
        $message = "Будет удалено компонентов: $($selected.Count). Перед удалением создаются резервные копии.`r`n$description"

        # Keep the confirmed list in the dialog scope so handlers can still access its controls.
        $script:PendingRemoval = @($selected)
        $doRemove = {
            $selected = $script:PendingRemoval
            $script:PendingRemoval = $null
            $ApplyBtn.IsEnabled = $false
            $SelectAllBtn.IsEnabled = $false
            try {
                $backupDir = Join-Path $env:LOCALAPPDATA ('Antigravity-RU-Patcher\conflicts-backup\' + [DateTime]::Now.ToString('yyyyMMdd-HHmmss') + '-' + [guid]::NewGuid().ToString('N'))
                New-Item -Path $backupDir -ItemType Directory -Force | Out-Null

                $removed = New-Object System.Collections.ArrayList
                $errors = New-Object System.Collections.ArrayList
                $flushDns = $false
                $counter = 0

                foreach ($item in $selected) {
                    $counter++
                    try {
                        switch ($item.Kind) {
                            'process' {
                                $pidInt = [int]$item.Id
                                $live = @(Get-Win32Processes "ProcessId = $pidInt") | Select-Object -First 1
                                if (-not $live) { break }
                                $liveExe = Normalize-FullPath ([string]$live.ExecutablePath)
                                if ([string]::IsNullOrWhiteSpace($liveExe) -or -not ($liveExe.Equals($item.Snapshot, [StringComparison]::OrdinalIgnoreCase)) -or -not (Test-KnownHelperPath $liveExe)) {
                                    throw 'Путь процесса изменился или не принадлежит известному моду Antigravity.'
                                }
                                @{ ProcessId = $pidInt; ExecutablePath = $liveExe; CommandLine = [string]$live.CommandLine } | Export-Clixml -LiteralPath (Join-Path $backupDir ("process-{0}.clixml" -f $counter)) -ErrorAction Stop
                                Stop-Process -Id $pidInt -Force -ErrorAction Stop
                                for ($w = 0; $w -lt 30; $w++) {
                                    if (-not (Get-Process -Id $pidInt -ErrorAction SilentlyContinue)) { break }
                                    Start-Sleep -Milliseconds 100
                                }
                                if (Get-Process -Id $pidInt -ErrorAction SilentlyContinue) {
                                    throw "Процесс ag_dns.exe (PID $pidInt) не завершился вовремя."
                                }
                            }
                            'service' {
                                $svcs = if (Get-Command Get-CimInstance -ErrorAction SilentlyContinue) {
                                    Get-CimInstance Win32_Service -Filter ("Name = '" + $item.Id.Replace("'", "''") + "'") -ErrorAction Stop
                                } else {
                                    Get-WmiObject Win32_Service -Filter ("Name = '" + $item.Id.Replace("'", "''") + "'") -ErrorAction Stop
                                }
                                $currentSvc = @($svcs) | Select-Object -First 1
                                if (!$currentSvc -or -not (Test-KnownHelperPath ([string]$currentSvc.PathName))) {
                                    throw 'Параметры службы изменились после проверки.'
                                }
                                $currentSvc | Export-Clixml -LiteralPath (Join-Path $backupDir ("service-{0}.clixml" -f $counter)) -Depth 4 -ErrorAction Stop
                                if ([string]$currentSvc.State -eq 'Running') {
                                    Stop-Service -Name $item.Id -Force -ErrorAction SilentlyContinue
                                    Start-Sleep -Milliseconds 500
                                }
                                $scOut = & sc.exe delete $item.Id 2>&1
                                if ($LASTEXITCODE -ne 0) {
                                    throw ("Не удалось удалить службу: " + ($scOut | Out-String).Trim())
                                }
                            }
                            'task' {
                                $parts = $item.Id.Split('|', 2)
                                $tPath = if ($parts.Count -eq 2 -and -not [string]::IsNullOrWhiteSpace($parts[0])) { $parts[0] } else { '\' }
                                $tName = if ($parts.Count -eq 2) { $parts[1] } else { $item.Id }
                                $current = Get-ScheduledTask -TaskName $tName -TaskPath $tPath -ErrorAction Stop
                                $validExec = $false
                                foreach ($act in @($current.Actions)) {
                                    if ($act -and $act.Execute -and (Test-KnownHelperPath ([string]$act.Execute))) { $validExec = $true; break }
                                }
                                if (-not $validExec) { throw 'Действие задания изменилось после проверки.' }
                                $xml = Export-ScheduledTask -TaskName $tName -TaskPath $tPath -ErrorAction Stop
                                if ($xml -cne $item.Snapshot) { throw 'Задание изменилось после проверки.' }
                                [IO.File]::WriteAllText((Join-Path $backupDir ("task-{0}.xml" -f $counter)), $xml, (New-Object Text.UTF8Encoding($true)))
                                Unregister-ScheduledTask -TaskName $tName -TaskPath $tPath -Confirm:$false -ErrorAction Stop
                            }
                            'nrpt' {
                                $current = Get-DnsClientNrptRule -Name $item.Id -ErrorAction Stop
                                if ((Rule-Snapshot $current) -cne $item.Snapshot) { throw 'DNS-правило изменилось после проверки.' }
                                $current | Export-Clixml -LiteralPath (Join-Path $backupDir ("nrpt-{0}.clixml" -f $counter)) -Depth 8 -ErrorAction Stop
                                Remove-DnsClientNrptRule -Name $item.Id -Force -ErrorAction Stop
                                $flushDns = $true
                            }
                            'env' {
                                $current = [Environment]::GetEnvironmentVariable($item.Id, 'User')
                                if ($current -cne $item.Snapshot) { throw 'Значение переменной изменилось после проверки.' }
                                @{ Scope = 'User'; Name = $item.Id; Value = $current } | Export-Clixml -LiteralPath (Join-Path $backupDir ("env-{0}.clixml" -f $counter)) -ErrorAction Stop
                                [Environment]::SetEnvironmentVariable($item.Id, $null, 'User')
                            }
                            'env-machine' {
                                $current = [Environment]::GetEnvironmentVariable($item.Id, 'Machine')
                                if ($current -cne $item.Snapshot) { throw 'Значение переменной изменилось после проверки.' }
                                @{ Scope = 'Machine'; Name = $item.Id; Value = $current } | Export-Clixml -LiteralPath (Join-Path $backupDir ("env-machine-{0}.clixml" -f $counter)) -ErrorAction Stop
                                [Environment]::SetEnvironmentVariable($item.Id, $null, 'Machine')
                            }
                            'hosts' {
                                if ((Get-FileSha256 $hosts) -cne $item.Snapshot) { throw 'Файл hosts изменился после проверки.' }
                                Copy-Item -LiteralPath $hosts -Destination (Join-Path $backupDir 'hosts.original') -ErrorAction Stop
                                $bytes = [IO.File]::ReadAllBytes($hosts)
                                $encoding = [Text.Encoding]::GetEncoding(28591)
                                $text = $encoding.GetString($bytes)
                                if ([regex]::Matches($text, $blockPattern).Count -ne 1) { throw 'Содержимое блока hosts изменилось.' }
                                $edited = (New-Object regex($blockPattern)).Replace($text, '', 1)
                                $temp = Join-Path (Split-Path -Parent $hosts) ('.antigravity-hosts-' + [guid]::NewGuid().ToString('N') + '.tmp')
                                try {
                                    [IO.File]::WriteAllBytes($temp, $encoding.GetBytes($edited))
                                    if ((Get-FileSha256 $hosts) -cne $item.Snapshot) { throw 'Файл hosts изменился во время подготовки.' }
                                    [IO.File]::Replace($temp, $hosts, [NullString]::Value)
                                } finally {
                                    if (Test-Path -LiteralPath $temp) { Remove-Item -LiteralPath $temp -Force -ErrorAction SilentlyContinue }
                                }
                                $flushDns = $true
                            }
                            'dir' {
                                if (Test-IsReparsePoint $item.Id) { throw 'Папка является ссылкой; удаление отменено.' }
                                $dirNorm = Normalize-FullPath $item.Id
                                $prefix = $dirNorm + '\'
                                $hasExeInDir = Test-Path -LiteralPath (Join-Path $dirNorm 'ag_dns.exe') -PathType Leaf
                                $locking = @(Get-Win32Processes "Name = 'ag_dns.exe'" | Where-Object {
                                    if ($_.ExecutablePath) {
                                        $ep = Normalize-FullPath ([string]$_.ExecutablePath)
                                        return $ep.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)
                                    }
                                    return $hasExeInDir
                                })
                                if ($locking.Count -gt 0) {
                                    throw 'Процесс ag_dns.exe всё ещё запущен из этой папки. Отметьте процесс для остановки и повторите.'
                                }
                                if ((Get-DirSnapshot $item.Id) -cne $item.Snapshot) { throw 'Содержимое папки изменилось после проверки.' }
                                $leaf = Split-Path -Leaf $item.Id
                                $dirBackup = Join-Path $backupDir ("dir-{0}-{1}" -f $counter, $leaf)
                                Copy-Item -LiteralPath $item.Id -Destination $dirBackup -Recurse -Force -ErrorAction Stop
                                if ((Get-DirSnapshot $dirBackup) -cne $item.Snapshot -or (Get-DirSnapshot $item.Id) -cne $item.Snapshot) {
                                    throw 'Содержимое папки или её резервной копии изменилось. Удаление отменено.'
                                }
                                Remove-Item -LiteralPath $item.Id -Recurse -Force -ErrorAction Stop
                            }
                            'file' {
                                $runningHelper = @(Get-Win32Processes "Name = 'ag_dns.exe'" | Where-Object {
                                    $_.ExecutablePath -and ((Normalize-FullPath ([string]$_.ExecutablePath)) -ieq $item.Id)
                                })
                                if ($runningHelper.Count -gt 0) {
                                    throw 'Процесс ag_dns.exe сейчас запущен. Сначала остановите процесс.'
                                }
                                if ((Get-FileSha256 $item.Id) -cne $item.Snapshot) { throw 'Файл изменился после проверки.' }
                                Copy-Item -LiteralPath $item.Id -Destination (Join-Path $backupDir 'ag_dns.exe.backup') -ErrorAction Stop
                                Remove-Item -LiteralPath $item.Id -Force -ErrorAction Stop
                            }
                        }
                        [void]$removed.Add($item.Label)
                    } catch {
                        [void]$errors.Add(($item.Label + ': ' + $_.Exception.Message))
                    }
                }

                if ($flushDns) {
                    try {
                        if (Get-Command Clear-DnsClientCache -ErrorAction SilentlyContinue) { Clear-DnsClientCache -ErrorAction SilentlyContinue }
                        else { & ipconfig /flushdns | Out-Null }
                    } catch {}
                }

                $readmeRestore = @(
                    'Резервные копии удалённых компонентов Antigravity',
                    ('Дата: ' + (Get-Date).ToString('o')),
                    '',
                    'Файлы в этой папке:',
                    '- hosts.original -> исходная копия %SystemRoot%\System32\drivers\etc\hosts',
                    '- process-*.clixml -> сведения об остановленном процессе ag_dns.exe',
                    '- service-*.clixml -> сведения об удалённой службе Windows',
                    '- task-*.xml -> экспорт заданий планировщика (Register-ScheduledTask)',
                    '- nrpt-*.clixml -> параметры правил DNS NRPT (Import-Clixml)',
                    '- env-*.clixml -> значения переменных среды AG_LS_PROXY',
                    '- dir-* -> полные копии удалённых папок модов (AntigravityBypassRussia / AGUnlocker / AntigravityBypass / agy-unlock)'
                ) -join "`r`n"
                [IO.File]::WriteAllText((Join-Path $backupDir 'README-RESTORE.txt'), $readmeRestore, (New-Object Text.UTF8Encoding($true)))
                @{ Removed = @($removed); Errors = @($errors); Created = (Get-Date).ToString('o') } | Export-Clixml -LiteralPath (Join-Path $backupDir 'result.clixml') -Depth 5

                $resultMsg = "Удалено: $($removed.Count). Ошибок: $($errors.Count).`r`nРезервные копии сохранены в: $backupDir"
                if ($errors.Count) { $resultMsg += "`r`n" + ($errors -join "`r`n") }
                Show-ConflictsModal 'Результат' $resultMsg ($errors.Count -gt 0) $null $true
            } catch {
                Show-ConflictsModal 'Ошибка очистки' $_.Exception.Message $true $null $false
            } finally {
                $ApplyBtn.IsEnabled = $true
                $SelectAllBtn.IsEnabled = ($items.Count -gt 0)
            }
        }

        Show-ConflictsModal 'Подтверждение удаления' $message $true $doRemove $false
    } catch {
        Show-ConflictsModal 'Изменения не выполнены' $_.Exception.Message $true $null $false
    }
})

[void]$win.ShowDialog()
