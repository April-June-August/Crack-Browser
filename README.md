<p align="center"><img src="brand/AppIcon.png" width="128" alt="Crack icon"></p>

# Crack

Crack is a macOS web browser that follows the design of Arc: a sidebar of
Spaces with pinned and Today tabs, Favorites, folders, Peek, Split View,
Little Crack windows, the command bar, Boosts, Air Traffic Control and import
from Arc. It is written in Swift and AppKit/SwiftUI on top of a patched build
of the Chromium Embedded Framework (CEF). The [feature tour](tour/README.md)
shows it in screenshots.

Based on [Cra](https://github.com/VictorKildahl/cra) by Victor Kildahl.

> **Disclaimer.** Crack is an independent project. It is not affiliated with,
> endorsed by or sponsored by The Browser Company or Arc. "Arc" is a trademark
> of its owner and is used here only to describe the behavior Crack follows.

There are two ways to get Crack: download a build from the
[releases](https://github.com/April-June-August/Crack-Browser/releases), or
build the app yourself on top of the prebuilt browser engine, which takes a few
minutes. Building the engine from source is optional.

## Install

Download `Crack-<version>-macos-arm64.zip` from the
[latest release](https://github.com/April-June-August/Crack-Browser/releases/latest).
Crack needs a Mac with Apple silicon and macOS 14 or later.

1. Optionally check the download against `SHA256SUMS.txt` from the same release:

   ```bash
   cd ~/Downloads && shasum -a 256 -c SHA256SUMS.txt --ignore-missing
   ```

2. Open the zip and move `Crack.app` to `/Applications`.
3. Crack is not signed with an Apple Developer ID or notarized, so macOS
   blocks the first launch. Remove the quarantine flag that the download added:

   ```bash
   /usr/bin/xattr -d com.apple.quarantine /Applications/Crack.app
   ```

   Then open Crack normally. Only do this for a copy you downloaded from this
   repository's releases. Alternatively, open Crack once, then choose
   **System Settings > Privacy & Security > Open Anyway**.

Crack does not update itself. To update, download the new release and replace
the app; your data in `~/Library/Application Support/Crack` is kept.

If you would like a signed and notarized version that opens without these
steps, you can support the project on Ko-fi:

[![Support Crack on Ko-fi](https://ko-fi.com/img/githubbutton_sm.svg)](https://ko-fi.com/mayjunejuly)

## Building

Requirements: a Mac with Apple silicon, macOS 14 or later, full Xcode (not
only the Command Line Tools), Python 3, CMake and git, and about 2 GB of free
disk space.

```bash
scripts/build.sh
```

On the first run this downloads the prebuilt browser engine from the engine
release named in `scripts/engine/prebuilt-engine.json` (about 285 MB). Every
file is checked against the SHA-256 hashes pinned in that file, and the engine
against the patches in `engine-patches/`, before only the Swift app is built.
The app is written to `build/Crack.app`, ad-hoc signed. `scripts/run.sh` builds
if needed and launches it.

The engine is CEF 156.0.34 (Chromium 156.0.8078.129) with the patches in
`engine-patches/` and Chromium's proprietary codecs (H.264, AAC). A prebuilt
engine only matches the engine patches it was built from: if a commit changes
`engine-patches/` before a new engine release is pinned, the build stops and
says so. Build a commit whose pin matches, or build the engine yourself.

### Building the engine yourself

You do not need to build the engine to build Crack. To reproduce it from
source, both engine builds are made by `scripts/engine/build-cef.sh` from the
pinned CEF and Chromium revisions; nothing comes from a stock CEF
distribution, which lacks Crack's engine patches and the H.264/AAC codecs.
You need about 100 GB of free disk space for the two CEF checkouts (roughly
45 GB for the base engine and 55 GB for the combined engine), on a path
without spaces, and several hours for the first build; later runs only
rebuild what changed. The engine build installs Xcode's Metal toolchain
component when it is missing.

1. **Base engine.** Checks out the pinned revisions, applies the base patches
   in `engine-patches/` and builds the CEF distribution. It records the result
   in `.local/cef/`.

   ```bash
   scripts/engine/build-cef.sh
   ```

   The checkout goes to `~/cef-build.noindex` unless `CEF_BUILD_DIR` names
   another directory. `CEF_BUILD_JOBS` sets the number of parallel compile
   jobs (default 4); raise it on a Mac with more memory.

2. **Install the base engine** into `vendor/cef` and build its C++ wrapper.

   ```bash
   scripts/engine/fetch-cef.sh
   ```

3. **Combined engine.** In a second checkout, stacks every engine layer in
   `engine-patches/cef/` on the base series and builds the framework Crack
   ships.

   ```bash
   CRACK_BUILD_COMBINED_ENGINE=1 CEF_BUILD_DIR="$HOME/cef-combined.noindex" scripts/engine/build-cef.sh
   ```

   When it finishes, the output ends with a line
   `CRACK_COMBINED_FRAMEWORK=<path>`. Select that framework:

   ```bash
   printf '%s\n' "<path>" > .local/cef/combined-framework.path
   ```

4. **Build Crack** with `scripts/build.sh`, which then uses your engine
   instead of the download. It checks that the selected engine matches the
   patches in this checkout and stops if it does not; after changing any file
   in `engine-patches/`, rebuild the engines.

## Other scripts

| Script | Purpose |
|---|---|
| `scripts/run.sh` | Build if needed and launch `build/Crack.app` (`--rebuild` forces a build) |
| `scripts/dev.sh` | Debug build as a separate `CrackDev.app`, relaunched on every save |
| `scripts/install.sh` | Copy a built `Crack.app` to `/Applications` |
| `scripts/with-local-env.sh` | Run a command with the build environment of `scripts/local-env.sh` |
| `scripts/engine/fetch-prebuilt-engine.sh` | Download, verify and select the pinned prebuilt engine (run by `scripts/build.sh` when needed) |
| `scripts/release/package-app.sh` | Package a built `Crack.app` as a release zip with `SHA256SUMS.txt` |
| `scripts/engine/package-engine-release.sh` | Package the local engines as an engine release and update the pin (maintainers) |
| `scripts/engine/update-cef.sh` | Build and install the base engine for another CEF version, once the patches are ported to it |

`scripts/local-env.sh` keeps build caches inside the checkout. Machine-specific
additions, such as extra tool paths, can go in `scripts/local-env.private.sh`,
which it sources when present and which git ignores.

## Repository layout

| Path | Contents |
|---|---|
| `Sources/Crack` | The browser app |
| `Sources/CrackCEF` | Objective-C++ bridge between Swift and CEF |
| `Sources/CrackHelper` | CEF subprocess executable |
| `engine-patches/` | Patches to Chromium and CEF, applied by the engine build ([overview](engine-patches/README.md)) |
| `resources/` | Bundle resources, entitlements and scripting definitions |
| `brand/` | Editable app icon source |
| `LICENSES/` | Third-party licenses, also shown in About Crack |

## Notes

The engine is built with Chromium's proprietary codecs (H.264, AAC). Check the
codec licensing that applies to you before distributing a build.

## License

Crack is released under the [MIT License](LICENSE). Third-party components and
their licenses are listed in [`LICENSES/`](LICENSES/README.md).
