# Native site permission prompts

Lets Crack show Chromium's site permission prompts, including protocol handler
requests, in its own UI and resolve them as allowed, denied or dismissed,
through a private API. The public CEF callback and wrapper ABI is unchanged.

Layer 5 of the combined engine, applied after `dialog-final-gaps` by
`scripts/engine/cef-combined-engine.py` through
`scripts/engine/cef-site-permissions.py`. `manifest.json` pins the hash of
`site-permissions.patch` and of every file it changes before and after, so a
tree that differs from the pinned engine is rejected instead of patched with
fuzz.

Files changed:

- `cef/libcef/browser/permission_prompt.cc`
- `components/custom_handlers/register_protocol_handler_permission_request.h`
