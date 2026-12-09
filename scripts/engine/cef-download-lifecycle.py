#!/usr/bin/env python3
"""Prepare and verify the pinned, opt-in CEF download lifecycle overlay."""

import argparse
import hashlib
import json
from pathlib import Path
import subprocess
import sys


ROOT = Path(__file__).resolve().parents[2]
OVERLAY = ROOT / 'engine-patches/cef/download-lifecycle'
PATCH = OVERLAY / 'detached-download-observer.patch'
ABI_HEADER = ROOT / 'Sources/CrackCEF/CrackDetachedDownloadsABI.h'
FRAMEWORK_BINARY = 'Chromium Embedded Framework'
SUCCESSOR = ROOT / 'engine-patches/cef/download-temporary/series.pending.json'


def digest(path):
    checksum = hashlib.sha256()
    with path.open('rb') as source:
        for chunk in iter(lambda: source.read(1024 * 1024), b''):
            checksum.update(chunk)
    return checksum.hexdigest()


def run(*args):
    return subprocess.check_output(args, text=True).strip()


def load_overlay():
    overlay = json.loads((OVERLAY / 'series.pending.json').read_text())
    base = json.loads((ROOT / 'engine-patches/cef/media-series.json').read_text())
    if (overlay['schema'] != 1 or overlay['patch_sha256'] != digest(PATCH)
            or overlay['app_abi_sha256'] != digest(ABI_HEADER)
            or any(overlay[key] != base[key] for key in ('cef_commit', 'chromium_commit'))):
        raise SystemExit('Detached download overlay or base CEF pin identity mismatch')
    return overlay


def source_state(source, overlay):
    cef = source / 'cef'
    for folder, key in ((source, 'chromium_commit'), (cef, 'cef_commit')):
        if run('git', '-C', folder, 'rev-parse', 'HEAD') != overlay[key]:
            raise SystemExit('Detached download source revision mismatch: ' + str(folder))
    actual = []
    for entry in overlay['files']:
        path = cef / entry['path']
        if path.is_symlink() or not path.resolve().is_relative_to(cef) or (path.exists() and not path.is_file()):
            raise SystemExit('Unsafe detached download source path: ' + str(path))
        actual.append(digest(path) if path.exists() else None)
    if actual == [entry['base_sha256'] for entry in overlay['files']]:
        return 'base'
    if actual == [entry['final_sha256'] for entry in overlay['files']]:
        return 'patched'
    if actual == stacked_final(overlay):
        return 'patched'
    raise SystemExit('Detached download overlay source drift; source preserved')


def stacked_final(overlay):
    # The combined engine's download-temporary overlay edits a lifecycle file
    # afterwards. Accept its output only when its recorded input is exactly
    # this overlay's final state, so the lifecycle content is still verified.
    successor = json.loads(SUCCESSOR.read_text())
    later = {row['path']: row for row in successor['files']}
    final = []
    for entry in overlay['files']:
        row = later.get('cef/' + entry['path'])
        if row and row['before'] != entry['final_sha256']:
            return None
        final.append(row['after'] if row else entry['final_sha256'])
    return final


def framework_record(candidate, reference, overlay):
    subprocess.run([sys.executable, ROOT / 'scripts/engine/cef-site-permissions.py',
                    '--verify-framework', candidate, '--reference-framework', reference,
                    '--required-export', '_' + overlay['capability']], check=True)
    binary = candidate / FRAMEWORK_BINARY
    return {
        'schema': 1,
        'cef_commit': overlay['cef_commit'],
        'chromium_commit': overlay['chromium_commit'],
        'base_patch_key': run(sys.executable, ROOT / 'scripts/engine/cef-engine.py', 'key'),
        'reference_sha256': digest(reference / FRAMEWORK_BINARY),
        'patch_sha256': overlay['patch_sha256'],
        'app_abi_sha256': overlay['app_abi_sha256'],
        'framework_sha256': digest(binary),
        'architecture': run('xcrun', 'lipo', '-archs', binary),
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest='command', required=True)
    for name in ('source-state', 'apply', 'attest', 'verify'):
        command = commands.add_parser(name)
        if name != 'verify':
            command.add_argument('source', type=Path)
        if name in ('attest', 'verify'):
            command.add_argument('framework', type=Path)
            command.add_argument('reference', type=Path)
    args = parser.parse_args()
    overlay = load_overlay()
    if args.command in ('source-state', 'apply'):
        source = args.source.resolve()
        state = source_state(source, overlay)
        if args.command == 'apply' and state == 'base':
            apply = ['git', '-C', source / 'cef', 'apply']
            subprocess.run([*apply, '--check', PATCH], check=True)
            subprocess.run([*apply, PATCH], check=True)
            if source_state(source, overlay) != 'patched':
                raise SystemExit('Detached download overlay post-apply hash mismatch')
            state = 'patched'
        print(state)
        return

    framework = args.framework.resolve()
    reference = args.reference.resolve()
    sidecar = framework.with_suffix(framework.suffix + '.crack-download-lifecycle.json')
    if args.command == 'attest':
        if source_state(args.source.resolve(), overlay) != 'patched':
            raise SystemExit('Detached download framework requires the verified source overlay')
        record = framework_record(framework, reference, overlay)
        sidecar.write_text(json.dumps(record, indent=2) + '\n')
        print('Attested detached download framework:', sidecar)
    else:
        if not sidecar.is_file():
            raise SystemExit('Missing detached download framework attestation: ' + str(sidecar))
        if json.loads(sidecar.read_text()) != framework_record(framework, reference, overlay):
            raise SystemExit('Detached download framework attestation mismatch: ' + str(sidecar))
        print('Verified detached download framework:', framework)


if __name__ == '__main__':
    main()
