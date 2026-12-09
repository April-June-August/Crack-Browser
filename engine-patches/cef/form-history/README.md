# No single-field form history

Stops the engine from suggesting or recording single-field form history.
Address and payment autofill use their own services and are unaffected.
Crack's packaging rejects an engine that can still record form history; the
base engine build applies this layer too.

Layer 10 of the combined engine, applied after `pane-host` by
`scripts/engine/cef-combined-engine.py` through
`scripts/engine/cef-download-abort.py --overlay form-history`.
`series.pending.json` pins the hash of `disable-form-history.patch` and of
every file it changes before and after, so a tree that differs from the pinned
engine is rejected instead of patched with fuzz.

Files changed:

- `chrome/browser/autofill/autocomplete_history_manager_factory.cc`
- `components/autofill/core/browser/webdata/autocomplete/autocomplete_table.cc`
