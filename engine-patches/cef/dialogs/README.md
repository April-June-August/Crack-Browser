# Native dialogs

Routes Chromium's dialogs, bubbles and prompts to Crack's own native dialogs
instead of Chrome's Views UI. Requests and replies travel over a private
`CrackDialogs` protocol domain; a host first checks that
`CrackHistory.capabilities.nativeDialogs` is 1. Unknown methods in the domain
never reach a debugging agent.

Layer 1 of the combined engine, applied first, on the base series by
`scripts/engine/cef-combined-engine.py` through
`scripts/engine/cef-dialogs.py`. `series.pending.json` pins the hash of
`crack-native-dialogs.patch` and of every file it changes before and after, so
a tree that differs from the pinned engine is rejected instead of patched with
fuzz.

Files changed:

- `cef/BUILD.gn`
- `cef/libcef/browser/devtools/devtools_controller.cc`
- `chrome/browser/devtools/BUILD.gn`
- `chrome/browser/devtools/devtools_ui_bindings.cc`
- `chrome/browser/devtools/devtools_ui_bindings.h`
- `chrome/browser/ui/BUILD.gn`
- `chrome/browser/ui/crack_native_dialog_bridge.cc`
- `chrome/browser/ui/crack_native_dialog_bridge.h`
- `chrome/browser/ui/extensions/BUILD.gn`
- `chrome/browser/ui/extensions/extension_install_blocked_dialog.cc`
- `chrome/browser/ui/extensions/extension_install_friction_dialog.cc`
- `chrome/browser/ui/extensions/extension_install_ui_desktop.cc`
- `chrome/browser/ui/extensions/extension_uninstall_dialog_impl.cc`
- `chrome/browser/ui/extensions/settings_overridden_dialog.cc`
- `chrome/browser/ui/sad_tab_controller.cc`
- `chrome/browser/ui/sharing_hub/BUILD.gn`
- `chrome/browser/ui/sharing_hub/sharing_hub_bubble_controller_desktop_impl.cc`
- `chrome/browser/ui/views/BUILD.gn`
- `chrome/browser/ui/views/apps/app_info_dialog/BUILD.gn`
- `chrome/browser/ui/views/apps/app_info_dialog/app_info_dialog_container.cc`
- `chrome/browser/ui/views/autofill/BUILD.gn`
- `chrome/browser/ui/views/autofill/autofill_field_promo_view_impl.cc`
- `chrome/browser/ui/views/autofill/payments/BUILD.gn`
- `chrome/browser/ui/views/autofill/payments/autofill_error_dialog_view_native_views.cc`
- `chrome/browser/ui/views/autofill/payments/card_unmask_prompt_views.cc`
- `chrome/browser/ui/views/bookmarks/BUILD.gn`
- `chrome/browser/ui/views/bookmarks/bookmark_account_storage_move_dialog.cc`
- `chrome/browser/ui/views/browser_dialogs_views.cc`
- `chrome/browser/ui/views/chrome_web_dialog_view.cc`
- `chrome/browser/ui/views/compose/BUILD.gn`
- `chrome/browser/ui/views/compose/chrome_compose_dialog_controller.cc`
- `chrome/browser/ui/views/confirm_bubble_views.cc`
- `chrome/browser/ui/views/extensions/BUILD.gn`
- `chrome/browser/ui/views/extensions/extension_install_dialog_view.cc`
- `chrome/browser/ui/views/frame/browser_view.cc`
- `chrome/browser/ui/views/global_error_bubble_view.cc`
- `chrome/browser/ui/views/media_router/BUILD.gn`
- `chrome/browser/ui/views/media_router/presentation_receiver_window_factory.cc`
- `chrome/browser/ui/views/message_box_dialog.cc`
- `chrome/browser/ui/views/page_info/BUILD.gn`
- `chrome/browser/ui/views/page_info/suspicious_site_bubble_view.cc`
- `chrome/browser/ui/views/passwords/BUILD.gn`
- `chrome/browser/ui/views/passwords/account_chooser_dialog_view.cc`
- `chrome/browser/ui/views/passwords/auto_signin_first_run_dialog_view.cc`
- `chrome/browser/ui/views/passwords/credential_leak_dialog_view.cc`
- `chrome/browser/ui/views/passwords/password_cross_domain_confirmation_popup_view_views.cc`
- `chrome/browser/ui/views/policy/BUILD.gn`
- `chrome/browser/ui/views/policy/idle_dialog_view.cc`
- `chrome/browser/ui/views/profiles/BUILD.gn`
- `chrome/browser/ui/views/profiles/profile_picker_view.cc`
- `chrome/browser/ui/views/profiles/signin_view_controller_delegate_views.cc`
- `chrome/browser/ui/views/safe_browsing/BUILD.gn`
- `chrome/browser/ui/views/safe_browsing/tailored_security_unconsented_modal.cc`
- `chrome/browser/ui/views/web_apps/BUILD.gn`
- `chrome/browser/ui/views/web_apps/file_handler_launch_dialog_view.cc`
- `chrome/browser/ui/views/web_apps/protocol_handler_launch_dialog_view.cc`
- `chrome/browser/ui/window_name_prompt/BUILD.gn`
- `chrome/browser/ui/window_name_prompt/window_name_prompt.cc`
