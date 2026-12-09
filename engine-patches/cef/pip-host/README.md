# Picture in Picture video in the embedder's window

Lets the embedder show a tab's Picture in Picture video in a window of its
own, as Arc does. With a handler registered through
`cef_crack_pip_host_set_handler_v1` that accepts the tab's browser, Chromium's
Picture in Picture window is never created: a coordinator stands in for it,
draws the video surface into a plain `NSView` through a compositor of its own
and hands that view to the embedder, which puts it in its own panel. Showing,
hiding and closing the window and changes of the video's natural size become
handler calls, and `cef_crack_pip_host_set_viewport_v1` sets the size that the
page is told the window has. Crack's media snapshot reports a hosted video by
its host and its control visibilities instead of window bounds. A browser the
handler does not accept, such as one in Peek, in Little Crack or of an
extension page, keeps Chromium's own window.

Layer 22 of the combined engine, applied after `pip-size-limits` by
`scripts/engine/cef-combined-engine.py` through
`scripts/engine/cef-download-abort.py --overlay pip-host`.
`series.pending.json` pins the hash of `pip-host.patch` and of each file it
changes before and after, so a tree that differs from the pinned engine is
rejected instead of patched with fuzz.

Files changed:

- `cef/libcef/browser/chrome/chrome_content_browser_client_cef.h`
- `cef/libcef/browser/chrome/crack_pip_host.h` (new)
- `cef/libcef/browser/chrome/crack_pip_host_mac.mm` (new, built as part of
  `browser_platform_delegate_native_mac.mm`)
- `cef/libcef/browser/devtools/devtools_controller.cc`
- `cef/libcef/browser/native/browser_platform_delegate_native_mac.mm`
