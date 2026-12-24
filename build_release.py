from pathlib import Path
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


def archive(source, destination, order=16):
    tool = os.getenv('SEVENZIP') or shutil.which('7z') or r'C:\Program Files\7-Zip\7z.exe'
    # Keep text in a single adaptive model. No runtime codec is needed.
    subprocess.run([tool, 'a', '-t7z', '-mx9', '-ms=on', f'-m0=PPMd:mem=128m:o={order}',
                    '-mtm=off', str(destination), '.'], cwd=source, check=True)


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
    (acorn_dst / 'package.json').write_bytes(b'{"main":"dist/acorn.js"}')
    shutil.copy2(acorn_src / 'LICENSE', acorn_dst / 'LICENSE')
    subprocess.run(['node', str(loc_src / 'node_modules/terser/bin/terser'),
                    str(acorn_src / 'dist/acorn.js'), '--compress', '--mangle',
                    '-o', str(acorn_dst / 'dist/acorn.js')], check=True)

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
    payload = json.dumps([base, rev_slim, sup_slim], ensure_ascii=False, separators=(',', ':'))
    # JSON escapes preserve non-CP1251 characters, including surrogate pairs.
    def escape(match):
        c = match.group()
        try:
            c.encode('cp1251')
            return c
        except UnicodeEncodeError:
            return json.dumps(c)[1:-1]
    compact = re.sub(r'[^\x00-\x7fА-Яа-яЁё]', escape, payload)
    encoded = compact.encode('cp1251')
    if json.loads(encoded.decode('cp1251')) != json.loads(payload):
        raise ValueError('Dictionary round-trip failed')
    (loc_dst / 'ru.1251').write_bytes(encoded)


def copy_window_icon(source, destination):
    # The launcher embeds the full ICO. WPF also displays the mark in the header.
    data = source.read_bytes()
    count = struct.unpack_from('<H', data, 4)[0]
    entries = []
    for i in range(count):
        entry = data[6 + 16 * i:22 + 16 * i]
        size, offset = struct.unpack_from('<II', entry, 8)
        if 0 < entry[0] <= 96:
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
        string script = Path.Combine(dir, "Data", "Install.ps1");
        if (!File.Exists(script)) {
            MessageBox.Show("Не найден файл Install.ps1. Полностью распакуйте 7z-архив.", "Russki Antigravity", MessageBoxButtons.OK, MessageBoxIcon.Warning);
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


def language_only(stage, src):
    """Strip the full edition's server operations and conflict scanner at build time."""
    path = stage / 'Install.ps1'
    src = re.sub(r'(?ms)^# BEGIN FULL\n.*?^# END FULL\n', '', src)
    src = re.sub(r'(?m)^# RU ', '', src)
    for old, new in [
        ('Старые патчи', 'О переводе'),
        ('Поиск прошлых установленных патчеров на Antigravity', 'Что меняет русификатор'),
        ('Можно установить патч и русский язык.', 'Можно установить русский язык.'),
        ('установкой патча', 'установкой перевода'),
        ('Исходные файлы Antigravity восстановлены.', 'Исходный интерфейс Antigravity восстановлен.'),
        ('Оригинальные файлы Antigravity уже установлены.', 'Исходный интерфейс уже установлен.'),
        ('[bool]$WithRussian', '$true'),
        ('Можно установить патч региона.', 'Можно установить русский язык.'),
        ('Применение регионального патча…', 'Установка перевода…'),
    ]:
        src = src.replace(old, new)
    for token in ('# BEGIN FULL', '# END FULL', 'RegionPatch]', 'Select-RegionBuild',
                  'Conflicts.ps1', '$stagedServer', '$savedServer', '$server -Destination'):
        if token in src:
            raise ValueError(f'Unexpected code in language-only kit: {token}')
    path.write_bytes(src.replace('\n', '\r\n').encode('utf-8-sig'))
    (stage / 'Conflicts.ps1').unlink()


def build_windows(arch, staging):
    ico = ROOT / 'assets' / 'installer.ico'
    name = f'RUSSKI-ANTIGRAVITY-{VERSION}-Windows-{arch}'
    root = staging / name
    root.mkdir()
    stage = root / 'Data'
    stage.mkdir()
    shutil.copy2(ROOT / 'release-manifest.json', stage / 'release-manifest.json')
    copy_with_crlf(ROOT / 'installer' / 'Install.ps1', stage / 'Install.ps1', bom=True)
    copy_with_crlf(ROOT / 'installer' / 'Conflicts.ps1', stage / 'Conflicts.ps1', bom=True)
    if ico.is_file():
        copy_window_icon(ico, stage / 'installer.ico')
    exe_out = root / 'Russki Antigravity.exe'
    if compile_launcher(exe_out, ico):
        # Check each PNG resource in the actual launcher before packaging.
        data, exe = ico.read_bytes(), exe_out.read_bytes()
        for i in range(struct.unpack_from('<H', data, 4)[0]):
            size, offset = struct.unpack_from('<II', data, 14 + i * 16)
            if data[offset:offset + size] not in exe:
                raise RuntimeError(f'Missing launcher icon frame {i}')
    else:
        copy_with_crlf(ROOT / 'installer' / 'УСТАНОВИТЬ.vbs', stage / 'УСТАНОВИТЬ.vbs', bom=False)
    copy_localization(stage)
    loc = stage / 'localization'
    licenses = [ROOT / 'LICENSE', ROOT / 'NOTICE.md', ROOT / 'licenses/Apache-2.0.txt']
    bundled = [loc / 'node_modules/acorn/LICENSE', *sorted((loc / 'upstream').glob('*LICENSE.txt'))]
    texts = [f'--- {path.name} ---\n{path.read_text("utf-8-sig")}' for path in licenses + bundled]
    (stage / 'LICENSE.txt').write_bytes('\n'.join(texts).encode('utf-8'))
    for path in bundled:
        path.unlink()
    script = stage / 'Install.ps1'
    source = script.read_text('utf-8-sig')
    full = re.sub(r'(?m)^# (?:BEGIN FULL|END FULL|RU .*?)\n', '', source)
    script.write_bytes(full.replace('\n', '\r\n').encode('utf-8-sig'))
    temporary = staging / f'{name}.7z'
    archive(root, temporary)
    output = RELEASES / f'{name}.7z'
    os.replace(temporary, output)
    language_only(stage, source)
    ru_output = RELEASES / f'{name}-RU-only.7z'
    archive(root, temporary, order=17)
    os.replace(temporary, ru_output)
    return [output, ru_output]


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
        for archive_path in outputs:
            print(f'{sha256(archive_path)}  {archive_path.name} ({archive_path.stat().st_size} bytes)')
    finally:
        if stage.is_symlink() or stage.resolve().parent != DIST.resolve() or not stage.name.startswith('release-build-'):
            raise RuntimeError(f'Отказ от удаления неожиданного пути: {stage}')
        shutil.rmtree(stage)


if __name__ == '__main__':
    main()
