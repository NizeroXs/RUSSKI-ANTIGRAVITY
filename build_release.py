from pathlib import Path
from zipfile import ZipFile, ZipInfo, ZIP_DEFLATED
import argparse
import hashlib
import json
import os
import shutil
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
    with ZipFile(destination, 'w', ZIP_DEFLATED, compresslevel=5) as z:
        for path in sorted(source.rglob('*')):
            if not path.is_file():
                continue
            if '__pycache__' in path.parts or path.name == '.DS_Store':
                continue
            name = path.relative_to(source).as_posix()
            info = zipfile_info(name, name in exec_set)
            z.writestr(info, path.read_bytes(), compress_type=ZIP_DEFLATED, compresslevel=5)


def copy_localization(dest_dir):
    loc_src = ROOT / 'localization'
    if not (loc_src / 'node_modules' / 'acorn').is_dir():
        raise RuntimeError('Missing localization/node_modules/acorn. Run `npm ci --prefix localization` first.')
    shutil.copytree(
        loc_src,
        dest_dir / 'localization',
        dirs_exist_ok=True,
        ignore=shutil.ignore_patterns('__pycache__', 'backups', '*.tmp'),
    )


def write_utf8_bom_crlf(path, text):
    normalized = text.replace('\r\n', '\n').replace('\n', '\r\n')
    path.write_bytes(b'\xef\xbb\xbf' + normalized.encode('utf-8'))


def copy_with_crlf(src, dst, *, bom=False):
    raw = src.read_bytes().decode('utf-8-sig')
    normalized = raw.replace('\r\n', '\n').replace('\n', '\r\n')
    prefix = b'\xef\xbb\xbf' if bom else b''
    dst.write_bytes(prefix + normalized.encode('utf-8'))


def build_windows(arch, node_exe, staging):
    win_readme = (
        'ПРОЧИТАЙ МЕНЯ!\n\n'
        '1. ЗАКРОЙ ANTIGRAVITY!\n'
        '2. ДВАЖДЫ НАЖМИ «УСТАНОВИТЬ.VBS»!\n'
        '3. ПУТЬ К ANTIGRAVITY ОПРЕДЕЛЯЕТСЯ АВТОМАТИЧЕСКИ; ЕСЛИ ОН НЕ НАЙДЕН, ВЫБЕРИ ПАПКУ ВРУЧНУЮ!\n'
        '4. НАЖМИ «УСТАНОВИТЬ» И ДОЖДИСЬ СООБЩЕНИЯ «ГОТОВО»!\n\n'
        'ЧТОБЫ ВЕРНУТЬ ОРИГИНАЛ, ЗАПУСТИ «УСТАНОВИТЬ.VBS» СНОВА И НАЖМИ «ВОССТАНОВИТЬ»!\n'
        f'ЭТОТ КОМПЛЕКТ ПРЕДНАЗНАЧЕН ДЛЯ ANTIGRAVITY {VERSION} И WINDOWS 10 И 11 {arch.upper()}!\n\n'
        'ДЛЯ ПОЛЬЗОВАТЕЛЕЙ ИЗ РОССИИ И БЕЛАРУСИ ОБЫЧНО НУЖЕН РАБОЧИЙ VPN!\n'
        'УСПЕШНЫЙ ВХОД ЗАВИСИТ ОТ GOOGLE И НЕ ГАРАНТИРОВАН!\n'
    )
    wallpaper = ROOT / 'assets' / 'oled-planet.jpg'
    if not wallpaper.is_file():
        raise RuntimeError(f'Missing wallpaper image: {wallpaper}')
    outputs = []
    for mode in ('region', 'full'):
        suffix = 'Patch-RU' if mode == 'full' else 'Patch'
        name = f'Antigravity-{suffix}-{VERSION}-Windows-{arch}'
        stage = staging / name
        stage.mkdir()
        shutil.copy2(ROOT / 'LICENSE', stage / 'LICENSE.txt')
        shutil.copy2(ROOT / 'release-manifest.json', stage / 'release-manifest.json')
        copy_with_crlf(ROOT / 'installer' / 'Install.ps1', stage / 'Install.ps1', bom=True)
        copy_with_crlf(ROOT / 'installer' / 'Conflicts.ps1', stage / 'Conflicts.ps1', bom=True)
        copy_with_crlf(ROOT / 'installer' / 'УСТАНОВИТЬ.vbs', stage / 'УСТАНОВИТЬ.vbs', bom=False)
        shutil.copy2(wallpaper, stage / 'oled-planet.jpg')
        write_utf8_bom_crlf(stage / 'ПРОЧИТАЙ МЕНЯ!.txt', win_readme)
        if mode == 'full':
            copy_localization(stage)
            runtime = stage / 'runtime'
            runtime.mkdir(exist_ok=True)
            shutil.copy2(node_exe, runtime / 'node.exe')
            shutil.copy2(ROOT / 'licenses' / 'NODE-LICENSE.txt', runtime / 'LICENSE.txt')
        temporary = staging / f'{name}.zip'
        archive(stage, temporary)
        output = RELEASES / f'{name}.zip'
        os.replace(temporary, output)
        outputs.append(output)
    return outputs


def main():
    parser = argparse.ArgumentParser(description='Сборка Windows-комплектов Antigravity.')
    parser.add_argument('--arch', choices=('x64', 'arm64', 'all'), default='all')
    parser.add_argument('--node-x64', help='Путь к Node.js Windows x64 24.21.0')
    parser.add_argument('--node-arm64', help='Путь к Node.js Windows ARM64 24.21.0')
    args = parser.parse_args()
    arches = tuple(MANIFEST['windows'].keys()) if args.arch == 'all' else (args.arch,)
    overrides = {'x64': args.node_x64, 'arm64': args.node_arm64}
    nodes = {arch: resolve_node_exe(arch, overrides[arch]) for arch in arches}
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
            outputs.extend(build_windows(arch, nodes[arch], stage))
        print('Release files built in', RELEASES)
        for zip_path in outputs:
            print(f'{sha256(zip_path)}  {zip_path.name} ({zip_path.stat().st_size} bytes)')
    finally:
        if stage.is_symlink() or stage.resolve().parent != DIST.resolve() or not stage.name.startswith('release-build-'):
            raise RuntimeError(f'Отказ от удаления неожиданного пути: {stage}')
        shutil.rmtree(stage)


if __name__ == '__main__':
    main()
