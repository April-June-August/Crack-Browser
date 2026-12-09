#!/usr/bin/env python3
"""Apply the audited Crack permission overlay to the matching CEF source tree."""
import argparse
import hashlib
import json
from pathlib import Path
import subprocess

ROOT = Path(__file__).resolve().parents[2]
OVERLAY = ROOT / 'engine-patches/cef/site-permissions'
FRAMEWORK = 'Chromium Embedded Framework'
PERMISSION_EXPORTS = {
    '_cef_crack_site_permission_snapshot',
    '_cef_crack_site_permission_accept_once',
    '_cef_crack_site_permission_changed_setting',
}

def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()

def verify_framework(candidate, reference, required_exports=PERMISSION_EXPORTS):
    """Check the bundle supplies the private bridge and the pinned CEF ABI."""
    for folder in (candidate, reference):
        if (folder.name != FRAMEWORK + '.framework' or not (folder / FRAMEWORK).is_file()
                or not (folder / 'Libraries/libcef_sandbox.dylib').is_file()):
            raise SystemExit('Incomplete CEF framework: ' + str(folder))
    binary = candidate / FRAMEWORK
    stock = reference / FRAMEWORK

    def run(*args):
        return subprocess.check_output(args, text=True).strip()

    if run('xcrun', 'lipo', '-archs', str(binary)) != run('xcrun', 'lipo', '-archs', str(stock)):
        raise SystemExit('CEF architecture mismatch')
    # Ignore otool's path header; compare install name, compatibility and
    # current version. The CEF loader also verifies the API hash at startup.
    def identity(path):
        return run('xcrun', 'otool', '-L', str(path)).splitlines()[1].strip()

    if identity(binary) != identity(stock):
        raise SystemExit('CEF install name or version mismatch')

    def exports(path):
        return {line.split()[-1] for line in run('xcrun', 'nm', '-gjU', str(path)).splitlines()
                if line.startswith('_cef_')}

    if missing := (exports(stock) | required_exports) - exports(binary):
        raise SystemExit('CEF framework missing required exports: ' + ', '.join(sorted(missing)))
    print('Verified CEF framework and required exports:', binary)

def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('source', nargs='?', type=Path)
    parser.add_argument('--check', action='store_true')
    parser.add_argument('--verify-framework', type=Path)
    parser.add_argument('--reference-framework', type=Path)
    parser.add_argument('--required-export', action='append')
    args = parser.parse_args()
    if args.verify_framework and args.reference_framework and not (args.source or args.check):
        verify_framework(args.verify_framework, args.reference_framework,
                         set(args.required_export) if args.required_export else PERMISSION_EXPORTS)
        return
    if args.source is None or args.verify_framework or args.reference_framework or args.required_export:
        parser.error('supply a source tree or both framework verification arguments')
    source = args.source.resolve()
    patch = OVERLAY / 'site-permissions.patch'
    manifest = json.loads((OVERLAY / 'manifest.json').read_text())
    if manifest['schema'] != 1 or digest(patch) != manifest['patch_sha256']:
        raise SystemExit('Site permission patch identity mismatch')
    for folder, key in ((source, 'chromium_commit'), (source / 'cef', 'cef_commit')):
        if subprocess.check_output(['git', '-C', folder, 'rev-parse', 'HEAD'], text=True).strip() != manifest[key]:
            raise SystemExit('Site permission source revision mismatch: ' + str(folder))
    files = [(source / row['path'], row['before'], row['after']) for row in manifest['files']]
    if any(not path.is_file() or path.is_symlink() or not path.resolve().is_relative_to(source)
           for path, _, _ in files):
        raise SystemExit('Site permission overlay requires regular source files')
    actual = [digest(path) for path, _, _ in files]
    if actual == [after for _, _, after in files]:
        print('Site permission overlay already applied and verified')
        return
    if actual != [before for _, before, _ in files]:
        raise SystemExit('Site permission source was modified; leaving it intact')
    command = ['git', '-C', source, 'apply']
    subprocess.run([*command, '--check', patch], check=True)
    if args.check:
        print('Site permission overlay applies cleanly')
        return
    subprocess.run([*command, patch], check=True)
    if [digest(path) for path, _, _ in files] != [after for _, _, after in files]:
        raise SystemExit('Site permission overlay output hash mismatch')
    print('Applied and verified site permission overlay')

if __name__ == '__main__':
    main()
