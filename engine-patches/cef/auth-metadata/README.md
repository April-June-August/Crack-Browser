# HTTP authentication origin metadata

Adds read-only metadata from Chromium's trustworthiness policy for the origin
of an HTTP authentication request, which Crack's native authentication dialog
shows. It changes no authentication callback and no credential handling.

Layer 3 of the combined engine, applied after `dialog-save-models` by
`scripts/engine/cef-combined-engine.py` through
`scripts/engine/cef-auth-metadata.py`. `series.pending.json` pins the hash of
`crack-auth-origin-trust.patch` and of every file it changes before and after,
so a tree that differs from the pinned engine is rejected instead of patched
with fuzz.

Files changed:

- `cef/libcef/browser/devtools/devtools_controller.cc`
