# Pages hosted in the embedder window

Hosts the native page view of each Chrome-style tab in Crack's own window
instead of its unshown Chrome window, with focus moved by
`makeFirstResponder`. Crack requires this transport at startup.

Layer 9 of the combined engine, applied after `download-temporary` by
`scripts/engine/cef-combined-engine.py` through
`scripts/engine/cef-download-abort.py --overlay pane-host`.
`series.pending.json` pins the hash of `pane-host.patch` and of every file it
changes before and after, so a tree that differs from the pinned engine is
rejected instead of patched with fuzz.

Files changed:

- `cef/libcef/browser/chrome/chrome_web_contents_view_delegate_cef_mac.mm`
- `cef/libcef/browser/chrome/crack_pane_host_mac.mm`
- `chrome/browser/renderer_host/chrome_render_widget_host_view_mac_delegate.mm`
- `chrome/browser/ui/cocoa/renderer_context_menu/render_view_context_menu_mac_cocoa.mm`
- `chrome/browser/ui/views/external_protocol_dialog.cc`
- `chrome/browser/ui/web_modal/browser_window_modal_dialog_delegate.cc`
- `chrome/browser/webauthn/chrome_authenticator_request_delegate.cc`
- `components/remote_cocoa/app_shim/native_widget_ns_window_bridge.h`
- `components/remote_cocoa/app_shim/native_widget_ns_window_bridge.mm`
- `components/web_modal/web_contents_modal_dialog_manager.cc`
- `components/web_modal/web_contents_modal_dialog_manager.h`
- `content/app_shim_remote_cocoa/render_widget_host_ns_view_bridge.h`
- `content/app_shim_remote_cocoa/render_widget_host_ns_view_bridge.mm`
- `content/browser/renderer_host/render_widget_host_view_mac.mm`
- `ui/accelerated_widget_mac/display_ca_layer_tree.mm`
- `ui/views/controls/menu/menu_controller_cocoa_delegate_params.cc`
- `ui/views/controls/webview/webview.cc`
- `ui/views/controls/webview/webview.h`
