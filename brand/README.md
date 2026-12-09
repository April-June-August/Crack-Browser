# Crack woodpecker

[AppIcon.icon](AppIcon.icon) is the editable source of the browser icon. Open it in Icon Composer to edit the plumage, grip and branch or preview the macOS appearances. [AppIcon.png](AppIcon.png) shows the full-color icon used in the project README.

Release and development builds ship the compiled `resources/Assets.car` and `resources/AppIcon.icns`. The catalog supplies the layered icon for system appearances, including Clear and Tinted. The ICNS supplies the fallback for earlier macOS releases. Both app bundles declare `AppIcon` as their icon name and icon file.

Onboarding and native dialogs use the foreground artwork in `resources/brand/`. It has a transparent background so each view supplies its own backdrop.

## Updating the artwork

Save the document in Icon Composer. On a Mac with Xcode 27 and ImageMagick, regenerate the catalog, fallback, README image and borderless marks together.

```sh
scripts/with-local-env.sh python3 scripts/release/export-brand.py
```

Keep the exported files with the source change. Normal builds use these exports with the existing build toolchain.
