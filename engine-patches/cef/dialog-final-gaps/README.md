# Remaining dialog entry points

Routes the last Chromium dialog entry points that the earlier dialog layers
leave to Chrome's UI.

Layer 4 of the combined engine, applied after `auth-metadata` by
`scripts/engine/cef-combined-engine.py` through
`scripts/engine/cef-dialog-final-gaps.py`. `series.pending.json` pins the hash
of `crack-dialog-final-gaps.patch` and of every file it changes before and
after, so a tree that differs from the pinned engine is rejected instead of
patched with fuzz.

Files changed:

- `chrome/browser/ui/views/frame/browser_view.cc`
- `chrome/browser/ui/views/profiles/profile_picker_view.cc`
