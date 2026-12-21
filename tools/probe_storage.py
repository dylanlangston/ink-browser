#!/usr/bin/env python3
"""Run the storage-hierarchy probe in the XTOS Licorice QEMU emulator."""
import base64
import os
import shutil
import subprocess
import sys
import time
import zlib
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
WORK = Path('/tmp/opencode/bytecode-arena-qemu')
EMU = Path(os.environ.get('X4EMU_ROOT', '/home/dylan/x4pro-emu'))
FLASH = Path(os.environ.get('INK_QEMU_FLASH', '/tmp/opencode/flash-net.bin'))
NAME = 'arena-store-probe'
APP_ID = 'arenaprobe'


def find_mtools():
    explicit = os.environ.get('MTOOLS_DIR')
    candidates = []
    if explicit:
        candidates.append(Path(explicit))
    candidates += [Path('/tmp/opencode/perf-lab/bin'), Path('/nix/store')]
    for base in candidates:
        if base.is_dir():
            if (base / 'mtype').is_file() or (base / 'mcopy').is_file():
                return base
            for d in sorted(base.glob('*mtools*/bin')):
                if (d / 'mcopy').is_file():
                    return d
    return None


def run(cmd, cwd=None, env=None, timeout=180, check=True):
    r = subprocess.run(cmd, cwd=cwd, env=env, text=True, capture_output=True, timeout=timeout)
    if check and r.returncode != 0:
        raise RuntimeError(f'{cmd} -> {r.returncode}\nSTDOUT:\n{r.stdout}\nSTDERR:\n{r.stderr}')
    return r


def make_data_file(path, size):
    line = 'A' * 1023 + '\n'
    path.write_text(line * (size // len(line)), encoding='utf-8')


def build_probe():
    if WORK.exists():
        shutil.rmtree(WORK)
    app = WORK / 'app'
    (app / 'data').mkdir(parents=True)
    card = WORK / 'card'
    (card / 'XTApps' / APP_ID).mkdir(parents=True)
    (card / 'AppFiles' / APP_ID).mkdir(parents=True)
    manifest = {
        'app_id': APP_ID,
        'display_name': 'Arena Probe',
        'version': '2026.12.210000',
        'author': 'arena-lab',
        'description': 'storage hierarchy probe',
        'entry': 'index.lua',
        'api': '2.43',
        'permissions': ['net', 'folders'],
        'requires': ['pointer'],
    }
    import json
    (app / 'manifest.json').write_text(json.dumps(manifest), encoding='utf-8')
    shutil.copy(ROOT / 'tools' / 'probe_storage_app.lua', app / 'index.lua')
    for name, size in [('p4k.txt', 4096), ('p16k.txt', 16384), ('p64k.txt', 65536), ('p128k.txt', 131072)]:
        make_data_file(app / 'data' / name, size)
    pkg = WORK / 'probe.xtapp'
    run([sys.executable, str(ROOT / 'tools' / 'xtpack.py'), str(app), '-o', str(pkg)], cwd=ROOT)
    shutil.copy(pkg, card / 'XTApps' / APP_ID / 'app.xtapp')
    text = b'Ink Browser storage hierarchy probe. ' * 2000
    compressed = zlib.compress(text, 9)
    (card / 'AppFiles' / APP_ID / 'probe_z.b64').write_text(base64.b64encode(compressed).decode('ascii'), encoding='ascii')
    return card, len(text), len(compressed)


def main():
    mtools = find_mtools()
    if mtools is None:
        raise SystemExit('mtools not found; set MTOOLS_DIR')
    py = EMU / '.venv' / 'bin' / 'python'
    if not py.is_file():
        py = Path(sys.executable)
    card, text_len, comp_len = build_probe()
    sd = WORK / 'sd.img'
    env = dict(os.environ)
    env['PATH'] = f'{mtools}:{EMU}/tools:'

    def x4(*args, timeout=180):
        return run(
            [str(py), str(EMU / 'tools' / 'x4emu'), '--name', NAME, *map(str, args)],
            cwd=EMU,
            env=env,
            timeout=timeout,
            check=False,
        )

    x4('stop', timeout=30)
    run(
        [str(py), str(EMU / 'tools' / 'mksd.py'), str(sd), '--size', '64M', '--src', str(card), '--force'],
        cwd=EMU,
        env=env,
        timeout=120,
    )
    t0 = time.time()
    try:
        r = x4(
            'run', '--flash', FLASH, '--sd', sd, '--net', '--boot-hold-power',
            '--icount', 'shift=2,sleep=off', '--fast-epd', '--', '-L', str(EMU / 'qemu' / 'pc-bios'),
            timeout=120,
        )
        if r.returncode != 0:
            raise RuntimeError(f'x4emu run failed: {r.stdout}\n{r.stderr}')
        x4('wait-refresh', '--total', '1', '--timeout', '120', timeout=140)
        for x, y in [(94, 33), (315, 149), (185, 385)]:
            x4('tap', x, y, '--quiet', '1', '--wait', '20', timeout=45)
        x4('wait-guest-ms', '30000', '--timeout', '180', timeout=200)
    finally:
        x4('stop', timeout=30)
    wall = time.time() - t0
    log = run(
        [str(mtools / 'mtype'), '-i', f'{sd}@@1048576', f'::/AppFiles/{APP_ID}/probe.log'],
        timeout=30,
        check=False,
    )
    print(f'probe wall={wall:.1f}s zlib_text={text_len} zlib_packed={comp_len}')
    print(log.stdout)
    if log.returncode != 0:
        print(log.stderr, file=sys.stderr)
    idx_dir = EMU / '.x4emu' / NAME
    if idx_dir.exists():
        shutil.rmtree(idx_dir, ignore_errors=True)


if __name__ == '__main__':
    main()
