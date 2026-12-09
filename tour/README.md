<p align="center">
  <img src="../brand/AppIcon.png" width="112" alt="Crack app icon: a woodpecker">
</p>

<h1 align="center">A tour of Crack</h1>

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
  <a href="#more">More</a>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="media/hero-dark.webp">
    <img src="media/hero.webp" alt="Crack with the Studio Space open: Favorites at the top of the sidebar, pinned tabs and an Inspiration folder, Today tabs with a split pair below, and an article in the page area">
  </picture>
</p>

---

## Sidebar

Everything lives in one column on the left. **Favorites** sit at the top and are
shared by every Space that uses the same Profile. Below them, each **Space** keeps
its own pinned tabs, folders and Today tabs, with its own colours.

<p align="center">
  <img src="media/sidebar.webp" alt="Switching between the Studio, Research and Weekend Spaces from the icons at the bottom of the sidebar and with Control-1, then hiding the sidebar with Command-S and bringing it back as a floating panel from the window edge">
</p>

- Switch Spaces from the icons at the bottom of the sidebar, or jump with
  <kbd>⌃</kbd> <kbd>1</kbd> … <kbd>9</kbd>. <kbd>⌥</kbd> <kbd>⌘</kbd> <kbd>←</kbd> / <kbd>→</kbd> steps through them.
- <kbd>⌘</kbd> <kbd>S</kbd> hides the sidebar. Move the pointer to the window edge
  and it slides back in as a floating panel; move away and it gets out of the way.
- Pinned tabs remember their home page. Everything else you open lands in Today,
  below them.

## Folders

Drag tabs into a folder, nest folders, and collapse what you are not using.

<p align="center">
  <img src="media/folders.webp" alt="Dragging Icon Set and Grid Systems from Today into the Inspiration folder, collapsing the folder, and opening the Q4 Launch folder">
</p>

- A collapsed folder still shows the tab you are on, so you never lose your place.
- Right-click a folder for **New Nested Folder…**.

## Split View

Drag a tab from the sidebar onto the page to put the two side by side. Drop
another one on the window edge for a third pane, up to four.

<p align="center">
  <img src="media/split.webp" alt="Dragging Palette Generator from the sidebar onto the right half of the page to split it with the article, then dragging Icon Set to the window edge for a third pane">
</p>

- The sidebar shows a split as one row, so it moves as one.
- <kbd>⌃</kbd> <kbd>⇧</kbd> <kbd>=</kbd> adds a pane, <kbd>⌃</kbd> <kbd>⇧</kbd> <kbd>-</kbd> closes the focused one.
  The View menu flips the orientation or separates a page from the split.

## Library

<kbd>⇧</kbd> <kbd>⌘</kbd> <kbd>L</kbd> opens the Library inside the window. The
page slides aside without changing its size.

<p align="center">
  <img src="media/library.webp" alt="Opening the Library with Shift-Command-L, showing every Space side by side, then Archived Spaces, Boosts and Archived Tabs, and closing it again">
</p>

- **Spaces**: every Space side by side, with its Profile. Rearrange, edit or create one here.
- **Archived Spaces**: Spaces you put away, ready to restore with their tabs and folders.
- **Boosts**, **Archived Tabs** and **Downloads**, each searchable.

## Archive

<kbd>⌘</kbd> <kbd>W</kbd> does not throw a tab away. It archives it, and the
archive is one keystroke away.

<p align="center">
  <img src="media/archive.webp" alt="Archiving the Grid Systems tab with Command-W, opening the archive with Command-Y, searching for soup and restoring Soup recipes for October to the Space">
</p>

- <kbd>⌘</kbd> <kbd>Y</kbd> opens Archived Tabs, grouped by day. Search it, then
  click a tab to bring it back to the Space it came from.
- The command bar finds archived tabs too.
- Automatic archiving is off by default. Turn it on in **Settings → Tabs**
  (*Archive tabs I haven’t used in*) and pick the interval.

## Boosts

Make any site yours. A Boost recolours the page, swaps its fonts and zaps the
parts you never want to see again, and it comes back every time you visit.

<p align="center">
  <img src="media/boosts.webp" alt="Opening the Boost editor on an article, dragging the colour wheel from warm to green to violet, switching the font to Futura, zapping a newsletter card, and inverting the lightness for a dark page">
</p>

- **Colour.** Drag the wheel and the whole page follows, live. Text, borders,
  SVG and gradients change; photos and video stay as they are. One click inverts
  the lightness for a dark version of any site.
- **Type.** Pick one of twenty fonts, then cycle the text **Size** and **Case**.
- **Zap.** Click an element to hide it for good, or every element like it.

Boosts live in **Library → Boosts**. A site can keep several; one is active at a
time. Start one with **New Boost** from the command bar (type `boost`).

## Developer Mode

Developer Mode is per site. Turn it on and the page gets the full URL in a
monospaced toolbar, with the tools you reach for while building.

<p align="center">
  <img src="media/developer-mode.webp" alt="Turning on Developer Mode from the command bar, which adds a toolbar with the full URL and developer buttons, then docking Chrome DevTools on the right with Option-Command-I and inspecting the headline">
</p>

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
Crack, or both.

<p align="center">
  <img src="media/shortcuts.webp" alt="Searching the shortcut list for split, recording Control-Shift-F for Flip Split View Orientation, then pressing Command-W for another action and seeing the conflict flagged in red">
</p>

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

## More

<table>
  <tr>
    <td width="50%" valign="top">
      <img src="media/command-bar.webp" alt="The command bar with the query type: an open tab to switch to, a web search and two archived tabs to restore">
      <br><b>Command bar.</b> <kbd>⌘</kbd> <kbd>T</kbd> opens one box for addresses,
      search, open tabs, archived tabs and every command.
    </td>
    <td width="50%" valign="top">
      <img src="media/peek.webp" alt="An article open in Peek, a card over the dimmed Roadmap page, with buttons to close or expand it">
      <br><b>Peek.</b> Links from Favorites and pinned tabs to other sites open in a
      card over the page, so your pinned tab stays where it is.
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <img src="media/little-crack.webp" alt="A Little Crack window: one address pill and an Open in Studio button above the page">
      <br><b>Little Crack.</b> Links from other apps open in a small window. Keep it
      with <kbd>⌘</kbd> <kbd>O</kbd>, or close it and it goes to the archive.
    </td>
    <td width="50%" valign="top">
      <img src="media/space-themes.webp" alt="The Space theme editor open under the sidebar: a colour pad with three colour handles, light and dark buttons, a row of preset colours and a grain control">
      <br><b>Space themes.</b> Give every Space its own colours: drag them on the
      wheel, pick a preset, choose light or dark, add grain.
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <img src="media/air-traffic-control.webp" alt="The Air Traffic Control sheet with three routes: URLs containing papers open in the Research Space, design in the Studio Space and atlas in Little Crack, with Little Crack as the default">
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

<sub>Every page in these recordings is a small demo site served from the same
computer; none of them is a real website. Recorded on macOS with Crack built from
this repository.</sub>
