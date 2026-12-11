# Third-party licenses

Crack itself is released under the MIT License in [`../LICENSE`](../LICENSE).
This folder holds the licenses of the third-party software and data that Crack
uses. [`manifest.json`](manifest.json) lists every component; the build copies
this folder into `Crack.app/Contents/Resources/LICENSES`, and **Crack ▸ About
Crack** shows the same list.

| Component | License | Used for | File |
|---|---|---|---|
| [Chromium](https://www.chromium.org) | BSD-3-Clause | Web engine; the patches in `engine-patches/` apply to Chromium and CEF sources | [Chromium-BSD-3-Clause.txt](Chromium-BSD-3-Clause.txt) |
| Chromium third-party components | Various | Components bundled inside the Chromium engine | `Chromium-CREDITS.html`, copied from the CEF distribution at build time |
| [Chromium Embedded Framework](https://bitbucket.org/chromiumembedded/cef) | BSD-3-Clause | Embedding layer between Crack and Chromium | [CEF-BSD-3-Clause.txt](CEF-BSD-3-Clause.txt) |
| [lottie-ios](https://github.com/airbnb/lottie-ios) | Apache-2.0 | Interpolation math adapted in `Sources/Crack/UI/Library/ManageSpaces/ManagedSpaceRailGlyph.swift` | [lottie-ios-Apache-2.0.txt](lottie-ios-Apache-2.0.txt) |
| [Public Suffix List](https://publicsuffix.org) | MPL-2.0 | `resources/link-navigation/public_suffix_list.dat` | [PublicSuffixList-MPL-2.0.txt](PublicSuffixList-MPL-2.0.txt) |
| [Inconsolata](https://github.com/cyrealtype/Inconsolata) | OFL-1.1 | `resources/CrackAssets/Fonts/Inconsolata-Medium.ttf` | [Inconsolata-OFL-1.1.txt](Inconsolata-OFL-1.1.txt) |
| [Ionicons](https://github.com/ionic-team/ionicons) | MIT | `resources/CrackAssets/Fonts/ionicons.ttf`, a Fontello build of Ionicons glyphs | [Ionicons-MIT.txt](Ionicons-MIT.txt) |
| [gemoji](https://github.com/github/gemoji) | MIT | `resources/CrackAssets/emojis.json`, emoji data in gemoji's format | [gemoji-MIT.txt](gemoji-MIT.txt) |
| [Simple Icons](https://simpleicons.org) | CC0-1.0 | Ko-fi and GitHub Sponsors icons in `tour/media/support-kofi.svg` and `tour/media/support-github.svg` | [SimpleIcons-CC0-1.0.txt](SimpleIcons-CC0-1.0.txt) |
