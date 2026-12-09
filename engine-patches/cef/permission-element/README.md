# Operating system step of the permission element flow

Lets a page's permission element, such as `<usermedia>` or `<geolocation>`,
finish once the site permission is granted. Chromium takes such an element's
request through several steps; when the site is allowed but macOS has not
decided yet, the next step asks the operating system. CEF showed the client's
prompt again at that step, and the second answer decided requests that were
already decided, which ended the browser process. With this layer that step
asks macOS without a screen, as Chrome's own prompt does, and the flow goes on
once macOS has answered. The steps that only point to system settings or to a
policy end the request as dismissed.

Layer 18 of the combined engine, applied after `page-backdrop` by
`scripts/engine/cef-combined-engine.py` through
`scripts/engine/cef-download-abort.py --overlay permission-element`. It changes
a file the `site-permissions` layer changed before; `verify-source` accepts the
result only when this layer's recorded input is that layer's final state.
`series.pending.json` pins the hash of `permission-element.patch` and of the
file it changes before and after, so a tree that differs from the pinned engine
is rejected instead of patched with fuzz.

Files changed:

- `cef/libcef/browser/permission_prompt.cc`
