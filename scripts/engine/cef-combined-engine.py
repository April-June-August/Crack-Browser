#!/usr/bin/env python3
"""Apply, attest and verify Crack's combined CEF engine.

The combined engine stacks every audited engine overlay on the active base
series in one source tree, in this fixed order:

  1. dialogs            engine-patches/cef/dialogs
  2. dialog-save-models engine-patches/cef/dialog-save-models
  3. auth-metadata      engine-patches/cef/auth-metadata
  4. dialog-final-gaps  engine-patches/cef/dialog-final-gaps
  5. site-permissions   engine-patches/cef/site-permissions
  6. download-lifecycle engine-patches/cef/download-lifecycle
  7. download-abort     engine-patches/cef/download-abort
  8. download-temporary engine-patches/cef/download-temporary
  9. pane-host          engine-patches/cef/pane-host
 10. form-history       engine-patches/cef/form-history
 11. effects            engine-patches/cef/effects
 12. uninstall-source   engine-patches/cef/uninstall-source
 13. extension-popup    engine-patches/cef/extension-popup
 14. web-fullscreen     engine-patches/cef/web-fullscreen
 15. key-event-ack      engine-patches/cef/key-event-ack
 16. native-edit-state  engine-patches/cef/native-edit-state
 17. page-backdrop      engine-patches/cef/page-backdrop
 18. permission-element engine-patches/cef/permission-element
 19. media-capture      engine-patches/cef/media-capture
 20. external-protocol-launch engine-patches/cef/external-protocol-launch
 21. pip-size-limits    engine-patches/cef/pip-size-limits
 22. pip-host           engine-patches/cef/pip-host
 23. open-url-request   engine-patches/cef/open-url-request
 24. web-accessibility  engine-patches/cef/web-accessibility
 25. shutdown-confirmation engine-patches/cef/shutdown-confirmation

The base series (engine-patches/chromium, the native edit bridge and the media
series) must already be applied by scripts/engine/build-cef.sh. Each overlay's own
tool checks its exact input hashes, so a drifted tree is rejected rather than
patched with fuzz. The resulting framework is selected by build.sh through
.local/cef/combined-framework.path after `verify` succeeds.
"""

import argparse
import hashlib
import json
from pathlib import Path
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]
FRAMEWORK_BINARY = 'Chromium Embedded Framework'
SIDECAR_SUFFIX = '.crack-combined-engine.json'
STAMP = '.crack-combined-overlays-applied'
OVERLAYS = ROOT / 'engine-patches/cef'
DIALOG = OVERLAYS / 'dialogs/series.pending.json'
SAVE = OVERLAYS / 'dialog-save-models/series.pending.json'
AUTH = OVERLAYS / 'auth-metadata/series.pending.json'
GAPS = OVERLAYS / 'dialog-final-gaps/series.pending.json'
ABORT = OVERLAYS / 'download-abort/series.pending.json'
UNINSTALL = OVERLAYS / 'uninstall-source/series.pending.json'
PIP_HOST = OVERLAYS / 'pip-host/series.pending.json'
# Private bridge exports and the required form-history policy marker.
REQUIRED_EXPORTS = [
    '_cef_crack_form_history_disabled_v1',
    '_cef_crack_set_detached_download_observer_v1',
    '_cef_crack_site_permission_snapshot',
    '_cef_crack_site_permission_accept_once',
    '_cef_crack_site_permission_changed_setting',
    '_cef_crack_pane_host_attach_v1',
    '_cef_crack_pane_host_detach_v1',
    '_cef_crack_pane_host_focus_v1',
    '_cef_crack_pane_host_take_fallback_v1',
    '_cef_crack_pane_host_present_v1',
    '_cef_crack_pane_host_clear_v1',
    '_cef_crack_pane_host_shutdown_v1',
    '_cef_crack_external_protocol_set_handler_v1',
    '_cef_crack_external_protocol_respond_v1',
    '_cef_crack_external_protocol_launch_v1',
    '_cef_crack_effects_set_v1',
    '_cef_crack_extension_popup_set_handler_v1',
    '_cef_crack_extension_popup_close_v1',
    '_cef_crack_extension_popup_focus_v1',
    '_cef_crack_extension_action_run_v1',
    '_cef_crack_extension_action_details_v1',
    '_cef_crack_extension_action_subscribe_v1',
    '_cef_crack_extension_action_unsubscribe_v1',
    '_cef_crack_extension_command_key_v1',
    '_cef_crack_extension_command_set_handled_v1',
    '_cef_crack_key_event_ack_set_handler_v1',
    '_cef_crack_pip_host_set_handler_v1',
    '_cef_crack_pip_host_set_viewport_v1',
    '_cef_crack_open_url_request_take_v1',
    '_cef_crack_open_url_request_load_v1',
    '_cef_crack_open_url_request_discard_v1',
    '_cef_crack_accessibility_enable_basic_v1',
    '_cef_crack_accessibility_enable_screen_reader_v1',
    '_cef_crack_accessibility_disable_v1',
    '_cef_crack_shutdown_confirmation_start_v1',
    '_cef_crack_shutdown_confirmation_cancel_v1',
    '_cef_crack_shutdown_confirmation_close_browser_v1',
]
# Strings that only exist in the framework when the dialog bridge and the
# native edit state reply are linked.
REQUIRED_STRINGS = [b'CrackDialogs', b'nativeDialogs', b'Crack.NativeEdit.StateResult.v1']


def digest(path):
    checksum = hashlib.sha256()
    with Path(path).open('rb') as source:
        for chunk in iter(lambda: source.read(1024 * 1024), b''):
            checksum.update(chunk)
    return checksum.hexdigest()


def run(*args, **kwargs):
    return subprocess.run([str(a) for a in args], check=True, **kwargs)


def capture(*args):
    return subprocess.check_output([str(a) for a in args], text=True).strip()


def py(script, *args):
    run(sys.executable, ROOT / 'scripts/engine' / script, *args)


def steps(src):
    s = ['--chromium-src', src]
    return [
        ('dialogs', 'cef-dialogs.py', [*s, '--manifest', DIALOG]),
        ('dialog-save-models', 'cef-dialog-save-models.py',
         [*s, '--manifest', SAVE, '--predecessor-manifest', DIALOG]),
        ('auth-metadata', 'cef-auth-metadata.py',
         [*s, '--manifest', AUTH, '--primary-manifest', DIALOG, '--predecessor-manifest', SAVE]),
        ('dialog-final-gaps', 'cef-dialog-final-gaps.py',
         [*s, '--manifest', GAPS, '--primary-manifest', DIALOG, '--save-model-manifest', SAVE,
          '--predecessor-manifest', AUTH]),
    ]


def input_identity():
    """Hashes of every overlay input; any change requires a rebuild."""
    files = sorted(
        [p for p in OVERLAYS.glob('*/*') if p.suffix in ('.patch', '.json')]
        + [ROOT / 'Sources/CrackCEF/CrackDetachedDownloadsABI.h'])
    return {str(p.relative_to(ROOT)): digest(p) for p in files}


def apply(src):
    src = src.resolve()
    stamp = src / STAMP
    identity = json.dumps(input_identity(), sort_keys=True)
    if stamp.exists():
        if stamp.read_text() != identity:
            raise SystemExit('Combined overlays were applied from different inputs; use a fresh checkout')
        print('Combined overlays already applied')
        verify_source(src)
        return
    for name, script, args in steps(src):
        print('== apply', name, flush=True)
        py(script, 'apply', *args)
    print('== apply site-permissions', flush=True)
    py('cef-site-permissions.py', src)
    print('== apply download-lifecycle', flush=True)
    py('cef-download-lifecycle.py', 'apply', src)
    print('== apply download-abort', flush=True)
    py('cef-download-abort.py', 'apply', src)
    print('== apply download-temporary', flush=True)
    py('cef-download-abort.py', 'apply', src, '--overlay', 'download-temporary')
    print('== apply pane-host', flush=True)
    py('cef-download-abort.py', 'apply', src, '--overlay', 'pane-host')
    print('== apply form-history', flush=True)
    py('cef-download-abort.py', 'apply', src, '--overlay', 'form-history')
    print('== apply effects', flush=True)
    py('cef-download-abort.py', 'apply', src, '--overlay', 'effects')
    print('== apply uninstall-source', flush=True)
    py('cef-download-abort.py', 'apply', src, '--overlay', 'uninstall-source')
    print('== apply extension-popup', flush=True)
    py('cef-download-abort.py', 'apply', src, '--overlay', 'extension-popup')
    print('== apply web-fullscreen', flush=True)
    py('cef-download-abort.py', 'apply', src, '--overlay', 'web-fullscreen')
    print('== apply key-event-ack', flush=True)
    py('cef-download-abort.py', 'apply', src, '--overlay', 'key-event-ack')
    print('== apply native-edit-state', flush=True)
    py('cef-download-abort.py', 'apply', src, '--overlay', 'native-edit-state')
    print('== apply page-backdrop', flush=True)
    py('cef-download-abort.py', 'apply', src, '--overlay', 'page-backdrop')
    print('== apply permission-element', flush=True)
    py('cef-download-abort.py', 'apply', src, '--overlay', 'permission-element')
    print('== apply media-capture', flush=True)
    py('cef-download-abort.py', 'apply', src, '--overlay', 'media-capture')
    print('== apply external-protocol-launch', flush=True)
    py('cef-download-abort.py', 'apply', src, '--overlay', 'external-protocol-launch')
    print('== apply pip-size-limits', flush=True)
    py('cef-download-abort.py', 'apply', src, '--overlay', 'pip-size-limits')
    print('== apply pip-host', flush=True)
    py('cef-download-abort.py', 'apply', src, '--overlay', 'pip-host')
    print('== apply open-url-request', flush=True)
    py('cef-download-abort.py', 'apply', src, '--overlay', 'open-url-request')
    print('== apply web-accessibility', flush=True)
    py('cef-download-abort.py', 'apply', src, '--overlay', 'web-accessibility')
    print('== apply shutdown-confirmation', flush=True)
    py('cef-download-abort.py', 'apply', src, '--overlay', 'shutdown-confirmation')
    stamp.write_text(identity)
    verify_source(src)


def verify_source(src):
    # Only the last dialog layer is checked against its final state: earlier
    # layers' files are intentionally rewritten by the layers stacked on them.
    # Layer 12 (uninstall-source) rewrites one dialogs-layer file; its manifest
    # binds that rewrite to the dialog chain's final hash.
    name, script, args = steps(src)[-1]
    py(script, 'verify', *args, '--successor-manifest', UNINSTALL, '--successor-manifest', PIP_HOST)
    site = json.loads((OVERLAYS / 'site-permissions/manifest.json').read_text())
    # Layer 18 (permission-element) edits the site permission layer's prompt
    # file afterwards. Accept its output only when its recorded input is
    # exactly the site permission layer's final state.
    element = json.loads((OVERLAYS / 'permission-element/series.pending.json').read_text())
    later = {row['path']: row for row in element['files']}
    for row in site['files']:
        successor = later.get(row['path'])
        if successor and successor['before'] != row['after']:
            raise SystemExit('Permission element overlay does not continue the site permission overlay')
        if digest(src / row['path']) != (successor['after'] if successor else row['after']):
            raise SystemExit('Site permission overlay is not applied')
    if capture(sys.executable, ROOT / 'scripts/engine/cef-download-lifecycle.py', 'source-state', src) != 'patched':
        raise SystemExit('Download lifecycle overlay is not applied')
    py('cef-download-abort.py', 'verify', src)
    py('cef-download-abort.py', 'verify', src, '--overlay', 'download-temporary')
    py('cef-download-abort.py', 'verify', src, '--overlay', 'pane-host')
    py('cef-download-abort.py', 'verify', src, '--overlay', 'form-history')
    py('cef-download-abort.py', 'verify', src, '--overlay', 'effects')
    py('cef-download-abort.py', 'verify', src, '--overlay', 'uninstall-source')
    py('cef-download-abort.py', 'verify', src, '--overlay', 'extension-popup')
    py('cef-download-abort.py', 'verify', src, '--overlay', 'web-fullscreen')
    py('cef-download-abort.py', 'verify', src, '--overlay', 'key-event-ack')
    py('cef-download-abort.py', 'verify', src, '--overlay', 'native-edit-state')
    py('cef-download-abort.py', 'verify', src, '--overlay', 'page-backdrop')
    py('cef-download-abort.py', 'verify', src, '--overlay', 'permission-element')
    py('cef-download-abort.py', 'verify', src, '--overlay', 'media-capture')
    py('cef-download-abort.py', 'verify', src, '--overlay', 'external-protocol-launch')
    py('cef-download-abort.py', 'verify', src, '--overlay', 'pip-size-limits')
    py('cef-download-abort.py', 'verify', src, '--overlay', 'pip-host')
    py('cef-download-abort.py', 'verify', src, '--overlay', 'open-url-request')
    py('cef-download-abort.py', 'verify', src, '--overlay', 'web-accessibility')
    py('cef-download-abort.py', 'verify', src, '--overlay', 'shutdown-confirmation')


def record(framework, reference):
    binary = framework / FRAMEWORK_BINARY
    py('cef-site-permissions.py', '--verify-framework', framework, '--reference-framework', reference,
       *[a for e in REQUIRED_EXPORTS for a in ('--required-export', e)])
    data = binary.read_bytes()
    missing = [s.decode() for s in REQUIRED_STRINGS if s not in data]
    if missing:
        raise SystemExit('Combined framework lacks dialog bridge strings: ' + ', '.join(missing))
    series = json.loads((OVERLAYS / 'media-series.json').read_text())
    return {
        'schema': 1,
        'cef_commit': series['cef_commit'],
        'chromium_commit': series['chromium_commit'],
        'base_patch_key': capture(sys.executable, ROOT / 'scripts/engine/cef-engine.py', 'key'),
        'overlay_inputs': input_identity(),
        'reference_sha256': digest(reference / FRAMEWORK_BINARY),
        'framework_sha256': digest(binary),
        'architecture': capture('xcrun', 'lipo', '-archs', binary),
        'uuid': capture('xcrun', 'dwarfdump', '--uuid', binary).split()[1],
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest='command', required=True)
    sub.add_parser('apply').add_argument('source', type=Path)
    sub.add_parser('verify-source').add_argument('source', type=Path)
    for name in ('attest', 'verify'):
        c = sub.add_parser(name)
        if name == 'attest':
            c.add_argument('source', type=Path)
        c.add_argument('framework', type=Path)
        c.add_argument('reference', type=Path)
    a = parser.parse_args()
    if a.command == 'apply':
        apply(a.source)
        return
    if a.command == 'verify-source':
        verify_source(a.source.resolve())
        return
    framework, reference = a.framework.resolve(), a.reference.resolve()
    sidecar = framework.with_suffix(framework.suffix + SIDECAR_SUFFIX)
    if a.command == 'attest':
        verify_source(a.source.resolve())
        sidecar.write_text(json.dumps(record(framework, reference), indent=2) + '\n')
        print('Attested combined CEF framework:', sidecar)
        return
    if not sidecar.is_file():
        raise SystemExit('Missing combined framework attestation: ' + str(sidecar))
    if json.loads(sidecar.read_text()) != record(framework, reference):
        raise SystemExit('Combined framework attestation mismatch: ' + str(sidecar))
    print('Verified combined CEF framework:', framework)


if __name__ == '__main__':
    main()
