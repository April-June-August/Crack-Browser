# New contents opened with their request body

Lets the embedder open a page's request for new contents together with its
body. When a page opens a request that carries a body in a new tab or window,
such as Search Google for Image, which posts the image thumbnail as multipart
form data, or a form submitted with Command-click, CEF passes the client only
the URL, and a tab opened from that URL loads it with a plain GET. With this
layer the client can take the whole request inside
`CefRequestHandler::OnOpenURLFromTab` through
`cef_crack_open_url_request_take_v1`, place the new contents itself and load
the request into one of its own browsers through
`cef_crack_open_url_request_load_v1`, the way Chromium's `Navigate()` loads a
new tab: an HTTP POST with the body and the request's extra headers, such as
its `Content-Type`. Loading refuses a browser of another profile than the
requesting page's. `cef_crack_open_url_request_discard_v1` drops a request the
client does not open. Requests without a body are not taken. Search Google
for Image then opens the results in a new foreground tab, as it does in Arc.

Layer 23 of the combined engine, applied after `pip-host` by
`scripts/engine/cef-combined-engine.py` through
`scripts/engine/cef-download-abort.py --overlay open-url-request`.
`series.pending.json` pins the hash of `open-url-request.patch` and of the
file it changes before and after, so a tree that differs from the pinned
engine is rejected instead of patched with fuzz.

Files changed:

- `cef/libcef/browser/chrome/chrome_browser_web_contents_delegate.cc`
