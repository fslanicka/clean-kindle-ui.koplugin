# Clean Kindle UI — KOReader Plugin

A clean, Kindle-inspired UI plugin for [KOReader](https://koreader.rocks/) that brings a unified reading toolbar, `Aa` typography & spacing sheet, Control Center, Go To / Bookmarks drawer, and Kindle-style library view — **strictly UI-only**, without automatically rewriting global KOReader settings, other books, your home folder, or interfering with native bottom status bar settings.

**Requires KOReader `v2026.07` or later.**  
**License: AGPL-3.0**. See [LICENSE](./LICENSE) and [THIRD-PARTY-NOTICES.md](./THIRD-PARTY-NOTICES.md).

---

## Screenshots

| Reading Toolbar | Reading Settings (`Aa`) |
| :---: | :---: |
| ![Reading Toolbar](screenshots/reading-toolbar.png) | ![Reading Settings (Aa)](screenshots/aa-menu.png) |

| Spacing (`Aa → Font → Spacing`) | Control Center |
| :---: | :---: |
| ![Spacing](screenshots/aa-spacing.png) | ![Control Center](screenshots/control-center.png) |

---

## Key Features

### 1. Open-Source Bundled Fonts (No Proprietary Fonts)
- Ships with open-source **Inter** (UI) and **Literata** (reading) under SIL OFL 1.1.
- Optional **Use device Amazon fonts (Ember / Bookerly)** toggle in **Tools → Clean Kindle UI** if you already have Amazon fonts installed on your e-reader, with automatic fallback to Inter / Literata.

### 2. Reading Toolbar & Footer (`ckui/panel.lua`)
- Tap the top area while reading for a clean top bar (**Home**, `Aa`, **Go To / TOC**, **Bookmarks**, **Search**, `⋮` **More**) and bottom navigation bar (previous/next chapter, chapter title, `HH:MM` remaining chapter time, interactive progress scrubber, and page browser shortcut).
- **Page Flip:** Swipe horizontally, tap a side preview, or use the footer's chapter arrows and scrubber to browse without moving your reading position. The footer follows the preview, while a hollow marker shows where reading will resume. Tap the center preview to jump (with a return shortcut), or tap **Back to [page]** to return the preview to the original page without closing the panel. Tapping around the preview or swiping up closes it at the current reading position. On devices without KOReader's thumbnail service, the panel opens without previews and the footer navigates directly.
- Leaves KOReader's native bottom status bar (`ReaderFooter`) completely untouched so your own status-bar preferences always apply.
- Optional **Tap bottom edge shows KOReader bottom menu** toggle (off by default) so bottom-edge taps don't conflict with status-bar taps.
- Suppresses the full-width *"Opening …"* banner when opening a book while preserving normal e-ink refresh behavior.

### 3. Unified `Aa` Reading Sheet (`ckui/themes.lua`)
- **Themes:** Built-in presets plus custom saved themes.
- **Font:** Live typeface preview, **Bold**, **Size**, **Contrast**, and **Spacing** subpage.
- **Spacing (`1–5` sliders):**
  - **Line spacing** (`1–5`, default `2`)
  - **Paragraph spacing** (`1–5`, default `1`; per-book non-destructive CSS spacing `0` / `0.3em` / `0.6em` / `1.0em` / `1.5em` that preserves your own Style Tweaks)
  - **Word spacing** (`1–5`, default `1`)
  - One-tap **Reset to default**.
- **Layout & Defaults:** Margins, orientation, 3-state alignment (**Justified** / **Left** / **Publisher**), publisher style & fonts, and one-tap **Defaults** (font size `4`, contrast `2`, line spacing `2`, paragraph & word spacing `1`, narrowest margins, justified alignment).
- **Layout → Invert Images** uses KOReader's per-book switch for image inversion in night mode.

### 4. Control Center (`ckui/panel.lua`, `ckui/settings.lua`)
- Swipe down from the top edge (or enable **Two-finger swipe down opens Control Centre** for Android devices).
- Customizable quick-action tiles: **Rotation**, **Dark Mode**, **Wi-Fi**, **Bluetooth**, **LocalSend**, **Calibre**, **Sync progress (push / pull / furthest page)** (KOSync), **Bookmarks**, **Collections**, **Reading statistics**, **Sleep**, **All Settings**, and more.
- **Sync Furthest** is optional. It pushes if this device is ahead or the server has no position, and asks before jumping if the server is ahead. Hold the tile for a manual Push or Pull. The comparison and update are separate KOSync requests; avoid syncing the same book simultaneously on multiple devices.
- **SSH server:** Enable the optional **SSH** tile in **All Settings → Tools → Clean Kindle UI → Quick panel buttons**. It appears only when KOReader's SSH plugin is loaded and toggles the server using its existing configuration.
- Frontlight **Brightness** and **Warmth** sliders with schedule support (`ckui/warmth.lua`).

### 5. Library & Book Menu (`ckui/library.lua`, `ckui/bookmenu.lua`)
- Clean Kindle-style library toolbar, grid/list views, search, sort, and collection management.
- **Lock home folder:** Use **Library → `+` → Lock home folder** after setting a HOME folder to hide its up arrow. Subfolders still have an up arrow. Choose **Unlock home folder** to remove the restriction.
- Elegant italic 3-line book description preview at the top of the `⋮` book menu (tap to open the full *Book description*).
- When space is limited, the book menu groups actions under **File actions** and **More actions**. Swipe up or down when the menu spans multiple pages.

### 6. Configurable Text Selection Bar (`ckui/selection.lua`)
- Toggle **Selection bar** On/Off in **Tools → Clean Kindle UI** (Off restores KOReader's standard highlight dialog).
- Customize **Selection bar items** from standard KOReader actions and actions registered by other plugins via `_highlight_buttons` (up to 5 items including **More**, preserving KOReader's menu order).

---

## Installation

### Option 1: From GitHub Releases (recommended)
1. Download the latest **`clean-kindle-ui.koplugin-v*.zip`** archive from the [Releases](https://github.com/fslanicka/clean-kindle-ui.koplugin/releases/latest) page.
2. Extract the archive and copy the **`clean-kindle-ui.koplugin`** folder into your KOReader `plugins/` directory.
3. Restart KOReader.

### Option 2: From Git
```bash
git clone https://github.com/fslanicka/clean-kindle-ui.koplugin.git /path/to/koreader/plugins/clean-kindle-ui.koplugin
```

### KOReader `plugins/` directory by platform
| Platform | Typical `plugins/` path |
| :--- | :--- |
| **Kindle** | `/mnt/us/koreader/plugins/` |
| **Kobo** | `.adds/koreader/plugins/` |
| **Android** | `/sdcard/koreader/plugins/` (or `Android/data/org.koreader.launcher/files/plugins/`) |
| **macOS** | `~/Library/Application Support/koreader/plugins/` |
| **Linux** | `~/.config/koreader/plugins/` |
| **PocketBook** | `/applications/koreader/plugins/` |

## Credits

Parts of Clean Kindle UI were adapted from [kancelot/kindleui.koplugin](https://github.com/kancelot/kindleui.koplugin), a fork of [kindleui.koplugin](https://github.com/hhoangg/kindleui.koplugin) by [Hoàng (@hhoangg)](https://github.com/hhoangg).

Thanks also to [@1231246](https://github.com/1231246) for creating [Kindle Clone UI for KOReader](https://github.com/1231246/kindle-clone-ui).
