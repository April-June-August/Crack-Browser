#!/usr/bin/env python3
"""Verify a local Crack bundle, its identity, symbols and absence of app updating."""
import argparse
import filecmp
import json
from pathlib import Path
import plistlib
import re
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[2]


def read_info(app):
    return plistlib.loads((app / 'Contents/Info.plist').read_bytes())


def uuids(path):
    output = subprocess.check_output(['/usr/bin/dwarfdump', '--uuid', str(path)], text=True)
    values = re.findall(r'UUID: ([A-Fa-f0-9-]+) \(([^)]+)\)', output)
    if not values:
        raise ValueError('No executable UUIDs: ' + str(path))
    return sorted(values)


def verify(app, symbols=None):
    app = app.resolve()
    info = read_info(app)
    expected = {'CFBundleIdentifier': 'com.mayjunejuly.crack',
                'CFBundleName': 'Crack', 'CFBundleDisplayName': 'Crack',
                'CFBundleExecutable': 'Crack', 'NSPrincipalClass': 'CrackScriptApplication',
                'OSAScriptingDefinition': 'Crack.sdef'}
    for key, value in expected.items():
        if info.get(key) != value:
            raise ValueError('Wrong ' + key)
    if any(key.startswith('SU') for key in info):
        raise ValueError('Application contains software-update configuration')
    schemes = [s for row in info.get('CFBundleURLTypes', []) for s in row['CFBundleURLSchemes']]
    if sorted(schemes) != ['crack', 'http', 'https']:
        raise ValueError('Wrong URL schemes')
    if not (app / 'Contents/Resources/Crack.sdef').is_file():
        raise ValueError('Missing scripting dictionary')
    if any(info.get(key) != 'AppIcon' for key in ('CFBundleIconName', 'CFBundleIconFile')):
        raise ValueError('Wrong icon declaration in ' + str(app))
    for filename in ('Assets.car', 'AppIcon.icns'):
        if not filecmp.cmp(app / 'Contents/Resources' / filename, ROOT / 'resources' / filename, shallow=False):
            raise ValueError(f'Wrong {filename} in {app}')
    for name in ('crack-mark@2x.png', 'crack-mark-mono.png', 'crack-mark.png', 'crack-mark.svg'):
        if not filecmp.cmp(app / 'Contents/Resources/brand' / name, ROOT / 'resources/brand' / name, shallow=False):
            raise ValueError('Wrong brand mark: ' + name)
    forbidden = {'Sparkle.framework', 'Updater.app', 'Autoupdate'}
    if any(p.name in forbidden for p in app.rglob('*')):
        raise ValueError('Application contains updater components')
    binaries = [('Crack', app / 'Contents/MacOS/Crack')]
    for suffix, identifier in [('', ''), (' (Alerts)', '.alerts'), (' (GPU)', '.gpu'),
                               (' (Plugin)', '.plugin'), (' (Renderer)', '.renderer')]:
        helper = app / ('Contents/Frameworks/Crack Helper' + suffix + '.app')
        h = read_info(helper)
        if h.get('CFBundleIdentifier') != 'com.mayjunejuly.crack.helper' + identifier:
            raise ValueError('Wrong helper identity: ' + str(helper))
        binaries.append(('CrackHelper', helper / ('Contents/MacOS/Crack Helper' + suffix)))
    identities = {}
    for name, binary in binaries:
        # otool treats a trailing '(GPU)' / '(Renderer)' as archive(member)
        # syntax. Inspect the exact same file through a neutral temporary link.
        with tempfile.TemporaryDirectory(prefix='crack-binary-check-') as temporary:
            alias = Path(temporary) / 'executable'
            alias.symlink_to(binary)
            linked = subprocess.check_output(['/usr/bin/otool', '-L', str(alias)], text=True)
            identity = uuids(alias)
        if 'Sparkle' in linked:
            raise ValueError('Updater linked into ' + str(binary))
        identities[str(binary.relative_to(app))] = identity
        if symbols and uuids(symbols / (name + '.dSYM')) != identity:
            raise ValueError('dSYM does not match ' + str(binary))
    result = {'app': str(app), 'bundle_id': info['CFBundleIdentifier'],
                   'updater': 'absent', 'icon': 'layered catalog, ICNS and brand marks verified', 'executable_uuids': identities,
                   'symbols': 'matched' if symbols else 'not requested'}
    return result


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--app', type=Path, required=True)
    parser.add_argument('--symbols', type=Path)
    args = parser.parse_args()
    print(json.dumps(verify(args.app, args.symbols), indent=2))
