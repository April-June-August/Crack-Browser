# Asking pages before the application quits

Lets the embedder ask every page whether the application may quit, and keep
all of them open until each one has answered. Chrome asks in
`BrowserCloseManager`, which then closes the windows and ends the process
itself; with CEF the embedder owns the quit, and public CEF has no way to ask
first: a page that agrees to `CloseBrowser(false)` is closed at once, so a
later refusal would leave the application running with some tabs already
gone.

`cef_crack_shutdown_confirmation_start_v1` runs
`UnloadController::RunBeforeUnloadForShutdown` for every browser in creation
order, one browser and one page at a time. A page that agrees is not unloaded
or closed: it waits until every other page has answered. One refusal
withdraws the question from all of them and nothing has changed. The call
returns 2 when no page has to be asked and -1 when one refused at once;
otherwise it returns 1 and its callback runs once on the UI thread with the
answer. After an agreement the client closes each browser with
`cef_crack_shutdown_confirmation_close_browser_v1`, which runs the page's
unload handlers without asking again, or withdraws the agreement with
`cef_crack_shutdown_confirmation_cancel_v1`. Crack uses it to quit the way Arc
does: one beforeunload dialog at a time, and a page that says stay keeps every
window open.

Layer 25 of the combined engine, applied after `web-accessibility` by
`scripts/engine/cef-combined-engine.py` through
`scripts/engine/cef-download-abort.py --overlay shutdown-confirmation`.
`series.pending.json` pins the hash of `shutdown-confirmation.patch` and of
the file it changes before and after, so a tree that differs from the pinned
engine is rejected instead of patched with fuzz.

Files changed:

- `cef/libcef/browser/chrome/chrome_browser_delegate.cc`
