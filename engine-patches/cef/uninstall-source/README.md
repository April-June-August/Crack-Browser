# Extension uninstall confirmation

Shows an extension's uninstall confirmation on the page that requested it. The
`dialogs` layer chose the dialog owner by window, which is ambiguous whenever
a window has more than one loaded tab.

Layer 12 of the combined engine, applied after `effects` by
`scripts/engine/cef-combined-engine.py` through
`scripts/engine/cef-download-abort.py --overlay uninstall-source`.
`series.pending.json` pins the hash of `uninstall-source.patch` and of every
file it changes before and after, so a tree that differs from the pinned
engine is rejected instead of patched with fuzz.

Files changed:

- `chrome/browser/extensions/api/management/chrome_management_api_delegate.cc`
- `chrome/browser/extensions/extension_uninstall_dialog.cc`
- `chrome/browser/extensions/extension_uninstall_dialog.h`
- `chrome/browser/ui/extensions/extension_uninstall_dialog_impl.cc`
