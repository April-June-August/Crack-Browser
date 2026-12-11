# Engine patches

Crack runs on CEF built from source with these patches.
`scripts/engine/build-cef.sh` applies them; nothing here needs to be applied
by hand.

| Path | Applied to | Contents |
|---|---|---|
| `chromium/` | Base and combined engine | Small Chromium fixes: CORS origin header for extensions, extension install completion without an active tab, extensions in CEF windows |
| `cef-native-edit/` | Base and combined engine | Native text editing bridge over a private protocol |
| `cef/*.patch` | Base and combined engine | The base series listed in `cef/media-series.json` ([details](cef/README.md)) |
| `cef/<layer>/` | Combined engine | The layers below, stacked in this order |

| # | Layer | Purpose |
|---|---|---|
| 1 | [`dialogs`](cef/dialogs/README.md) | Native dialogs |
| 2 | [`dialog-save-models`](cef/dialog-save-models/README.md) | Native save prompts |
| 3 | [`auth-metadata`](cef/auth-metadata/README.md) | HTTP authentication origin metadata |
| 4 | [`dialog-final-gaps`](cef/dialog-final-gaps/README.md) | Remaining dialog entry points |
| 5 | [`site-permissions`](cef/site-permissions/README.md) | Native site permission prompts |
| 6 | [`download-lifecycle`](cef/download-lifecycle/README.md) | Downloads after the source tab closes |
| 7 | [`download-abort`](cef/download-abort/README.md) | Downloads survive closing their tab |
| 8 | [`download-temporary`](cef/download-temporary/README.md) | Temporary and transient downloads |
| 9 | [`pane-host`](cef/pane-host/README.md) | Pages hosted in the embedder window |
| 10 | [`form-history`](cef/form-history/README.md) | No single-field form history |
| 11 | [`effects`](cef/effects/README.md) | Per-site effects for Boosts |
| 12 | [`uninstall-source`](cef/uninstall-source/README.md) | Extension uninstall confirmation |
| 13 | [`extension-popup`](cef/extension-popup/README.md) | Extension popups, actions and shortcuts |
| 14 | [`web-fullscreen`](cef/web-fullscreen/README.md) | Page fullscreen in the embedder window |
| 15 | [`key-event-ack`](cef/key-event-ack/README.md) | Keys the page consumed |
| 16 | [`native-edit-state`](cef/native-edit-state/README.md) | Undo and Redo state of the focused frame |
| 17 | [`page-backdrop`](cef/page-backdrop/README.md) | Opaque page backdrop |
| 18 | [`permission-element`](cef/permission-element/README.md) | Operating system step of the permission element flow |
| 19 | [`media-capture`](cef/media-capture/README.md) | Camera and microphone use reported to the client |
| 20 | [`external-protocol-launch`](cef/external-protocol-launch/README.md) | Links to other applications opened as new contents |
| 21 | [`pip-size-limits`](cef/pip-size-limits/README.md) | Picture in Picture size limits left to the embedder |
| 22 | [`pip-host`](cef/pip-host/README.md) | Picture in Picture video in the embedder's window |
| 23 | [`open-url-request`](cef/open-url-request/README.md) | New contents opened with their request body |
| 24 | [`web-accessibility`](cef/web-accessibility/README.md) | Accessibility for the web contents of the whole process |
| 25 | [`shutdown-confirmation`](cef/shutdown-confirmation/README.md) | Asking pages before the application quits |

`scripts/engine/cef-engine.py key` hashes every base patch and
`cef/media-series.json` into the patch key that the built engine records;
`scripts/build.sh` refuses an engine whose key or layer hashes do not match
this checkout. After changing a patch, update the hashes in its manifest and
rebuild the engines.
