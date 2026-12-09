# Camera and microphone use reported to the client

Reports through CEF's `OnMediaAccessChange` when a page uses the camera or the
microphone, also for streams that Chrome's own permission flow granted. CEF
reported only streams its client had granted itself, so a client that leaves
media requests to Chrome never heard of them. With this layer CEF's media
stream registrar also follows Chrome's capture indicator for the browser's
page, and it is created with the browser instead of on the first request the
client answers. Crack uses the signal for the capture dot on tabs and for its
media controls.

Layer 19 of the combined engine, applied after `permission-element` by
`scripts/engine/cef-combined-engine.py` through
`scripts/engine/cef-download-abort.py --overlay media-capture`.
`series.pending.json` pins the hash of `media-capture.patch` and of every file
it changes before and after, so a tree that differs from the pinned engine is
rejected instead of patched with fuzz.

Files changed:

- `cef/libcef/browser/browser_host_base.cc`
- `cef/libcef/browser/media_stream_registrar.cc`
- `cef/libcef/browser/media_stream_registrar.h`
