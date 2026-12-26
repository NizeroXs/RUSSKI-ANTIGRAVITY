use std::{env, fs, path::PathBuf, process::Command};

fn main() {
    let output = PathBuf::from(env::var_os("OUT_DIR").unwrap());
    for name in [
        "../installer/Install.ps1",
        "../assets/installer.ico",
        "engine.ps1",
        "view.ps1",
        "check.ps1",
    ] {
        println!("cargo:rerun-if-changed={name}");
    }
    let source = fs::read_to_string("../installer/Install.ps1")
        .unwrap()
        .replace("\r\n", "\n");
    let section = |from: &str, to: &str| {
        let start = source
            .find(from)
            .unwrap_or_else(|| panic!("Missing {from}"));
        let rest = &source[start..];
        &rest[..rest.find(to).unwrap_or_else(|| panic!("Missing {to}"))]
    };
    // Share the audited installer, renderer and controls with the classic kit.
    let mut script = String::from(
        "\u{feff}param([string]$Action, [string]$AppPath)\n$ErrorActionPreference='Stop'\n",
    );
    script.push_str(section(
        "function Get-FileSha256",
        "        if ($Russian -and $currentAsar -ne",
    ));
    script.push_str(section(
        "        if ((Get-FileSha256 $server) -ne $currentRegion",
        "function Get-RunningAntigravityProcesses",
    ));
    script.push_str(&fs::read_to_string("engine.ps1").unwrap());
    script.push('\n');
    script.push_str(section("$glassCs = @'", "$manifestPath ="));
    script.push_str(section(
        "Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase",
        "$subHintText =",
    ));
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
    script.push_str(&fs::read_to_string("view.ps1").unwrap());
    script.push('\n');
    script.push_str(&source[source.find("$win.Add_Closed((").unwrap()..]);
    script.push_str("\nif ($failure) { exit 12 }\n");
    for (old, new) in [
        ("Старые патчи", "Папка"),
        (
            "Поиск прошлых установленных патчеров на Antigravity",
            "Выбрать папку Antigravity",
        ),
        (
            "Text=\"Установить\"",
            "Text=\"Установить и включить автопатч\"",
        ),
        (
            "Резервная копия оригиналов сохраняется автоматически",
            "При запуске через ярлык проверим патч и при необходимости установим его локально.",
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
            "$ui.RefreshAfterModal = $true",
            "$ui.RefreshAfterModal = $false",
        ),
    ] {
        assert!(script.contains(old), "Installer template changed: {old}");
        script = script.replace(old, new);
    }
    assert!(!script.contains("localize.cjs"));
    fs::write(output.join("auto.ps1"), script).unwrap();
    // The diagnostic executable only embeds the shared window and directory picker.
    let mut check = String::from("\u{feff}$ErrorActionPreference='Stop'\n");
    check.push_str(section(
        "function Test-AntigravityDir",
        "function Get-BackupDir",
    ));
    check.push_str("$detected = Find-AntigravityLocation\n$targetDir = $detected.Path\n");
    check.push_str(section("$glassCs = @'", "$manifestPath ="));
    check.push_str("Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase\n");
    check.push_str("$csTag='check01'\n$glassCacheDir=Join-Path $env:LOCALAPPDATA 'Russki Antigravity\\Check'\n");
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
    check.push_str(&fs::read_to_string("check.ps1").unwrap());
    check.push('\n');
    check.push_str(&source[source.find("$win.Add_Closed((").unwrap()..]);
    for (old, new) in [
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
    fs::write(output.join("check.ps1"), check).unwrap();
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
