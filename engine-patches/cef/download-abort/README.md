# Downloads survive closing their tab

Keeps a download running when its source tab closes. CEF aborted every
in-flight request of a destroyed browser, including a navigation Chromium had
already handed to the download manager, so the download was recorded as
cancelled. This layer records such requests and skips them when only the
browser is destroyed.

Layer 7 of the combined engine, applied after `download-lifecycle` by
`scripts/engine/cef-combined-engine.py` through
`scripts/engine/cef-download-abort.py`. `series.pending.json` pins the hash of
`download-abort.patch` and of every file it changes before and after, so a
tree that differs from the pinned engine is rejected instead of patched with
fuzz.

Files changed:

- `cef/libcef/browser/net_service/resource_request_handler_wrapper.cc`
- `content/browser/BUILD.gn`
- `content/browser/download/crack_download_requests.cc`
- `content/browser/renderer_host/navigation_request.cc`
- `content/public/browser/BUILD.gn`
- `content/public/browser/crack_download_requests.h`
