# Native save prompts

Adds the password-save prompt and the local card and address save prompts to
the native dialog transport of the `dialogs` layer.

Layer 2 of the combined engine, applied after `dialogs` by
`scripts/engine/cef-combined-engine.py` through
`scripts/engine/cef-dialog-save-models.py`. `series.pending.json` pins the
hash of `crack-native-save-models.patch` and of every file it changes before
and after, so a tree that differs from the pinned engine is rejected instead
of patched with fuzz.

Files changed:

- `cef/libcef/browser/devtools/devtools_controller.cc`
- `chrome/browser/ui/BUILD.gn`
- `chrome/browser/ui/autofill/BUILD.gn`
- `chrome/browser/ui/autofill/chrome_autofill_client.cc`
- `chrome/browser/ui/autofill/chrome_autofill_client.h`
- `chrome/browser/ui/autofill/payments/BUILD.gn`
- `chrome/browser/ui/autofill/payments/chrome_payments_autofill_client.cc`
- `chrome/browser/ui/autofill/payments/chrome_payments_autofill_client.h`
- `chrome/browser/ui/crack_native_dialog_bridge.cc`
- `chrome/browser/ui/crack_native_dialog_bridge.h`
- `chrome/browser/ui/crack_native_dialog_owner.cc`
- `chrome/browser/ui/crack_native_dialog_owner.h`
- `chrome/browser/ui/passwords/BUILD.gn`
- `chrome/browser/ui/passwords/manage_passwords_ui_controller.cc`
- `chrome/browser/ui/passwords/manage_passwords_ui_controller.h`
- `components/autofill/core/browser/payments/credit_card_save_manager.cc`
- `components/autofill/core/browser/payments/credit_card_save_manager.h`
