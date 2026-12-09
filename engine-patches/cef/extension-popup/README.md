# Extension popups, actions and shortcuts

Hands an extension popup's page to Crack, which shows it in a window of its
own instead of Chrome's bubble, resizes that window with the popup and closes
it with the popup. It also publishes toolbar action state (title, badge and
icon) and runs extension keyboard shortcuts in the engine after the page and
the main menu.

Layer 13 of the combined engine, applied after `uninstall-source` by
`scripts/engine/cef-combined-engine.py` through
`scripts/engine/cef-download-abort.py --overlay extension-popup`.
`series.pending.json` pins the hash of `extension-popup.patch` and of every
file it changes before and after, so a tree that differs from the pinned
engine is rejected instead of patched with fuzz.

Files changed:

- `cef/libcef/browser/browser_info_manager.cc`
- `cef/libcef/browser/chrome/chrome_content_browser_client_cef_mac.mm`
- `cef/libcef/browser/chrome/crack_extension_popup_mac.mm`
- `chrome/browser/ui/views/extensions/extension_action_delegate_desktop.cc`
- `chrome/browser/ui/views/extensions/extension_keybinding_registry_views.cc`
- `chrome/browser/ui/views/extensions/extension_popup.cc`
- `extensions/browser/extension_action.cc`
- `extensions/browser/icon_util.cc`
