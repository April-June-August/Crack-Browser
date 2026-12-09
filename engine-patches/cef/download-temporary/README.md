# Temporary and transient downloads

Keeps temporary and transient downloads away from the client download handler,
from their creation through every later update, so they never appear in
Crack's download list, as in Arc.

Layer 8 of the combined engine, applied after `download-abort` by
`scripts/engine/cef-combined-engine.py` through
`scripts/engine/cef-download-abort.py --overlay download-temporary`.
`series.pending.json` pins the hash of `download-temporary.patch` and of every
file it changes before and after, so a tree that differs from the pinned
engine is rejected instead of patched with fuzz.

Files changed:

- `cef/libcef/browser/download_manager_delegate_impl.cc`
