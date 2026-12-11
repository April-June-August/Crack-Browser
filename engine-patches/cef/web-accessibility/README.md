# Accessibility for the web contents of the whole process

Lets the embedder turn on Chromium's accessibility tree for every page in the
process. Chrome's own `NSApplication` does this when an assistive client
starts using the application or VoiceOver starts; with CEF the
`NSApplication` is the embedder's, so those signals never reach Chromium and
the page area shows up to assistive clients as an empty group. CEF's
`CefBrowserHost::SetAccessibilityState` changes only one browser.

With this layer the client holds the two process-wide modes Chrome would:
`cef_crack_accessibility_enable_basic_v1` holds `kAXModeBasic` while an
assistive client uses the application, and
`cef_crack_accessibility_enable_screen_reader_v1` holds `kAXModeComplete`
while a screen reader runs. `cef_crack_accessibility_disable_v1` releases
both, the screen reader mode first. Like the modes Chrome enables, they apply
at once to every existing page and to each one created later. Each call
returns false, changing nothing, before CEF is initialized, once it is
shutting down and off the UI thread. Crack calls them from its application
object, as Arc does.

Layer 24 of the combined engine, applied after `open-url-request` by
`scripts/engine/cef-combined-engine.py` through
`scripts/engine/cef-download-abort.py --overlay web-accessibility`.
`series.pending.json` pins the hash of `web-accessibility.patch` and of the
file it changes before and after, so a tree that differs from the pinned
engine is rejected instead of patched with fuzz.

Files changed:

- `cef/libcef/browser/browser_platform_delegate.cc`
