# Per-site effects for Boosts

Gives the embedder one private call that puts a per-host plan on that host's
pages: user style sheets, a user script, a color mapping, a preferred color
scheme and a page zoom. Crack uses it for Boosts. No public CEF API changes.

Layer 11 of the combined engine, applied after `form-history` by
`scripts/engine/cef-combined-engine.py` through
`scripts/engine/cef-download-abort.py --overlay effects`.
`series.pending.json` pins the hash of `effects.patch` and of every file it
changes before and after, so a tree that differs from the pinned engine is
rejected instead of patched with fuzz.

Files changed:

- `cc/paint/color_filter.cc`
- `cc/paint/color_filter.h`
- `cef/libcef/browser/browser_manager.cc`
- `cef/libcef/browser/crack_effects_host.cc`
- `cef/libcef/common/mojom/cef.mojom`
- `cef/libcef/renderer/blink_glue.cc`
- `cef/libcef/renderer/blink_glue.h`
- `cef/libcef/renderer/chrome/chrome_content_renderer_client_cef.cc`
- `cef/libcef/renderer/chrome/chrome_content_renderer_client_cef.h`
- `cef/libcef/renderer/crack_effects_agent.cc`
- `cef/libcef/renderer/render_manager.cc`
- `cef/libcef/renderer/render_manager.h`
- `chrome/common/chrome_isolated_world_ids.h`
- `third_party/blink/renderer/core/css/style_engine.cc`
- `third_party/blink/renderer/core/frame/local_frame_view.cc`
- `third_party/blink/renderer/core/page/crack_page_effects.h`
- `third_party/blink/renderer/platform/graphics/gradient.cc`
- `third_party/blink/renderer/platform/graphics/gradient.h`
- `third_party/blink/renderer/platform/graphics/graphics_context.cc`
- `third_party/blink/renderer/platform/graphics/graphics_context.h`
