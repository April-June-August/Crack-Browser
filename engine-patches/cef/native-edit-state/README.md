# Undo and Redo state of the focused frame

Answers Crack's question whether the focused frame can undo and redo right
now. While a page has focus, Chromium enables Edit > Undo and Redo for any
page, and the browser process does not know whether the page has anything to
undo. Crack uses the answer to show in the open Edit menu what Command-Z would
do. The query is read only: it never runs an edit command or a script.

Layer 16 of the combined engine, applied after `key-event-ack` by
`scripts/engine/cef-combined-engine.py` through
`scripts/engine/cef-download-abort.py --overlay native-edit-state`.
`series.pending.json` pins the hash of `native-edit-state.patch` and of every
file it changes before and after, so a tree that differs from the pinned engine
is rejected instead of patched with fuzz.

Files changed:

- `cef/libcef/renderer/frame_impl.h`
- `cef/libcef/renderer/frame_impl.cc`
