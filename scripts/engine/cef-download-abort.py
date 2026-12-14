#!/usr/bin/env python3
"""Apply/verify the CEF download-abort overlay on a matching source tree.

When a tab's CEF browser is destroyed, CEF's request interception layer
aborts every in-flight request of that browser with ERR_ABORTED. A navigation
whose response Chromium already handed to the download manager is still
streamed through CEF's proxy loader, so the abort reaches the download and
Chromium records it as USER_CANCELED. This overlay records such requests when
NavigationRequest hands them to the download manager and makes CEF skip them
on browser-only destruction. See engine-patches/cef/download-abort/README.md.

`--overlay download-temporary` applies the same hash-checked procedure to
engine-patches/cef/download-temporary, which keeps temporary and transient
downloads away from the client download handler (see its README.md).
`--overlay pane-host` does the same for engine-patches/cef/pane-host, the
external NSView host for Chrome-style tabs (see its README.md).
`--overlay form-history` applies Crack's suppression of single-field history.
`--overlay effects` applies the per-site effects used by Boosts (see its README.md).
`--overlay uninstall-source` routes the extension uninstall confirmation to the
requesting page (see its README.md).
`--overlay extension-popup` hands extension popups to the embedder's own window
instead of Chrome's bubble (see its README.md).
`--overlay web-fullscreen` keeps page fullscreen of embedder-hosted pages out of
their unshown Chrome window (see its README.md).
`--overlay key-event-ack` reports keyboard events pages consumed to the embedder
(see its README.md).
`--overlay native-edit-state` answers the embedder's query for a frame's edit
command state (see its README.md).
`--overlay page-backdrop` keeps a page opaque while Chrome's own page background
is hidden (see its README.md).
`--overlay permission-element` asks the operating system for a permission at the
system step of the permission element flow (see its README.md).
`--overlay media-capture` reports the camera and microphone streams Chrome
grants itself through OnMediaAccessChange (see its README.md).
`--overlay external-protocol-launch` lets the embedder start an external
protocol launch from the page that asked for new contents (see its README.md).
`--overlay pip-size-limits` leaves the size limits of an externally laid out
Picture in Picture window to the embedder (see its README.md).
`--overlay pip-host` hands a Picture in Picture video to the embedder's own
window instead of opening Chrome's (see its README.md).
`--overlay open-url-request` lets the embedder load a new-contents request
with its body into a browser of its own (see its README.md).
`--overlay web-accessibility` lets the embedder turn on accessibility for the
web contents of the whole process (see its README.md).
`--overlay shutdown-confirmation` lets the embedder ask the pages before the
application quits (see its README.md).
"""
import argparse
import hashlib
import json
from pathlib import Path
import subprocess

ROOT = Path(__file__).resolve().parents[2]
OVERLAYS = ('download-abort', 'download-temporary', 'pane-host', 'form-history', 'effects',
            'uninstall-source', 'extension-popup', 'web-fullscreen', 'key-event-ack',
            'native-edit-state', 'page-backdrop', 'permission-element', 'media-capture',
            'external-protocol-launch', 'pip-size-limits', 'pip-host', 'open-url-request',
            'web-accessibility', 'shutdown-confirmation')
OVERLAY = ROOT / 'engine-patches/cef/download-abort'


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def load():
    manifest = json.loads((OVERLAY / 'series.pending.json').read_text())
    patch = OVERLAY / manifest['patch']
    if manifest['schema'] != 1 or digest(patch) != manifest['patch_sha256']:
        raise SystemExit(f'{OVERLAY.name} overlay patch identity mismatch')
    return manifest, patch


def state(source, manifest):
    for folder, key in ((source, 'chromium_commit'), (source / 'cef', 'cef_commit')):
        head = subprocess.check_output(['git', '-C', folder, 'rev-parse', 'HEAD'], text=True).strip()
        if head != manifest[key]:
            raise SystemExit(f'{OVERLAY.name} source revision mismatch: {folder}')
    actual = []
    for row in manifest['files']:
        path = source / row['path']
        if path.is_symlink() or not path.resolve().is_relative_to(source) or (path.exists() and not path.is_file()):
            raise SystemExit(f'Unsafe {OVERLAY.name} source path: {path}')
        actual.append(digest(path) if path.exists() else None)
    if actual == [row['before'] for row in manifest['files']]:
        return 'base'
    if actual == [row['after'] for row in manifest['files']]:
        return 'patched'
    raise SystemExit(f'{OVERLAY.name} overlay source drift; source preserved')


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('command', choices=('check', 'apply', 'verify'))
    parser.add_argument('source', type=Path)
    parser.add_argument('--overlay', choices=OVERLAYS, default=OVERLAYS[0])
    args = parser.parse_args()
    global OVERLAY
    OVERLAY = ROOT / 'engine-patches/cef' / args.overlay
    manifest, patch = load()
    source = args.source.resolve()
    current = state(source, manifest)
    if args.command == 'verify':
        if current != 'patched':
            raise SystemExit(f'{OVERLAY.name} overlay is not applied')
    elif current == 'base':
        command = ['git', '-C', source, 'apply']
        subprocess.run([*command, '--check', patch], check=True)
        if args.command == 'apply':
            subprocess.run([*command, patch], check=True)
            if state(source, manifest) != 'patched':
                raise SystemExit(f'{OVERLAY.name} overlay output hash mismatch')
            current = 'patched'
    print(current)


if __name__ == '__main__':
    main()
