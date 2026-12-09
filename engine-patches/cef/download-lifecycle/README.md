# Downloads after the source tab closes

Keeps reporting a download's state to Crack after the browser that started it
closes. CEF's download handler stops receiving updates at that point; this
layer forwards the existing download observer's item state, and cancel, pause
and resume keep working by item ID.

Layer 6 of the combined engine, applied after `site-permissions` by
`scripts/engine/cef-combined-engine.py` through
`scripts/engine/cef-download-lifecycle.py`. `series.pending.json` pins the
hash of `detached-download-observer.patch` and of every file it changes before
and after, so a tree that differs from the pinned engine is rejected instead
of patched with fuzz.

Files changed:

- `cef/libcef/browser/download_manager_delegate_impl.cc`
- `cef/libcef/browser/download_manager_delegate_impl.h`
- `cef/libcef/browser/CrackDetachedDownloadsABI.h`
