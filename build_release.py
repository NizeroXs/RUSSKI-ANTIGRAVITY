from pathlib import Path
from zipfile import ZipFile, ZipInfo, ZIP_DEFLATED
import argparse
import hashlib
import json
import os
import re
import shutil
import subprocess
import struct
import tempfile

ROOT = Path(__file__).resolve().parent
DIST = ROOT / 'dist'
RELEASES = DIST / 'releases'
RELEASES.mkdir(parents=True, exist_ok=True)
MANIFEST = json.loads((ROOT / 'release-manifest.json').read_text(encoding='utf-8'))
VERSION = MANIFEST['version']


def sha256(path):
    digest = hashlib.sha256()
    with path.open('rb') as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b''):
            digest.update(chunk)
    return digest.hexdigest()


def resolve_node_exe(arch, override):
    candidates = []
    if override:
        candidates.append(Path(override))
    env_path = os.environ.get('NODE_WIN_' + arch.upper() + '_EXE')
    if env_path:
        candidates.append(Path(env_path))
    candidates.extend([
        ROOT.parent / 'node-runtimes' / f'node-win-{arch}.exe',
        ROOT.parent / 'work' / 'node-runtimes' / f'node-win-{arch}.exe',
    ])
    if arch == 'x64' and shutil.which('node'):
        candidates.append(Path(shutil.which('node')))
    expected = MANIFEST['windows'][arch]['node_sha256']
    for candidate in candidates:
        if candidate.is_file() and sha256(candidate) == expected:
            return candidate
    raise RuntimeError(f'Не найден проверенный Node.js {arch} 24.21.0. Укажите --node-{arch} или NODE_WIN_{arch.upper()}_EXE.')


def zipfile_info(name, executable):
    info = ZipInfo(name)
    info.create_system = 3
    info.external_attr = (0o100755 if executable else 0o100644) << 16
    return info


def archive(source, destination, executable_names=()):
    exec_set = set(executable_names)
    with ZipFile(destination, 'w', ZIP_DEFLATED, compresslevel=9) as z:
        for path in sorted(source.rglob('*')):
            if not path.is_file():
                continue
            if '__pycache__' in path.parts or path.name == '.DS_Store':
                continue
            name = path.relative_to(source).as_posix()
            info = zipfile_info(name, name in exec_set)
            z.writestr(info, path.read_bytes(), compress_type=ZIP_DEFLATED, compresslevel=9)


def copy_localization(dest_dir):
    loc_src = ROOT / 'localization'
    if not (loc_src / 'node_modules' / 'acorn' / 'dist' / 'acorn.js').is_file():
        raise RuntimeError('Missing localization/node_modules/acorn. Run `npm ci --prefix localization` first.')
    loc_dst = dest_dir / 'localization'
    loc_dst.mkdir(parents=True, exist_ok=True)
    for rel in ('localize.cjs', 'native.cjs', 'asar.cjs', 'supported.json'):
        shutil.copy2(loc_src / rel, loc_dst / rel)
    shutil.copytree(
        loc_src / 'upstream',
        loc_dst / 'upstream',
        dirs_exist_ok=True,
        ignore=shutil.ignore_patterns('__pycache__', '*.tmp'),
    )
    acorn_src = loc_src / 'node_modules' / 'acorn'
    acorn_dst = loc_dst / 'node_modules' / 'acorn'
    (acorn_dst / 'dist').mkdir(parents=True, exist_ok=True)
    shutil.copy2(acorn_src / 'package.json', acorn_dst / 'package.json')
    shutil.copy2(acorn_src / 'LICENSE', acorn_dst / 'LICENSE')
    shutil.copy2(acorn_src / 'dist' / 'acorn.js', acorn_dst / 'dist' / 'acorn.js')

    # Deduplicate shadowed dictionary keys & minify JSONs losslessly (bit-identical ASAR output)
    step_strip_re = re.compile(r'^(?:explored|exploring|edited|editing)(?:,\s*|\s+(?:files?|artifacts?))|\bran commands?,', re.I)
    base = json.loads((loc_src / 'ru-base.json').read_text('utf-8'))
    rev = json.loads((loc_src / 'ru-reviewed.json').read_text('utf-8'))
    sup = json.loads((loc_src / 'ru-supplement.json').read_text('utf-8'))
    base.pop('$schema', None)
    base.pop('dialogs', None)
    base['text'] = {k: v for k, v in base['text'].items() if k not in rev and not step_strip_re.search(k)}
    sup_slim = {k: v for k, v in sup.items() if k not in base['text'] and k not in rev and not step_strip_re.search(k)}
    rev_slim = {k: v for k, v in rev.items() if not step_strip_re.search(k)}
    # Compress all three dictionaries together. Only the installer decodes this file.
    payload = json.dumps([base, rev_slim, sup_slim], ensure_ascii=False, separators=(',', ':')).encode('utf-8')
    compressor = """
        const fs = require('node:fs');
        const zlib = require('node:zlib');
        const data = zlib.brotliCompressSync(fs.readFileSync(0), {
            params: { [zlib.constants.BROTLI_PARAM_QUALITY]: 11 }
        });
        fs.writeFileSync(process.argv[1], data);
    """
    subprocess.run(['node', '-e', compressor, str(loc_dst / 'ru.json.br')], input=payload, check=True)


def copy_window_icon(source, destination):
    # The launcher embeds the full ICO. WPF only needs the taskbar and title-bar sizes.
    data = source.read_bytes()
    count = struct.unpack_from('<H', data, 4)[0]
    entries = []
    for i in range(count):
        entry = data[6 + 16 * i:22 + 16 * i]
        size, offset = struct.unpack_from('<II', entry, 8)
        if 0 < entry[0] <= 48:
            entries.append((entry[:12], data[offset:offset + size]))
    if not entries:
        shutil.copy2(source, destination)
        return
    header = bytearray(struct.pack('<HHH', 0, 1, len(entries)))
    offset = 6 + 16 * len(entries)
    for entry, image in entries:
        header.extend(entry + struct.pack('<I', offset))
        offset += len(image)
    destination.write_bytes(header + b''.join(image for _, image in entries))


def write_utf8_bom_crlf(path, text):
    normalized = text.replace('\r\n', '\n').replace('\n', '\r\n')
    path.write_bytes(b'\xef\xbb\xbf' + normalized.encode('utf-8'))


def copy_with_crlf(src, dst, *, bom=False):
    raw = src.read_bytes().decode('utf-8-sig')
    normalized = raw.replace('\r\n', '\n').replace('\n', '\r\n')
    prefix = b'\xef\xbb\xbf' if bom else b''
    dst.write_bytes(prefix + normalized.encode('utf-8'))


def compile_launcher(exe_path, ico_path):
    csc_candidates = [
        Path(os.environ.get('WINDIR', r'C:\Windows')) / r'Microsoft.NET\Framework64\v4.0.30319\csc.exe',
        Path(os.environ.get('WINDIR', r'C:\Windows')) / r'Microsoft.NET\Framework\v4.0.30319\csc.exe',
    ]
    csc = next((p for p in csc_candidates if p.is_file()), None)
    if not csc:
        return False
    cs_src = r"""using System;
using System.Diagnostics;
using System.IO;
using System.Windows.Forms;

static class Launcher {
    [STAThread]
    static void Main() {
        string dir = AppDomain.CurrentDomain.BaseDirectory;
        string script = Path.Combine(dir, "Install.ps1");
        if (!File.Exists(script)) {
            MessageBox.Show("Не найден файл Install.ps1. Полностью распакуйте ZIP-архив.", "Russki Antigravity", MessageBoxButtons.OK, MessageBoxIcon.Warning);
            return;
        }
        var psi = new ProcessStartInfo();
        psi.FileName = "powershell.exe";
        psi.WorkingDirectory = dir;
        psi.Arguments = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -STA -File \"" + script + "\" -WithRussian";
        psi.UseShellExecute = false;
        psi.CreateNoWindow = true;
        try {
            Process.Start(psi);
        } catch (Exception ex) {
            MessageBox.Show("Не удалось запустить установщик: " + ex.Message, "Russki Antigravity", MessageBoxButtons.OK, MessageBoxIcon.Error);
        }
    }
}
"""
    cs_file = exe_path.with_suffix('.cs')
    cs_file.write_text(cs_src, encoding='utf-8')
    try:
        args = [str(csc), '/nologo', '/optimize+', '/target:winexe', '/platform:anycpu', '/r:System.Windows.Forms.dll', f'/out:{exe_path}']
        if ico_path and ico_path.is_file():
            args.append(f'/win32icon:{ico_path}')
        args.append(str(cs_file))
        res = subprocess.run(args, capture_output=True, text=True)
        if res.returncode != 0:
            raise RuntimeError(f'csc.exe launcher build failed: {res.stdout} {res.stderr}')
        return True
    finally:
        cs_file.unlink(missing_ok=True)


def build_windows(arch, staging):
    win_readme = (
        'Russki Antigravity — ПРОЧИТАЙ МЕНЯ!\n\n'
        'Единый комплект: русификатор + патчер на обход региона ассоциации Google-аккаунта\n\n'
        '1. Полностью распакуйте ZIP-архив в отдельную папку.\n'
        '2. Дважды нажмите «УСТАНОВИТЬ.exe» (путь к Antigravity определяется автоматически).\n'
        '3. Нажмите «Установить» (если Antigravity открыт, установщик предложит закрыть его автоматически) и дождитесь сообщения «Готово».\n\n'
        'Чтобы вернуть оригинал, запустите «УСТАНОВИТЬ.exe» снова и нажмите «Восстановить».\n'
        f'Этот комплект предназначен для Antigravity {VERSION} и Windows 10 / 11 ({arch.upper()}).\n\n'
        'Для пользователей из России и Беларуси обычно нужен рабочий VPN.\n'
        'Успешный вход зависит от Google и не гарантирован.\n'
    )
    wallpaper = ROOT / 'assets' / 'oled-planet.jpg'
    if not wallpaper.is_file():
        raise RuntimeError(f'Missing wallpaper image: {wallpaper}')
    ico = ROOT / 'assets' / 'installer.ico'
    name = f'RUSSKI-ANTIGRAVITY-{VERSION}-Windows-{arch}'
    stage = staging / name
    stage.mkdir()
    shutil.copy2(ROOT / 'LICENSE', stage / 'LICENSE.txt')
    shutil.copy2(ROOT / 'NOTICE.md', stage / 'NOTICE.txt')
    shutil.copy2(ROOT / 'release-manifest.json', stage / 'release-manifest.json')
    copy_with_crlf(ROOT / 'installer' / 'Install.ps1', stage / 'Install.ps1', bom=True)
    copy_with_crlf(ROOT / 'installer' / 'Conflicts.ps1', stage / 'Conflicts.ps1', bom=True)
    if ico.is_file():
        copy_window_icon(ico, stage / 'installer.ico')
    exec_names = ()
    exe_out = stage / 'УСТАНОВИТЬ.exe'
    if compile_launcher(exe_out, ico if ico.is_file() else None):
        exec_names = ('УСТАНОВИТЬ.exe',)
    else:
        copy_with_crlf(ROOT / 'installer' / 'УСТАНОВИТЬ.vbs', stage / 'УСТАНОВИТЬ.vbs', bom=False)
    shutil.copy2(wallpaper, stage / 'oled-planet.jpg')
    write_utf8_bom_crlf(stage / 'ПРОЧИТАЙ МЕНЯ!.txt', win_readme)
    copy_localization(stage)
    temporary = staging / f'{name}.zip'
    archive(stage, temporary, executable_names=exec_names)
    output = RELEASES / f'{name}.zip'
    os.replace(temporary, output)
    return [output]


def main():
    parser = argparse.ArgumentParser(description='Сборка Windows-комплекта Russki Antigravity.')
    parser.add_argument('--arch', choices=('x64', 'arm64', 'all'), default='all')
    parser.add_argument('--node-x64', help='Путь к Node.js Windows x64 24.21.0')
    parser.add_argument('--node-arm64', help='Путь к Node.js Windows ARM64 24.21.0')
    args = parser.parse_args()
    arches = tuple(MANIFEST['windows'].keys()) if args.arch == 'all' else (args.arch,)
    stage = Path(tempfile.mkdtemp(prefix='release-build-', dir=DIST)).resolve()
    if stage.parent != DIST.resolve():
        raise RuntimeError('Временная папка оказалась вне каталога сборки.')
    try:
        if args.arch == 'all':
            for stale in RELEASES.iterdir():
                if stale.is_file():
                    stale.unlink()
        outputs = []
        for arch in arches:
            outputs.extend(build_windows(arch, stage))
        print('Release files built in', RELEASES)
        for zip_path in outputs:
            print(f'{sha256(zip_path)}  {zip_path.name} ({zip_path.stat().st_size} bytes)')
    finally:
        if stage.is_symlink() or stage.resolve().parent != DIST.resolve() or not stage.name.startswith('release-build-'):
            raise RuntimeError(f'Отказ от удаления неожиданного пути: {stage}')
        shutil.rmtree(stage)


if __name__ == '__main__':
    main()
