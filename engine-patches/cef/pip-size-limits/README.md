# Picture in Picture size limits left to the embedder

Leaves the size limits of a Picture in Picture window that the embedder lays
out to the embedder. Chromium's Picture in Picture window has a minimum size of
284x160 and a maximum of 80% of the work area, and on macOS the native widget
applies both to every bounds request while keeping the top-left corner.
Crack's own limits follow Arc's (224x126 for a 16:9 video) and allow taller
portrait windows, so a size outside Chromium's limits left the video window at
another size than Crack's panel, with the video drawn lower than the controls
or cut off at the top. While Crack's visual layout lease is active,
`GetMinimumSize()` and `GetMaximumSize()` return an empty size, which the
native widget reads as no limit; without a lease the window keeps Chromium's
limits.

Layer 21 of the combined engine, applied after `external-protocol-launch` by
`scripts/engine/cef-combined-engine.py` through
`scripts/engine/cef-download-abort.py --overlay pip-size-limits`. The base
series already patches the same file (`crack-native-pip-visual-host.patch`),
and this layer starts from that result. `series.pending.json` pins the hash of
`pip-size-limits.patch` and of the file it changes before and after, so a tree
that differs from the pinned engine is rejected instead of patched with fuzz.

Files changed:

- `chrome/browser/ui/views/overlay/video_overlay_window_views.cc`
