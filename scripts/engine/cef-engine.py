#!/usr/bin/env python3
"""Native CEF patch identity, guarded source application and distribution pins."""
import argparse, hashlib, json, os, re, shutil, struct, subprocess, sys, tarfile, tempfile
from pathlib import Path, PurePosixPath

ROOT = Path(__file__).resolve().parents[2]
SERIES = Path('engine-patches/cef/media-series.json')
FRAMEWORK = 'Release/Chromium Embedded Framework.framework/Chromium Embedded Framework'
WRAPPER = 'build/libcef_dll_wrapper/libcef_dll_wrapper.a'
IMMUTABLE = ('Release', 'include', 'cmake', 'libcef_dll', 'CMakeLists.txt')

def digest(p):
    h = hashlib.sha256()
    with Path(p).open('rb') as f:
        for b in iter(lambda: f.read(1024 * 1024), b''): h.update(b)
    return h.hexdigest()

def safe_path(value):
    p = PurePosixPath(value)
    if not value or p.is_absolute() or '..' in p.parts or str(p) != value: raise ValueError(f'Unsafe relative path: {value}')
    return p

def load_series(repo):
    d = json.loads((repo / SERIES).read_text())
    if d.get('schema') != 1: raise ValueError('Unsupported native patch series')
    if {p.name for p in (repo / SERIES.parent).glob('*.patch')} != {p['path'] for p in d['series']}:
        raise ValueError('Native patch files differ from ordered series; update the manifest and pin')
    for p in d['series']:
        safe_path(p['path'])
        if p['root'] not in ('cef', 'chromium'): raise ValueError('Unknown patch root')
        if digest(repo / SERIES.parent / p['path']) != p['sha256']: raise ValueError('Native patch hash drift: ' + p['path'])
    for p in d['files']: safe_path(p['path'])
    return d

def patch_key(repo):
    s = load_series(repo)
    paths = [Path('engine-patches/cef-native-edit/cef-native-edit-result.patch')]
    paths += [p.relative_to(repo) for p in sorted((repo / 'engine-patches/chromium').glob('*.patch'))]
    paths += [SERIES] + [SERIES.parent / p['path'] for p in s['series']]
    material = ''.join(f'{digest(repo / p)}  {p.as_posix()}\n' for p in paths)
    return hashlib.sha256(material.encode()).hexdigest()

def check_version(series, version, arch):
    if version != series['cef_version'] or arch != series['architecture']: raise ValueError('Native media series must be ported for this CEF version/architecture')

def file_record(root, p):
    rel = p.relative_to(root).as_posix(); safe_path(rel)
    if p.is_symlink():
        target = os.readlink(p)
        if not p.resolve().is_relative_to(root.resolve()): raise ValueError('Escaping CEF symlink: ' + rel)
        return {'path': rel, 'symlink': target}
    return {'path': rel, 'sha256': digest(p), 'size': p.stat().st_size}

def records(root, wrapper=False):
    out = []
    for name in IMMUTABLE:
        p = root / name
        if not p.exists(): raise ValueError('Missing CEF distribution path: ' + name)
        files = sorted(p.rglob('*')) if p.is_dir() else [p]
        # Finder writes .DS_Store into any folder it opens; it is not part of CEF.
        out += [file_record(root, f) for f in files
                if (f.is_file() or f.is_symlink()) and f.name != '.DS_Store']
    if wrapper: out.append(file_record(root, root / WRAPPER))
    return out

def verify_files(root, files):
    if records(root, any(f['path'] == WRAPPER for f in files)) != files:
        raise ValueError('CEF immutable file inventory mismatch')
    for f in files:
        p = root / str(safe_path(f['path']))
        if 'symlink' in f:
            if not p.is_symlink() or os.readlink(p) != f['symlink'] or not p.resolve().is_relative_to(root.resolve()): raise ValueError('CEF symlink mismatch: ' + f['path'])
        elif not p.is_file() or p.is_symlink() or p.stat().st_size != f['size'] or digest(p) != f['sha256']:
            raise ValueError('CEF file mismatch: ' + f['path'])

def verify_header(root, version, arch):
    text = (root / 'include/cef_version.h').read_text()
    m = re.search(r'^#define CEF_VERSION "([^"]+)"', text, re.M)
    if not m or m[1] != version: raise ValueError('CEF header version mismatch')
    with (root / FRAMEWORK).open('rb') as f: header = f.read(8)
    if arch != 'macosarm64' or len(header) != 8 or struct.unpack('<II', header) != (0xfeedfacf, 0x100000c): raise ValueError('CEF framework is not the pinned arm64 Mach-O')

def verify_metadata(repo, d, version, arch):
    s = load_series(repo); check_version(s, version, arch)
    if d.get('schema') != 1 or d.get('cef_version') != version or d.get('architecture') != arch or d.get('patch_key') != patch_key(repo): raise ValueError('CEF manifest version, architecture or patch identity mismatch')
    if d.get('cef_commit') != s['cef_commit'] or d.get('chromium_commit') != s['chromium_commit']: raise ValueError('CEF manifest source identity mismatch')
    files = d.get('files', [])
    for f in files:
        path = safe_path(f['path'])
        if path.parts[0] not in IMMUTABLE and f['path'] != WRAPPER: raise ValueError('Unexpected CEF manifest path')
    if len({f['path'] for f in files}) != len(files): raise ValueError('Duplicate CEF manifest file')
    if not files or FRAMEWORK not in {f.get('path') for f in files}: raise ValueError('CEF manifest lacks framework identity')
    return d

def metadata(repo, root, version, arch, kind, wrapper=False):
    s = load_series(repo); check_version(s, version, arch); verify_header(root, version, arch)
    return {'schema': 1, 'kind': kind, 'cef_version': version, 'architecture': arch, 'cef_commit': s['cef_commit'], 'chromium_commit': s['chromium_commit'], 'patch_key': patch_key(repo), 'files': records(root, wrapper)}

def apply_series(repo, source, version, arch, git_check=True):
    d = load_series(repo); check_version(d, version, arch)
    if git_check:
        for folder, expected in [(source, d['chromium_commit']), (source / 'cef', d['cef_commit'])]:
            if subprocess.check_output(['git', '-C', str(folder), 'rev-parse', 'HEAD'], text=True).strip() != expected: raise ValueError('Native media source commit mismatch')
    def source_hash(base, path):
        target = base / path
        for part in (target, *target.parents):
            if part == base: break
            if part.is_symlink(): raise ValueError('Native source symlink is unsafe: ' + path)
        if target.exists() and not target.is_file(): raise ValueError('Native source path is not a file: ' + path)
        return digest(target) if target.is_file() else None
    def hashes(base): return {f['path']: source_hash(base, f['path']) for f in d['files']}
    current = hashes(source); final = {f['path']: f['final_sha256'] for f in d['files']}; initial = {f['path']: f['base_sha256'] for f in d['files']}
    if any(value is None for value in final.values()): raise ValueError('Native source deletion is unsupported')
    if current == final: return 'already applied'
    if current != initial: raise ValueError('Native media source is partial or modified; preserving it without applying patches')
    with tempfile.TemporaryDirectory(prefix='crack-cef-media-') as td:
        stage = Path(td) / 'stage'; backups = Path(td) / 'original'
        for path in current:
            for dest in [stage / path, backups / path]:
                dest.parent.mkdir(parents=True, exist_ok=True)
                if current[path] is not None: shutil.copy2(source / path, dest)
        for p in d['series']:
            cwd = stage / 'cef' if p['root'] == 'cef' else stage
            for flags in [['--check'], []]: subprocess.run(['git', '-C', str(cwd), 'apply', *flags, str(repo / SERIES.parent / p['path'])], check=True)
        if hashes(stage) != final: raise ValueError('Native media staged result does not match verified source')
        if hashes(source) != current: raise ValueError('Native media source changed during staging; no files replaced')
        written = []; temporary_files = []; created_directories = []
        try:
            for path in current:
                target = source / path
                if source_hash(source, path) != current[path]: raise ValueError('Source drift during native patch commit')
                missing = []; parent = target.parent
                while not parent.exists(): missing.append(parent); parent = parent.parent
                for parent in reversed(missing): parent.mkdir(); created_directories.append(parent)
                with tempfile.NamedTemporaryFile(prefix=target.name + '.crack-media-stage-', dir=target.parent, delete=False) as handle:
                    temp = Path(handle.name)
                temporary_files.append(temp)
                shutil.copy2(stage / path, temp)
                if source_hash(source, path) != current[path]: raise ValueError('Source drift before native patch replacement')
                os.replace(temp, target); written.append(path)
        except BaseException:
            for path in reversed(written):
                if source_hash(source, path) != final[path]: raise RuntimeError('Concurrent source change prevents safe rollback: ' + path)
                if current[path] is None: (source / path).unlink()
                else: shutil.copy2(backups / path, source / path)
            for parent in reversed(created_directories):
                try: parent.rmdir()
                except OSError: pass # preserve directories populated by concurrent work
            raise
        finally:
            for temp in temporary_files:
                if temp.exists(): temp.unlink()
    return 'applied verified native media series'

def write_json(path, d):
    path.parent.mkdir(parents=True, exist_ok=True)
    temp = path.with_suffix(path.suffix + '.tmp')
    if temp.exists(): raise ValueError('Manifest temporary path already exists')
    temp.write_text(json.dumps(d, indent=2) + '\n'); os.replace(temp, path)

def verify_archive(repo, archive, manifest, version, arch):
    d = verify_metadata(repo, json.loads(manifest.read_text()), version, arch)
    if d.get('kind') != 'distribution' or digest(archive) != d.get('archive_sha256'): raise ValueError('CEF archive digest mismatch')
    name = f'cef_binary_{version}_{arch}_minimal'; expected = {name + '/' + f['path']: f for f in d['files']}
    with tarfile.open(archive, 'r:bz2') as t:
        members = t.getmembers(); seen = set()
        for m in members:
            path = PurePosixPath(m.name)
            if path.is_absolute() or '..' in path.parts or path.parts[0] != name: raise ValueError('Unsafe CEF archive member')
            if m.islnk(): raise ValueError('Hard links are not supported in CEF distribution')
            if not (m.isfile() or m.isdir() or m.issym()): raise ValueError('Unsupported CEF archive member')
            if m.name in seen: raise ValueError('Duplicate CEF archive member')
            seen.add(m.name)
            if m.issym():
                parts = list(path.parent.parts)
                for part in PurePosixPath(m.linkname).parts:
                    if part == '..':
                        if len(parts) <= 1: raise ValueError('Escaping archive symlink')
                        parts.pop()
                    elif part == '/': raise ValueError('Absolute archive symlink')
                    elif part != '.': parts.append(part)
            if m.name in expected:
                f = expected.pop(m.name)
                if 'symlink' in f:
                    if not m.issym() or m.linkname != f['symlink']: raise ValueError('CEF archive symlink mismatch')
                elif not m.isfile() or m.size != f['size'] or hashlib.sha256(t.extractfile(m).read()).hexdigest() != f['sha256']: raise ValueError('CEF archive content mismatch')
        if expected: raise ValueError('CEF archive missing attested files')
    return d

def main():
    p = argparse.ArgumentParser(); p.add_argument('command', choices=['key', 'apply', 'pin', 'verify-pin', 'attest', 'verify-archive', 'verify-distribution', 'verify-manifest']); p.add_argument('--repo', type=Path, default=ROOT); p.add_argument('--version'); p.add_argument('--arch', default='macosarm64'); p.add_argument('--source', type=Path); p.add_argument('--directory', type=Path); p.add_argument('--manifest', type=Path); p.add_argument('--archive', type=Path); p.add_argument('--expected-framework-sha256'); p.add_argument('--evidence'); a = p.parse_args(); repo = a.repo.resolve()
    if a.command == 'key': print(patch_key(repo)); return
    if not a.version: p.error('--version is required')
    if a.command == 'apply': print(apply_series(repo, a.source.resolve(), a.version, a.arch)); return
    if a.command == 'verify-manifest':
        d = verify_metadata(repo, json.loads(a.manifest.read_text()), a.version, a.arch)
        if d.get('kind') != 'distribution' or not re.fullmatch('[0-9a-f]{64}', d.get('archive_sha256', '')): raise ValueError('Distribution manifest must attest its archive')
        print('CEF distribution manifest verified'); return
    if a.command == 'verify-archive': verify_archive(repo, a.archive, a.manifest, a.version, a.arch); print('CEF archive verified'); return
    if a.command.startswith('verify-'):
        d = verify_metadata(repo, json.loads(a.manifest.read_text()), a.version, a.arch); verify_header(a.directory, a.version, a.arch); verify_files(a.directory, d['files'])
        if a.command == 'verify-pin' and (d.get('kind') != 'local-native-fork' or WRAPPER not in {f['path'] for f in d['files']}): raise ValueError('CEF local pin must include native framework and built wrapper')
        print('CEF identity verified'); return
    if a.command == 'pin':
        if not a.expected_framework_sha256 or digest(a.directory / FRAMEWORK) != a.expected_framework_sha256: raise ValueError('Explicit validated framework digest is required for pinning')
        d = metadata(repo, a.directory, a.version, a.arch, 'local-native-fork', True); d['validation_evidence'] = a.evidence
    else:
        d = metadata(repo, a.directory, a.version, a.arch, 'distribution'); d['archive_sha256'] = digest(a.archive)
    write_json(a.manifest, d); print('Wrote ' + str(a.manifest))

if __name__ == '__main__':
    try: main()
    except (ValueError, OSError, subprocess.CalledProcessError) as e: print('CEF engine: ' + str(e), file=sys.stderr); sys.exit(1)
