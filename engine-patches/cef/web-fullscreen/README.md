# Page fullscreen in the embedder window

Keeps page fullscreen, such as a video player's fullscreen button, in Crack's
own window. Without it, Chrome's fullscreen controller made the page's unshown
Chrome window visible and fullscreen.

Layer 14 of the combined engine, applied after `extension-popup` by
`scripts/engine/cef-combined-engine.py` through
`scripts/engine/cef-download-abort.py --overlay web-fullscreen`.
`series.pending.json` pins the hash of `web-fullscreen.patch` and of every
file it changes before and after, so a tree that differs from the pinned
engine is rejected instead of patched with fuzz.

Files changed:

- `cef/libcef/browser/views/native_widget_mac.h`
- `cef/libcef/browser/views/native_widget_mac.mm`
