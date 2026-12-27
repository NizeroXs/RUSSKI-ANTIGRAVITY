use std::{env, fs, path::PathBuf, process::Command};

#[link(name = "ntdll")]
unsafe extern "system" {
    fn RtlGetCompressionWorkSpaceSize(
        compression_format_and_engine: u16,
        compress_buffer_work_space_size: *mut u32,
        compress_fragment_work_space_size: *mut u32,
    ) -> i32;
    fn RtlCompressBuffer(
        compression_format_and_engine: u16,
        uncompressed_buffer: *const u8,
        uncompressed_buffer_size: u32,
        compressed_buffer: *mut u8,
        compressed_buffer_size: u32,
        uncompressed_chunk_size: u32,
        final_compressed_size: *mut u32,
        work_space: *mut u8,
    ) -> i32;
    fn RtlDecompressBufferEx(
        compression_format: u16,
        uncompressed_buffer: *mut u8,
        uncompressed_buffer_size: u32,
        compressed_buffer: *const u8,
        compressed_buffer_size: u32,
        final_uncompressed_size: *mut u32,
        work_space: *mut u8,
    ) -> i32;
}

#[link(name = "bcrypt")]
unsafe extern "system" {
    fn BCryptOpenAlgorithmProvider(
        ph_algorithm: *mut *mut core::ffi::c_void,
        psz_alg_id: *const u16,
        psz_implementation: *const u16,
        dw_flags: u32,
    ) -> i32;
    fn BCryptCloseAlgorithmProvider(h_algorithm: *mut core::ffi::c_void, dw_flags: u32) -> i32;
    fn BCryptHash(
        h_algorithm: *mut core::ffi::c_void,
        pb_secret: *const u8,
        cb_secret: u32,
        pb_input: *const u8,
        cb_input: u32,
        pb_output: *mut u8,
        cb_output: u32,
    ) -> i32;
}

fn sha256_tag16(input: &[u8]) -> String {
    let alg_name: Vec<u16> = "SHA256\0".encode_utf16().collect();
    let mut alg: *mut core::ffi::c_void = std::ptr::null_mut();
    let mut digest = [0u8; 32];
    unsafe {
        assert_eq!(
            BCryptOpenAlgorithmProvider(&mut alg, alg_name.as_ptr(), std::ptr::null(), 0),
            0
        );
        let st = BCryptHash(
            alg,
            std::ptr::null(),
            0,
            input.as_ptr(),
            input.len() as u32,
            digest.as_mut_ptr(),
            digest.len() as u32,
        );
        BCryptCloseAlgorithmProvider(alg, 0);
        assert_eq!(st, 0);
    }
    digest[..8].iter().map(|b| format!("{b:02x}")).collect()
}

fn compress_xpress_huff(input: &[u8]) -> Vec<u8> {
    const FORMAT_AND_ENGINE: u16 = 0x0104; // COMPRESSION_FORMAT_XPRESS_HUFF | COMPRESSION_ENGINE_MAXIMUM
    unsafe {
        let mut ws_buf_sz = 0u32;
        let mut ws_frag_sz = 0u32;
        assert_eq!(
            RtlGetCompressionWorkSpaceSize(FORMAT_AND_ENGINE, &mut ws_buf_sz, &mut ws_frag_sz),
            0
        );
        let mut workspace = vec![0u8; ws_buf_sz as usize];
        let mut out = vec![0u8; input.len() + input.len() / 8 + 1024];
        let mut final_sz = 0u32;
        let status = RtlCompressBuffer(
            FORMAT_AND_ENGINE,
            input.as_ptr(),
            input.len() as u32,
            out.as_mut_ptr(),
            out.len() as u32,
            4096,
            &mut final_sz,
            workspace.as_mut_ptr(),
        );
        assert_eq!(status, 0, "RtlCompressBuffer XPRESS_HUFF failed: {status:#x}");
        out.truncate(final_sz as usize);

        let mut d_ws = vec![0u8; ws_frag_sz as usize];
        let mut verify = vec![0u8; input.len()];
        let mut verify_sz = 0u32;
        let d_status = RtlDecompressBufferEx(
            4,
            verify.as_mut_ptr(),
            verify.len() as u32,
            out.as_ptr(),
            out.len() as u32,
            &mut verify_sz,
            d_ws.as_mut_ptr(),
        );
        assert_eq!(d_status, 0, "XPRESS_HUFF round-trip verify failed");
        assert_eq!(verify_sz as usize, input.len());
        assert_eq!(verify, input);
        out
    }
}

/// Safely strip full-line comments, leading indentation, and blank lines inside the C# block and PS1.
/// Keeps every string literal and XAML tag untouched for bit-identical runtime behavior.
fn minify_embedded_ps(src: &str) -> String {
    let mut out = String::with_capacity(src.len());
    let mut in_cs = false;
    let mut in_xaml = false;
    for line in src.lines() {
        let trimmed = line.trim();
        if trimmed == "$glassCs = @'" {
            in_cs = true;
            out.push_str(trimmed);
            out.push('\n');
            continue;
        }
        if in_cs && trimmed == "'@" {
            in_cs = false;
            out.push_str(trimmed);
            out.push('\n');
            continue;
        }
        if trimmed.starts_with("[xml]$xaml = @\"") {
            in_xaml = true;
            out.push_str(trimmed);
            out.push('\n');
            continue;
        }
        if in_xaml && trimmed == "\"@" {
            in_xaml = false;
            out.push_str(trimmed);
            out.push('\n');
            continue;
        }
        if trimmed.is_empty() {
            continue;
        }
        if in_cs && trimmed.starts_with("//") {
            continue;
        }
        if in_xaml && trimmed.starts_with("<!--") && trimmed.ends_with("-->") {
            continue;
        }
        if !in_cs && !in_xaml && trimmed.starts_with('#') {
            continue;
        }
        out.push_str(trimmed);
        out.push('\n');
    }
    out
}

fn strip_dead_conflicts_cs(mut glass_cs: String) -> String {
    if let Some(start) = glass_cs.find("    public static object[] LoadOrRenderConflictsTextures(") {
        if let Some(rel_end) = glass_cs[start..].find("    public static void PruneStaleCacheAsync(") {
            glass_cs.replace_range(start..start + rel_end, "");
        }
    }
    if let Some(start) = glass_cs.find("    public static object[] RenderConflictsGuiTextures(") {
        if let Some(rel_end) = glass_cs[start..].find("}\n\npublic sealed class LiquidWaterSession") {
            glass_cs.replace_range(start..start + rel_end, "");
        }
    }
    glass_cs
}

// Windows PowerShell 5.1 needs one BOM at the start of the complete script.
// A BOM before an embedded function becomes part of the command name.
fn read_fragment(path: &str) -> String {
    let source = fs::read_to_string(path).unwrap();
    source.trim_start_matches('\u{feff}').replace("\r\n", "\n")
}

fn prepare_ui(script: &str) -> String {
    let mut result = minify_embedded_ps(script);
    assert!(result.starts_with('\u{feff}') && result.matches('\u{feff}').count() == 1,
        "Expected exactly one initial BOM in the embedded PowerShell script");
    // Match the UTF-8 decoder used by both window launchers, even without a console.
    result.push_str(r#"
trap {
    $message = [Text.Encoding]::UTF8.GetBytes(($_ | Out-String))
    $stderr = [Console]::OpenStandardError()
    $stderr.Write($message, 0, $message.Length)
    $stderr.Flush()
    exit 1
}
"#);
    result
}

fn main() {
    let output = PathBuf::from(env::var_os("OUT_DIR").unwrap());
    for name in [
        "../installer/Install.ps1",
        "../installer/Conflicts.ps1",
        "../assets/installer.ico",
        "engine.ps1",
        "view.ps1",
        "check.ps1",
    ] {
        println!("cargo:rerun-if-changed={name}");
    }
    let source = read_fragment("../installer/Install.ps1");
    let section = |from: &str, to: &str| {
        let start = source
            .find(from)
            .unwrap_or_else(|| panic!("Missing {from}"));
        let rest = &source[start..];
        &rest[..rest.find(to).unwrap_or_else(|| panic!("Missing {to}"))]
    };

    let raw_glass_cs = section("$glassCs = @'", "$manifestPath =");
    let cs_tag = sha256_tag16(raw_glass_cs.as_bytes());

    let safe_fast_paths = r#"    $fastPaths = @()
    if ($env:LOCALAPPDATA) { $fastPaths += (Join-Path $env:LOCALAPPDATA 'Programs\Antigravity'); $fastPaths += (Join-Path $env:LOCALAPPDATA 'Programs\Antigravity IDE') }
    $localAppData = [Environment]::GetFolderPath('LocalApplicationData')
    if ($localAppData) { $fastPaths += (Join-Path $localAppData 'Programs\Antigravity') }
    if ($env:ProgramFiles) { $fastPaths += (Join-Path $env:ProgramFiles 'Antigravity') }
    if (${env:ProgramFiles(x86)}) { $fastPaths += (Join-Path ${env:ProgramFiles(x86)} 'Antigravity') }
    if ($env:ProgramW6432) { $fastPaths += (Join-Path $env:ProgramW6432 'Antigravity') }
    $fastPaths += @('C:\Antigravity', 'D:\Antigravity', 'D:\Programs\Antigravity')
"#;

    let icon_loader_old = r#"    if (Test-Path -LiteralPath $icoCand -PathType Leaf) {
        $icons = [System.Windows.Media.Imaging.IconBitmapDecoder]::Create([Uri]$icoCand, [System.Windows.Media.Imaging.BitmapCreateOptions]::PreservePixelFormat, [System.Windows.Media.Imaging.BitmapCacheOption]::OnLoad)
        $win.Icon = $icons.Frames[$icons.Frames.Count - 1]
        $win.FindName('BrandMark').Source = $icons.Frames[$icons.Frames.Count - 1]
    }"#;
    let icon_loader_new = r#"    if (Test-Path -LiteralPath $icoCand -PathType Leaf) {
        $fsIco = [IO.File]::OpenRead($icoCand)
        try {
            $icons = [System.Windows.Media.Imaging.IconBitmapDecoder]::Create($fsIco, [System.Windows.Media.Imaging.BitmapCreateOptions]::PreservePixelFormat, [System.Windows.Media.Imaging.BitmapCacheOption]::OnLoad)
            $bestFrame = $icons.Frames | Sort-Object PixelWidth | Select-Object -Last 1
            $win.Icon = $bestFrame
            $win.FindName('BrandMark').Source = $bestFrame
        } finally { $fsIco.Dispose() }
    }"#;

    let orig_fast_paths = section("    $fastPaths = @(", "    foreach ($p in $fastPaths) {");

    // 1. Build auto.ps1 (Liquid Glass UI + thin Rust CLI bridge)
    let mut script = String::from(
        "\u{feff}param([string]$Action, [string]$AppPath)\n$ErrorActionPreference='Stop'\n$ErrorMessage=$env:RUSSKI_ERROR\n",
    );
    script.push_str(section(
        "function Test-AntigravityDir",
        "function Get-BackupDir",
    ));
    script.push_str(&read_fragment("engine.ps1"));
    script.push('\n');
    script.push_str(raw_glass_cs);
    script.push_str("Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase\n");
    script.push_str(&format!(
        "$csTag='{cs_tag}'\n$glassCacheDir = Get-GlassCacheDir $targetDir\n"
    ));
    script.push_str(section("$glassDllPath =", "# Render refractive"));
    script.push_str(r#"
if ($Action -eq 'conflicts') {
    $cDir = Get-GlassCacheDir $targetDir
    & (Join-Path $PSScriptRoot 'Conflicts.ps1') -AppPath $targetDir -EngineDll $glassDllPath -CacheDir $cDir -Bundled
    return
}
"#);
    script.push_str(section("# Render refractive", "$subHintText ="));
    script.push_str("$subHintText = 'Автоматический патч региона'\n");
    script.push_str(section("$winTitle =", "function Apply-StatusResult"));
    script.push_str(section(
        "function Select-AntigravityFolder",
        "function Open-ConflictsDialog",
    ));
    script.push_str(section(
        "$ModalCloseBtn.Add_Click",
        "function Stop-AntigravityProcesses",
    ));
    script.push_str(&read_fragment("view.ps1"));
    script.push('\n');
    script.push_str(&source[source.find("$win.Add_Closed((").unwrap()..]);

    for (old, new) in [
        (orig_fast_paths, safe_fast_paths),
        (icon_loader_old, icon_loader_new),
        ("Поиск прошлых установленных патчеров на Antigravity", "Найти и удалить следы старых патчеров"),
        (
            "Text=\"Установить\"",
            "Text=\"Установить автозапуск\"",
        ),
        (
            "Резервная копия оригиналов сохраняется автоматически",
            "Запуск без IFEO • файлы рядом в «Antigravity Russki»",
        ),
        (
            "Foreground=\"#8596AE\" FontSize=\"12\"",
            "Foreground=\"#ADC2DB\" FontSize=\"11.5\"",
        ),
        (
            "$found = Find-AntigravityDir",
            "$found = (Find-AntigravityLocation).Path",
        ),
        (
            "& $scriptFile -Action $act -AppPath $dir -WithRussian:$ru",
            "& $scriptFile -Action $act -AppPath $dir",
        ),
        (
            "Show-ResultModal 'Не удалось выполнить действие' $errMsg $true",
            "if ($errMsg.StartsWith('__CONFIRM_CLOSE__:')) { $cleanMsg = $errMsg.Substring(18); $retryAct = if ($w.Mode -eq 'restore') { 'restore-force' } else { 'install-force' }; Set-StatusView '#FF9F0A' 'Antigravity запущен' 'Закройте приложение или подтвердите перезапуск.' 'Ожидание' 'warn' $true; $ui.RefreshAfterModal = $true; Show-ResultModal 'Antigravity сейчас запущен' $cleanMsg $true ({ Start-AutoAction $retryAct }.GetNewClosure()) 'Закрыть и продолжить' 'Отмена' } else { Show-GitHubErrorModal 'Не удалось выполнить действие' $errMsg }",
        ),
        (
            "    $ui.ResultOnYes = $null\n    $needRefresh = $ui.RefreshAfterModal",
            "    $ui.ResultOnYes = $null\n    $ui.ResultOnNo = $null\n    $needRefresh = $ui.RefreshAfterModal",
        ),
        (
            "function Show-ResultModal([string]$Title, [string]$Message, [bool]$IsError = $false, [scriptblock]$OnYes = $null, [string]$YesText = 'Открыть и удалить', [string]$NoText = 'Позже') {",
            "function Show-ResultModal([string]$Title, [string]$Message, [bool]$IsError = $false, [scriptblock]$OnYes = $null, [string]$YesText = 'Открыть и удалить', [string]$NoText = 'Позже', [scriptblock]$OnNo = $null) {",
        ),
        (
            "    $ui.ResultOnYes = $OnYes\n    if ($null -ne $OnYes) {",
            "    $ui.ResultOnYes = $OnYes\n    $ui.ResultOnNo = $OnNo\n    if ($null -ne $OnYes) {",
        ),
        (
            "$ResultYesBtn.Add_Click(({\n    $ui = $InstallUiState\n    $cb = $ui.ResultOnYes\n    Hide-ResultModal\n    if ($null -ne $cb) { & $cb }\n}).GetNewClosure())",
            "$ResultYesBtn.Add_Click(({\n    $ui = $InstallUiState\n    $cb = $ui.ResultOnYes\n    $ui.RefreshAfterModal = $false\n    Hide-ResultModal\n    if ($null -ne $cb) { & $cb }\n}).GetNewClosure())",
        ),
        (
            "$ResultNoBtn.Add_Click(({ Hide-ResultModal }).GetNewClosure())",
            "$ResultNoBtn.Add_Click(({ $ui = $InstallUiState; $cb = $ui.ResultOnNo; Hide-ResultModal; if ($null -ne $cb) { & $cb } }).GetNewClosure())",
        ),
        (
            "    foreach ($t in @($ui.StatusTimer, $ui.ConflictTimer)) { if ($null -ne $t) { try { $t.Stop() } catch {} } }",
            "    if (Get-Command Stop-StatusProbe -ErrorAction SilentlyContinue) { Stop-StatusProbe }\n    foreach ($t in @($ui.StatusTimer, $ui.ConflictTimer)) { if ($null -ne $t) { try { $t.Stop() } catch {} } }",
        ),
        (
            "Text=\"Позже\" Foreground=\"#F2F8FF\" FontSize=\"14\"",
            "Text=\"Позже\" Foreground=\"#F2F8FF\" FontSize=\"13\"",
        ),
        (
            "MaxHeight=\"34\"",
            "MaxHeight=\"48\"",
        ),
        (
            "MaxWidth=\"414\" Margin=\"32,10,32,82\"",
            "MaxWidth=\"424\" Margin=\"28,6,28,72\"",
        ),
        (
            "FontSize=\"13\" LineHeight=\"19\" TextWrapping=\"Wrap\" TextAlignment=\"Center\"\n                                       MaxHeight=\"82\" TextTrimming=\"CharacterEllipsis\"",
            "FontSize=\"12\" LineHeight=\"16\" TextWrapping=\"Wrap\" TextAlignment=\"Center\"\n                                       MaxHeight=\"104\" TextTrimming=\"CharacterEllipsis\"",
        ),
    ] {
        assert!(script.contains(old), "Installer template changed: {old}");
        script = script.replace(old, new);
    }
    assert!(!script.contains("localize.cjs"));
    assert!(!script.contains("[RegionPatch]"));

    let script_min = prepare_ui(&script);
    let script_bytes = script_min.as_bytes();
    fs::write(output.join("auto.ps1.xh"), compress_xpress_huff(script_bytes)).unwrap();
    fs::write(output.join("auto.ps1.len"), script_bytes.len().to_string()).unwrap();

    // Keep the scanner separate so its modal window has its own script scope.
    let conflicts = read_fragment("../installer/Conflicts.ps1");
    let conflicts = prepare_ui(&format!("\u{feff}{conflicts}"));
    fs::write(output.join("conflicts.ps1.xh"), compress_xpress_huff(conflicts.as_bytes())).unwrap();
    fs::write(output.join("conflicts.ps1.len"), conflicts.len().to_string()).unwrap();

    let slim_glass_cs = strip_dead_conflicts_cs(raw_glass_cs.to_owned());
    let cs_tag = sha256_tag16(slim_glass_cs.as_bytes());
    // 2. Build check.ps1 (read-only diagnostic UI)
    let mut check = String::from("\u{feff}$ErrorActionPreference='Stop'\n");
    check.push_str(section(
        "function Test-AntigravityDir",
        "function Get-BackupDir",
    ));
    check.push_str("$detected = Find-AntigravityLocation\n$targetDir = $detected.Path\n");
    check.push_str("$script:ExpectedVersion = if ($detected.Found) { $vi = (Get-Item -LiteralPath (Join-Path $targetDir 'Antigravity.exe')).VersionInfo; '{0}.{1}.{2}' -f $vi.ProductMajorPart, $vi.ProductMinorPart, $vi.ProductBuildPart } else { '' }\n");
    check.push_str(&slim_glass_cs);
    check.push_str("Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase\n");
    check.push_str(&format!(
        "$csTag='{cs_tag}'\n$glassCacheDir=Join-Path $env:LOCALAPPDATA 'Russki Antigravity\\Check'\n"
    ));
    check.push_str(section("$glassDllPath =", "$subHintText ="));
    check.push_str(
        "$subHintText='Проверка патча региона'\n$winTitle='Russki Antigravity — Проверка'\n",
    );
    check.push_str(section("[xml]$xaml =", "function Apply-StatusResult"));
    check.push_str(section(
        "function Select-AntigravityFolder",
        "function Open-ConflictsDialog",
    ));
    check.push_str(section(
        "$ModalCloseBtn.Add_Click",
        "$InstallUiState.Timer.Interval",
    ));
    check.push_str(&read_fragment("check.ps1"));
    check.push('\n');
    check.push_str(&source[source.find("$win.Add_Closed((").unwrap()..]);
    for (old, new) in [
        (orig_fast_paths, safe_fast_paths),
        (icon_loader_old, icon_loader_new),
        ("Старые патчи", "Папка"),
        (
            "Поиск прошлых установленных патчеров на Antigravity",
            "Выбрать папку Antigravity",
        ),
        ("Text=\"Установить\"", "Text=\"Проверить ещё раз\""),
        ("Text=\"Восстановить\"", "Text=\"Подробнее\""),
        (
            "Резервная копия оригиналов сохраняется автоматически",
            "Локальная проверка содержимого файла. Только чтение.",
        ),
        (
            "$found = Find-AntigravityDir",
            "$found = (Find-AntigravityLocation).Path",
        ),
        (
            "M 7,1.5 L 7,9.5 M 3.5,6.5 L 7,10 L 10.5,6.5 M 2,12.5 L 12,12.5",
            "M 1,7 L 5,11 L 13,2",
        ),
        (
            "M 2.5,5.5 L 2.5,2 L 6,2 M 2.5,3.8 A 5.2,5.2 0 1 1 2.2,9.2",
            "M 7,1 A 6,6 0 1 1 6.99,1 M 7,6 L 7,10 M 7,4 L 7,4.1",
        ),
        ("MaxHeight=\"34\"", "MaxHeight=\"48\""),
        (
            "MaxWidth=\"414\" Margin=\"32,10,32,82\"",
            "MaxWidth=\"420\" Margin=\"30,8,30,74\"",
        ),
        (
            "FontSize=\"13\" LineHeight=\"19\" TextWrapping=\"Wrap\" TextAlignment=\"Center\"\n                                       MaxHeight=\"82\" TextTrimming=\"CharacterEllipsis\"",
            "FontSize=\"12.2\" LineHeight=\"16.5\" TextWrapping=\"Wrap\" TextAlignment=\"Center\"\n                                       MaxHeight=\"100\" TextTrimming=\"CharacterEllipsis\"",
        ),
    ] {
        assert!(check.contains(old), "Missing checker template: {old}");
        check = check.replace(old, new);
    }
    for forbidden in [
        "Invoke-Patch",
        "[RegionPatch]",
        "Replace-File",
        "SHA256",
        "Invoke-WebRequest",
    ] {
        assert!(
            !check.contains(forbidden),
            "Unexpected checker code: {forbidden}"
        );
    }
    let check_min = prepare_ui(&check);
    let check_bytes = check_min.as_bytes();
    fs::write(output.join("check.ps1.xh"), compress_xpress_huff(check_bytes)).unwrap();
    fs::write(output.join("check.ps1.len"), check_bytes.len().to_string()).unwrap();

    let rc = output.join("icon.rc");
    let res = output.join("icon.res");
    fs::write(&rc, "1 ICON \"../assets/installer.ico\"\n").unwrap();
    let compiler = env::var_os("RC").unwrap_or_else(|| "rc.exe".into());
    assert!(
        Command::new(compiler)
            .arg("/nologo")
            .arg("/fo")
            .arg(&res)
            .arg(rc)
            .status()
            .expect("Windows SDK rc.exe required")
            .success()
    );
    println!("cargo:rustc-link-arg={}", res.display());
}
