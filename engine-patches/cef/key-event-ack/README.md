# Keys the page consumed

Reports keyboard events the page consumed (`preventDefault`) to Crack. CEF
reports a key only before the page sees it and when the page leaves it
unhandled; Crack's shortcut conflict rules also need the consumed ones.

Layer 15 of the combined engine, applied after `web-fullscreen` by
`scripts/engine/cef-combined-engine.py` through
`scripts/engine/cef-download-abort.py --overlay key-event-ack`.
`series.pending.json` pins the hash of `key-event-ack.patch` and of every file
it changes before and after, so a tree that differs from the pinned engine is
rejected instead of patched with fuzz.

Files changed:

- `cef/libcef/browser/browser_contents_delegate.h`
- `cef/libcef/browser/browser_contents_delegate.cc`
