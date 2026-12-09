# Links to other applications opened as new contents

Lets the embedder hand a page's request for new contents to another
application without creating them. When a page opens a URL that another
application handles, such as a video player's link, in a popup or a new tab,
Crack makes no tab for it, as Arc makes none; the page that asked starts the
launch instead. The export `cef_crack_external_protocol_launch_v1` starts
Chromium's external protocol launch for that page, so blocked schemes, the
per-origin decisions the user stored, the limit of one launch per user
activation and the prompt apply as they do for a link in the page itself.

Layer 20 of the combined engine, applied after `media-capture` by
`scripts/engine/cef-combined-engine.py` through
`scripts/engine/cef-download-abort.py --overlay external-protocol-launch`.
`series.pending.json` pins the hash of `external-protocol-launch.patch` and of
the file it changes before and after, so a tree that differs from the pinned
engine is rejected instead of patched with fuzz.

Files changed:

- `cef/libcef/browser/chrome/chrome_content_browser_client_cef.cc`
