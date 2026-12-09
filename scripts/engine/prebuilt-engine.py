#!/usr/bin/env python3
"""Read, check and write scripts/engine/prebuilt-engine.json.

The pin names the published prebuilt engine: the base CEF distribution that
scripts/engine/fetch-cef.sh installs into vendor/cef, and the combined
framework that scripts/build.sh packages. It records each asset's SHA-256 and
size, and the engine patch identity the assets were built from, so a download
is accepted only when it is byte for byte the published file and only for a
checkout whose engine patches match.

  prebuilt-engine.py check            does this checkout match the pin?
  prebuilt-engine.py shell            the pin as shell assignments (after check)
  prebuilt-engine.py verify-file PATH SHA256 SIZE
  prebuilt-engine.py tree DIR         digest of a directory tree
  prebuilt-engine.py write ...        record a new engine release (maintainers)

CRACK_PREBUILT_ENGINE_URL replaces the pinned download location, for a mirror
or a local test server; the checksums still apply.
"""
import argparse
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import re
import shlex
import sys

ROOT = Path(__file__).resolve().parents[2]
PIN = ROOT / 'scripts/engine/prebuilt-engine.json'


def digest(path):
    checksum = hashlib.sha256()
    with Path(path).open('rb') as source:
        for chunk in iter(lambda: source.read(1024 * 1024), b''):
            checksum.update(chunk)
    return checksum.hexdigest()


def load_module(name, filename):
    spec = importlib.util.spec_from_file_location(name, ROOT / 'scripts/engine' / filename)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def checkout_identity():
    """The engine identity of this checkout, as the assets must record it."""
    text = (ROOT / 'scripts/engine/fetch-cef.sh').read_text()
    version = os.environ.get('CEF_VERSION') or re.search(r'CEF_VERSION="\$\{CEF_VERSION:-([^}]+)\}"', text).group(1)
    engine = load_module('cef_engine', 'cef-engine.py')
    combined = load_module('cef_combined_engine', 'cef-combined-engine.py')
    overlays = json.dumps(combined.input_identity(), sort_keys=True).encode()
    return {
        'cef_version': version,
        'architecture': os.environ.get('CEF_ARCH', 'macosarm64'),
        'patch_key': engine.patch_key(ROOT),
        'overlay_inputs_sha256': hashlib.sha256(overlays).hexdigest(),
    }


def load_pin():
    if not PIN.is_file():
        raise SystemExit('No prebuilt engine is pinned (scripts/engine/prebuilt-engine.json is missing).')
    return json.loads(PIN.read_text())


def check(pin):
    have = checkout_identity()
    wrong = [k for k, v in have.items() if pin.get(k) != v]
    if wrong:
        raise SystemExit(
            'The prebuilt engine ' + pin.get('release', '?') + ' does not match this checkout ('
            + ', '.join(wrong) + ' differ).\n'
            'Its engine patches are not the ones in engine-patches/ here. Check out the commit the '
            'engine was published for, or build the engines yourself with scripts/engine/build-cef.sh.')


def tree_digest(top):
    """SHA-256 over every entry below top: kind, path, executable bit, content or link target."""
    top = Path(top)
    lines = []
    for path in sorted(top.rglob('*'), key=lambda p: p.relative_to(top).as_posix()):
        rel = path.relative_to(top).as_posix()
        if path.is_symlink():
            lines.append(f'L {rel} {os.readlink(path)}')
        elif path.is_dir():
            lines.append(f'D {rel}')
        else:
            mode = 'x' if os.access(path, os.X_OK) else '-'
            lines.append(f'F {rel} {mode} {digest(path)}')
    return hashlib.sha256('\n'.join(lines).encode()).hexdigest()


def verify_file(path, sha256, size):
    path = Path(path)
    if path.stat().st_size != int(size) or digest(path) != sha256:
        raise SystemExit(f'Download does not match the pinned checksum: {path.name}')


def shell(pin):
    url = os.environ.get('CRACK_PREBUILT_ENGINE_URL') or pin['url']
    url = url.rstrip('/') + '/'
    base, combined = pin['base'], pin['combined']
    values = {
        'PREBUILT_RELEASE': pin['release'],
        'PREBUILT_BASE_URL': url + base['asset'],
        'PREBUILT_BASE_SHA256': base['sha256'],
        'PREBUILT_BASE_SIZE': base['size'],
        'PREBUILT_BASE_MANIFEST_URL': url + base['manifest_asset'],
        'PREBUILT_BASE_MANIFEST_SHA256': base['manifest_sha256'],
        'PREBUILT_BASE_MANIFEST_SIZE': base['manifest_size'],
        'PREBUILT_COMBINED_URL': url + combined['asset'],
        'PREBUILT_COMBINED_ASSET': combined['asset'],
        'PREBUILT_COMBINED_SHA256': combined['sha256'],
        'PREBUILT_COMBINED_SIZE': combined['size'],
        'PREBUILT_COMBINED_TREE_SHA256': combined['tree_sha256'],
    }
    for key, value in values.items():
        print(f'{key}={shlex.quote(str(value))}')


def write(args):
    base_manifest = json.loads(Path(args.base_manifest).read_text())
    have = checkout_identity()
    if base_manifest.get('patch_key') != have['patch_key'] or base_manifest.get('cef_version') != have['cef_version']:
        raise SystemExit('The base distribution was not built from this checkout\'s engine patches.')
    framework = Path(args.framework)
    sidecar = json.loads(framework.with_suffix(framework.suffix + '.crack-combined-engine.json').read_text())
    combined = load_module('cef_combined_engine', 'cef-combined-engine.py')
    if sidecar.get('overlay_inputs') != combined.input_identity():
        raise SystemExit('The combined framework was not built from this checkout\'s engine overlays.')
    pin = {
        'schema': 1,
        'release': args.release,
        'url': args.url.rstrip('/') + '/',
        **have,
        'base': {
            'asset': Path(args.base_archive).name,
            'sha256': digest(args.base_archive),
            'size': Path(args.base_archive).stat().st_size,
            'manifest_asset': Path(args.base_manifest).name,
            'manifest_sha256': digest(args.base_manifest),
            'manifest_size': Path(args.base_manifest).stat().st_size,
        },
        'combined': {
            'asset': Path(args.combined_zip).name,
            'sha256': digest(args.combined_zip),
            'size': Path(args.combined_zip).stat().st_size,
            'tree_sha256': args.tree_sha256,
            'framework_sha256': sidecar['framework_sha256'],
            'uuid': sidecar['uuid'],
        },
    }
    Path(args.output).write_text(json.dumps(pin, indent=2) + '\n')
    print('Wrote', args.output)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest='command', required=True)
    sub.add_parser('check')
    sub.add_parser('shell')
    v = sub.add_parser('verify-file')
    v.add_argument('path')
    v.add_argument('sha256')
    v.add_argument('size')
    sub.add_parser('tree').add_argument('directory')
    w = sub.add_parser('write')
    for name in ('release', 'url', 'base-archive', 'base-manifest', 'combined-zip', 'framework',
                 'tree-sha256', 'output'):
        w.add_argument('--' + name, required=True)
    a = parser.parse_args()
    if a.command == 'check':
        check(load_pin())
        print('The prebuilt engine', load_pin()['release'], 'matches this checkout.')
    elif a.command == 'shell':
        pin = load_pin()
        check(pin)
        shell(pin)
    elif a.command == 'verify-file':
        verify_file(a.path, a.sha256, a.size)
    elif a.command == 'tree':
        print(tree_digest(a.directory))
    else:
        write(a)


if __name__ == '__main__':
    main()
