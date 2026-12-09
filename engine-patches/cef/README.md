# CEF patches

The `crack-native-*.patch` files form the base series, listed in order in
`media-series.json` with the pinned CEF and Chromium commits and the root each
patch applies to. `scripts/engine/build-cef.sh` applies them after the patches
in `../chromium/` and `../cef-native-edit/`. Most of them extend a private,
in-process protocol between Crack and the engine; none changes CEF's public C
or C++ API.

| Patch | Purpose |
|---|---|
| `crack-native-media.patch` | Media session state and actions for Crack's media controls |
| `crack-native-pip-controls.patch` | Picture-in-Picture controls |
| `crack-native-dom-volume.patch` | Page media element volume reported to the browser process |
| `crack-native-pip-permission-features.patch` | Picture-in-Picture permission and feature state |
| `crack-native-pip-source-geometry.patch` | Geometry of the video a Picture-in-Picture window comes from |
| `crack-native-volume-observer-order.patch` | Volume change notification order |
| `crack-native-pip-final-features.patch` | Remaining Picture-in-Picture window features |
| `crack-native-pip-visual-host.patch` | Picture-in-Picture window hosted by Crack |
| `crack-native-site-data.patch` | Clearing the current site's data for developer reload |
| `crack-native-private-transport.patch` | Private native requests without attaching a DevTools agent |
| `crack-native-viewport-snapshot.patch` | Viewport snapshots for previews |
| `crack-native-transient-protocol.patch` | End of one-shot protocol clients |
| `crack-native-web-contents-clone.patch` | Duplicating a tab with its history into a new browser |

Each folder here is one layer of the combined engine; see [the
overview](../README.md) for the order.
