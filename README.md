<p align="center"><img src="brand/AppIcon.png" width="128" alt="Crack icon"></p>

<h1 align="center">Crack</h1>

<p align="center">
  A native macOS browser shaped after Arc. A sidebar instead of a tab strip,<br>
  Spaces, folders, Split View, Boosts, and a keyboard for everything.
</p>

<p align="center">
  <a href="#sidebar">Sidebar</a> ·
  <a href="#folders">Folders</a> ·
  <a href="#split-view">Split View</a> ·
  <a href="#library">Library</a> ·
  <a href="#archive">Archive</a> ·
  <a href="#boosts">Boosts</a> ·
  <a href="#developer-mode">Developer Mode</a> ·
  <a href="#shortcuts">Shortcuts</a> ·
  <a href="#more">More</a> ·
  <a href="#about">About</a> ·
  <a href="#privacy">Privacy</a> ·
  <a href="#install">Install</a> ·
  <a href="#building">Building</a>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="tour/media/hero-dark.webp">
    <img src="tour/media/hero.webp" alt="Crack with the Studio Space open: Favorites at the top of the sidebar, pinned tabs and an Inspiration folder, Today tabs with a split pair below, and an article in the page area">
  </picture>
</p>

---

## Sidebar

Everything lives in one column on the left. **Favorites** sit at the top and are
shared by every Space that uses the same Profile. Below them, each **Space** keeps
its own pinned tabs, folders and Today tabs, with its own colours. The video shows
switching between the Studio, Research and Weekend Spaces from the icons at the
bottom of the sidebar and with Control-1, then hiding the sidebar with Command-S
and bringing it back as a floating panel from the window edge.

<!-- demo: sidebar -->
https://github.com/user-attachments/assets/386b0aa8-75c8-415e-9091-9e11ca588904

- Switch Spaces from the icons at the bottom of the sidebar, or jump with
  <kbd>⌃</kbd> <kbd>1</kbd> … <kbd>9</kbd>. <kbd>⌥</kbd> <kbd>⌘</kbd> <kbd>←</kbd> / <kbd>→</kbd> steps through them.
- <kbd>⌘</kbd> <kbd>S</kbd> hides the sidebar. Move the pointer to the window edge
  and it slides back in as a floating panel; move away and it gets out of the way.
- Pinned tabs remember their home page. Everything else you open lands in Today,
  below them.

## Folders

Drag tabs into a folder, nest folders, and collapse what you are not using. The
video shows dragging Icon Set and Grid Systems from Today into the Inspiration
folder, collapsing the folder, and opening the Q4 Launch folder.

<!-- demo: folders -->
https://github.com/user-attachments/assets/f65f16b5-1900-4ad8-b21e-1f11c9d5e5a9

- A collapsed folder still shows the tab you are on, so you never lose your place.
- Right-click a folder for **New Nested Folder…**.

## Split View

Drag a tab from the sidebar onto the page to put the two side by side. Drop
another one on the window edge for a third pane, up to four. The video shows
dragging Palette Generator from the sidebar onto the right half of the page to
split it with the article, then dragging Icon Set to the window edge for a third
pane.

<!-- demo: split -->
https://github.com/user-attachments/assets/c5e02951-ba0c-4acc-9504-27446a74388a

- The sidebar shows a split as one row, so it moves as one.
- <kbd>⌃</kbd> <kbd>⇧</kbd> <kbd>=</kbd> adds a pane, <kbd>⌃</kbd> <kbd>⇧</kbd> <kbd>-</kbd> closes the focused one.
  The View menu flips the orientation or separates a page from the split.

## Library

<kbd>⇧</kbd> <kbd>⌘</kbd> <kbd>L</kbd> opens the Library inside the window. The
page slides aside without changing its size. The video shows opening the Library
with Shift-Command-L, showing every Space side by side, then Archived Spaces,
Boosts and Archived Tabs, and closing it again.

<!-- demo: library -->
https://github.com/user-attachments/assets/d80bbf64-6ccd-4541-becb-6d8c2adb16ed

- **Spaces**: every Space side by side, with its Profile. Rearrange, edit or create one here.
- **Archived Spaces**: Spaces you put away, ready to restore with their tabs and folders.
- **Boosts**, **Archived Tabs** and **Downloads**, each searchable.

## Archive

<kbd>⌘</kbd> <kbd>W</kbd> does not throw a tab away. It archives it, and the
archive is one keystroke away. The video shows archiving the Grid Systems tab with
Command-W, opening the archive with Command-Y, searching for soup and restoring
Soup recipes for October to the Space.

<!-- demo: archive -->
https://github.com/user-attachments/assets/e9b558be-f170-4130-89eb-0a7449512938

- <kbd>⌘</kbd> <kbd>Y</kbd> opens Archived Tabs, grouped by day. Search it, then
  click a tab to bring it back to the Space it came from.
- The command bar finds archived tabs too.
- Automatic archiving is off by default. Turn it on in **Settings → Tabs**
  (*Archive tabs I haven’t used in*) and pick the interval.

## Boosts

Make any site yours. A Boost recolours the page, swaps its fonts and zaps the
parts you never want to see again, and it comes back every time you visit. The
video shows opening the Boost editor on an article, dragging the colour wheel from
warm to green to violet, switching the font to Futura, zapping a newsletter card,
and inverting the lightness for a dark page.

<!-- demo: boosts -->
https://github.com/user-attachments/assets/783d3617-c40e-4281-8f0c-7766a6ea1434

- **Colour.** Drag the wheel and the whole page follows, live. Text, borders,
  SVG and gradients change; photos and video stay as they are. One click inverts
  the lightness for a dark version of any site.
- **Type.** Pick one of twenty fonts, then cycle the text **Size** and **Case**.
- **Zap.** Click an element to hide it for good, or every element like it.

Boosts live in **Library → Boosts**. A site can keep several; one is active at a
time. Start one with **New Boost** from the command bar (type `boost`).

## Developer Mode

Developer Mode is per site. Turn it on and the page gets the full URL in a
monospaced toolbar, with the tools you reach for while building. The video shows
turning on Developer Mode from the command bar, which adds a toolbar with the full
URL and developer buttons, then docking Chrome DevTools on the right with
Option-Command-I and inspecting the headline.

<!-- demo: developer-mode -->
https://github.com/user-attachments/assets/c68f7ee6-34b0-4512-9509-2168bee4d744

- `localhost` and `*.localhost` sites start in Developer Mode.
- The toolbar has the full URL, Copy Link, Capture, Console, Network and Inspect
  Element. The sidebar marks the tab and shows its URL.
- <kbd>⌥</kbd> <kbd>⌘</kbd> <kbd>I</kbd> docks Chrome DevTools on the right of the page.
  Each tab keeps its own DevTools; drag the divider to resize.
- Turn it on with <kbd>⌃</kbd> <kbd>D</kbd>, from the command bar (type `dev mode`)
  or with **View ▸ Developer ▸ Turn on Developer Mode for this Site**.

## Shortcuts

Every action in the menus and the command bar can have a shortcut. Change them
in **Settings → Shortcuts**: search, click a shortcut and press the new keys.
<kbd>Esc</kbd> cancels, <kbd>⌫</kbd> removes, and conflicts are flagged. Each
shortcut also decides who wins when a website wants the same keys: the website,
Crack, or both. The video shows searching the shortcut list for split, recording
Control-Shift-F for Flip Split View Orientation, then pressing Command-W for
another action and seeing the conflict flagged in red.

<!-- demo: shortcuts -->
https://github.com/user-attachments/assets/1005689c-2bdf-4909-9e69-b186e225450d

| Action | Default |
|---|---|
| New tab, command bar | <kbd>⌘</kbd> <kbd>T</kbd> |
| Edit the URL | <kbd>⌘</kbd> <kbd>L</kbd> |
| Archive tab | <kbd>⌘</kbd> <kbd>W</kbd> |
| Restore last closed tab | <kbd>⇧</kbd> <kbd>⌘</kbd> <kbd>T</kbd> |
| Pin or unpin tab | <kbd>⌘</kbd> <kbd>D</kbd> |
| Go to tab 1 to 9 | <kbd>⌘</kbd> <kbd>1</kbd> … <kbd>9</kbd> |
| Go to Space 1 to 9 | <kbd>⌃</kbd> <kbd>1</kbd> … <kbd>9</kbd> |
| Next or previous Space | <kbd>⌥</kbd> <kbd>⌘</kbd> <kbd>→</kbd> / <kbd>←</kbd> |
| Next or previous tab | <kbd>⌥</kbd> <kbd>⌘</kbd> <kbd>↓</kbd> / <kbd>↑</kbd> |
| Tab switcher | <kbd>⌃</kbd> <kbd>Tab</kbd> |
| Show or hide the sidebar | <kbd>⌘</kbd> <kbd>S</kbd> |
| Show or hide the toolbar | <kbd>⇧</kbd> <kbd>⌘</kbd> <kbd>D</kbd> |
| Reveal the current tab | <kbd>⌃</kbd> <kbd>Space</kbd> |
| Library | <kbd>⇧</kbd> <kbd>⌘</kbd> <kbd>L</kbd> |
| Archived tabs | <kbd>⌘</kbd> <kbd>Y</kbd> |
| Downloads | <kbd>⇧</kbd> <kbd>⌘</kbd> <kbd>J</kbd> |
| Add or close a split pane | <kbd>⌃</kbd> <kbd>⇧</kbd> <kbd>=</kbd> / <kbd>-</kbd> |
| Copy URL, as Markdown | <kbd>⇧</kbd> <kbd>⌘</kbd> <kbd>C</kbd>, <kbd>⌥</kbd> <kbd>⇧</kbd> <kbd>⌘</kbd> <kbd>C</kbd> |
| Capture | <kbd>⇧</kbd> <kbd>⌘</kbd> <kbd>2</kbd> |
| New Little Crack | <kbd>⌥</kbd> <kbd>⌘</kbd> <kbd>N</kbd> |
| Developer Mode for this site | <kbd>⌃</kbd> <kbd>D</kbd> |
| Developer Tools, console, source | <kbd>⌥</kbd> <kbd>⌘</kbd> <kbd>I</kbd>, <kbd>J</kbd>, <kbd>U</kbd> |

## Picture in Picture

Play a video and leave its tab: it keeps playing in a floating window. Drag it
anywhere, pull an edge or corner to resize it, and hover for the controls. The
video shows a video starting in Picture in Picture on its own when you switch
tabs, then moving and resizing the window, skipping ahead 15 seconds, scrubbing
the progress bar, pausing, and returning to the tab with **Back to Tab**.

<!-- demo: picture-in-picture -->
https://github.com/user-attachments/assets/6cc0b9b8-4e85-413d-9439-6092d8f0a4c1

- Turn the automatic switch on or off in **Settings → Tabs**: *Enable Picture in
  Picture when you leave a video tab*, or for one site in its site controls.
- Open it yourself from the command bar (type `pip`) or with
  **View ▸ Picture in Picture**.
- Skip and scrub appear when the page supports them. Drag up while scrubbing to
  seek precisely.

## AppleScript

Crack can be scripted. Windows, Spaces, folders and tabs are in its scripting
dictionary, with each tab's title and URL, and you can select, close and reload
tabs or run JavaScript in them. Open the dictionary in Script Editor with
**File ▸ Open Dictionary**.

```applescript
tell application "Crack"
    set t to active tab of front window
    return {title of t, URL of t}
end tell
```

[Crack Browser Companion](https://github.com/April-June-August/Alfred--Crack-Browser-Companion)
is an Alfred workflow built on it: search your Spaces and tabs from Alfred, switch
to one, or close it. The video shows searching from Alfred with a hotkey,
switching to a tab in a split view, closing another tab with Option-Return, and
jumping to a pinned tab in another Space.

<!-- demo: alfred -->
https://github.com/user-attachments/assets/f2078a7a-5ea6-4b95-ba9b-60cb8593666b

## More

<table>
  <tr>
    <td width="50%" valign="top">
      <img src="tour/media/command-bar.webp" alt="The command bar with the query type: an open tab to switch to, a web search and two archived tabs to restore">
      <br><b>Command bar.</b> <kbd>⌘</kbd> <kbd>T</kbd> opens one box for addresses,
      search, open tabs, archived tabs and every command.
    </td>
    <td width="50%" valign="top">
      <img src="tour/media/peek.webp" alt="An article open in Peek, a card over the dimmed Roadmap page, with buttons to close or expand it">
      <br><b>Peek.</b> Links from Favorites and pinned tabs to other sites open in a
      card over the page, so your pinned tab stays where it is.
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <img src="tour/media/little-crack.webp" alt="A Little Crack window: one address pill and an Open in Studio button above the page">
      <br><b>Little Crack.</b> Links from other apps open in a small window. Keep it
      with <kbd>⌘</kbd> <kbd>O</kbd>, or close it and it goes to the archive.
    </td>
    <td width="50%" valign="top">
      <img src="tour/media/space-themes.webp" alt="The Space theme editor open under the sidebar: a colour pad with three colour handles, light and dark buttons, a row of preset colours and a grain control">
      <br><b>Space themes.</b> Give every Space its own colours: drag them on the
      wheel, pick a preset, choose light or dark, add grain.
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <img src="tour/media/air-traffic-control.webp" alt="The Air Traffic Control sheet with three routes: URLs containing papers open in the Research Space, design in the Studio Space and atlas in Little Crack, with Little Crack as the default">
    </td>
    <td width="50%" valign="middle">
      <b>Air Traffic Control.</b> Decide where links land. Each route matches the
      URL, or a word in it, and opens the link in a Space or in Little Crack.
      Links that match no route go to the <b>Default</b>.
      <br><br>Open it from <b>Settings → Links</b>, or run <b>Air Traffic Control</b>
      from the command bar.
    </td>
  </tr>
</table>

---

## About

Crack is a macOS web browser that follows the design of Arc: a sidebar of
Spaces with pinned and Today tabs, Favorites, folders, Peek, Split View,
Little Crack windows, the command bar, Boosts, Air Traffic Control and import
from Arc. It is written in Swift and AppKit/SwiftUI on top of a patched build
of the Chromium Embedded Framework (CEF).

Based on [Cra](https://github.com/VictorKildahl/cra) by Victor Kildahl.

> **Disclaimer.** Crack is an independent project. It is not affiliated with,
> endorsed by or sponsored by The Browser Company or Arc. "Arc" is a trademark
> of its owner and is used here only to describe the behavior Crack follows.

There are two ways to get Crack: download a build from the
[releases](https://github.com/April-June-August/Crack-Browser/releases), or
build the app yourself on top of the prebuilt browser engine, which takes a few
minutes. Building the engine from source is optional.

## Privacy

Crack is a local browser and nothing more. There is no account to create, no
sign-in, no cloud sync and no server of ours behind it. Your Spaces, tabs,
history, passwords and settings stay on your Mac.

- **No account.** Crack has no account system and never will. You open it and
  browse.
- **No data collection.** Crack collects nothing about you or how you use it.
  The app's own code makes no network requests at all: no analytics, no update
  checks, no phoning home. Every request comes from the pages you open, the
  search engine you choose and the extensions you install.
- **No built-in AI, now or later.** There is no assistant, chat panel or page
  summarizer, and none is planned. Your pages are not sent to any model.
  Crack does welcome AI tools that *you* choose to run, such as agents that
  operate your Mac or the browser (computer use): its AppleScript dictionary
  and the accessibility tree of web pages are there for them.

### Google telemetry that is turned off

Crack runs on Chromium, which talks to Google in a number of places. These are
off in Crack:

| What | How it is off |
| --- | --- |
| Usage statistics (UMA) | Metrics reporting stays at its default off; Crack never turns it on. |
| Crash reports | Crash uploading (Crashpad) is not set up, so no crash report leaves your Mac. |
| Google account sign-in and Chrome Sync | Crack ships without Google API keys or an OAuth client, so browser sign-in and sync are unavailable. Signing in to Google *websites* works as usual. |
| Autofill server queries | `AutofillServerCommunication` is disabled: forms you fill are not sent to Google for field prediction. Autofill itself works locally. |
| Network time queries | `NetworkTimeServiceQuerying` is disabled: Chromium does not ask Google's time servers. |
| Topics API | `BrowsingTopics` is disabled. |
| Account-linked Safe Browsing | `TailoredSecurityIntegration` is disabled. |
| "About this site" and merchant ratings | `PageInfoAboutThisSite`, `PageInfoAboutThisSiteMoreLangs` and `MerchantTrust` are disabled, so the site info panel does not look the site up with Google. |
| Gemini in Chrome and Google's AI features | `Glic`, `ContextualTasks`, `ContextualCueingV2` and `PageContentCache` are disabled. |
| Google Lens overlay | `LensOverlay` is disabled. |
| Live Caption | `LiveCaption` is disabled. |
| Media engagement preload list | `PreloadMediaEngagementData` is disabled. |

The feature switches are set in
[`Sources/CrackCEF/CrackChromiumPrivacy.h`](Sources/CrackCEF/CrackChromiumPrivacy.h),
so you can check them yourself.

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
