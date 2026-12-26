use std::{env, fs, path::PathBuf, process::Command};

fn main() {
    let output = PathBuf::from(env::var_os("OUT_DIR").unwrap());
    for name in [
        "../installer/Install.ps1",
        "../assets/installer.ico",
        "engine.ps1",
        "view.ps1",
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
            "При запуске через новый ярлык проверим патч и установим его, если он отсутствует.",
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
