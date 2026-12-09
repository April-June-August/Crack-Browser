# Opaque page backdrop

Keeps a page opaque while Chrome's own page background is hidden. CEF hides
that background for a browser hosted in a Views window, so that Chrome's theme
color is not applied to the page; Chromium then made the page's view
transparent. A page without a CSS background did not paint its backdrop in the
first document of a new tab or after a cross-site navigation, and effects that
read the page's own pixels, such as `backdrop-filter` and Boost colors, had
nothing to work on there.

Layer 17 of the combined engine, applied after `native-edit-state` by
`scripts/engine/cef-combined-engine.py` through
`scripts/engine/cef-download-abort.py --overlay page-backdrop`.
`series.pending.json` pins the hash of `page-backdrop.patch` and of the file it
changes before and after, so a tree that differs from the pinned engine is
rejected instead of patched with fuzz.

Files changed:

- `chrome/browser/ui/views/frame/contents_web_view.cc`
