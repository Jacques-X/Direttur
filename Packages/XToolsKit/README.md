# XToolsKit

![The XTools family](assets/family.png)

The shared look of the XTools apps. One source of truth (`tokens/tokens.json`) feeds a Swift package for the Mac apps
and CSS / Tailwind tokens for Librerija.

| App | Maltese for | What it does | Accent (light / dark) | Stack |
|---|---|---|---|---|
| **Spazju** | space | Make room on your Mac, safely | `#076FB8` / `#4098E3` blue | SwiftUI, Xcode project |
| **Direttur** | conductor | Keys, mouse and windows, in one place | `#7756B1` / `#9D7DDC` violet | SwiftUI + AppKit, Xcode project |
| **Folja** | sheet | LaTeX, edited on the page | `#B63B39` / `#E3645E` red | SwiftUI, Swift package |
| **Librerija** | library | Your sources, as a map you can ask | `#0E8050` / `#43A573` green | Tauri + React (planned) |

## The look in one paragraph

Native and quiet. The system font everywhere (SF Pro, SF Mono), system materials and colours, and one accent per app.
The accent marks what is selected, what is primary and what belongs to the app (kicker labels, setting tiles). Status
colours are the system's green, orange and red, always paired with a symbol or a word. Icons share one grid, one
gradient recipe and one light: flat shapes with real colour and a soft lift, no textures.

## Using it in a Swift app

```swift
import XToolsKit

WindowGroup { ContentView().xtoolsStyle(.spazju) }   // every window, popover and panel root
Button("About Spazju") { XToolsAboutWindow.show(.spazju) }
```

`xtoolsStyle(_:)` sets the tint and tells the shared components which app they are in. Outside it they still find the
right accent from the bundle ID.

| Tokens | Use |
|---|---|
| `XSpacing.xxs … xxxl` (2 4 6 8 12 16 24 32) | every gap and inset |
| `XRadius.keycap control callout tile card sheet` (5 6 8 10 12 16) | with `style: .continuous` |
| `XPage.horizontal / vertical / maxTextWidth` (24 / 18 / 480) | page insets, paragraph width |
| `XFont.pageTitle screenTitle section body secondary caption label mono metric` | text roles, all system text styles |
| `XOpacity.subtle hover fill selected stroke disabled` | tints over `.primary`, `.secondary` or the accent |
| `XDuration.quick standard slow` (0.14 0.22 0.36 s) | animations |
| `XToolsApp.<app>.accent / .nsAccent / .name / .meaning / .tagline / .symbol` | identity |
| `XStatus.success warning danger info` (`.color`, `.symbol`) | status, never colour alone |

Components: `PageHeader`, `pageHeaderBand()`, `InlineMetric`, `cardStyle()`, `pagePadding()`, `EmptyStateView`,
`EmptyRow`, `SidebarRow`, `SidebarFooter`, `NoticeBar`, `SheetHeader`, `SectionTitle`, `StatusBadge`, `StatusPill`,
`Callout`, `Hint`, `KeyCaps`, `RowMenu`, `hoverHighlight()`, `SymbolTile`, `XToolsAboutView`.

### Window layout: Spazju is the reference

Every window is laid out like Spazju's:

- **Sidebar:** a `NavigationSplitView` with a `List` in the sidebar style. Rows are `SidebarRow` (SF Symbol, title,
  optional accent dot, grey value on the right: a size or a count, never a badge). Groups are `Section("Title")`.
  Anything pinned under the list (disk meter, status, project switcher) goes in `SidebarFooter`.
- **Page:** a header band (`PageHeader` + metrics + controls, then `.pageHeaderBand()`), then the page's inset list,
  grouped form or scrolling cards (`cardStyle()`). Section headings inside a page are `SectionTitle`.
- **Notices:** `NoticeBar` across the top of the page for errors, partial results and things to review.
- **Sheets:** `SheetHeader` (or a `pageTitle` line with grey text under it), content, then the buttons at the bottom
  right with the default action last.
- **Exceptions:** Direttur's menu bar popover and its system-wide toasts keep their own look.

`LegacyMigration` moves an app's files and settings from an old name, once, at launch (used by Direttur and Folja).

Add the package with `path: ../XToolsKit` (xcodegen `packages:` or SwiftPM `dependencies:`).

## Using it on the web (Librerija)

```js
// tailwind.config.js
module.exports = { presets: [require('../XToolsKit/web/tailwind-preset.cjs')], /* … */ }
```
```html
<html data-xtools-app="librerija"> <!-- and import XToolsKit/web/xtools.css once -->
```
Tailwind gets `bg-accent`, `text-label-secondary`, `rounded-xt-card`, `p-xt-xl`, `text-pageTitle` and so on.
`xtools.css` also has `.xt-card`, `.xt-kicker`, `.xt-pill`, `.xt-callout` and `.xt-keycap`.

## Changing the brand

1. Edit `tokens/tokens.json` (colours are generated from an OKLCH hue and chroma per app in `scripts/`).
2. `python3 scripts/generate.py` rewrites `Sources/XToolsKit/Generated/Tokens.swift`, `web/xtools.css` and
   `web/tailwind-preset.cjs`. Don't edit those by hand.
3. `python3 scripts/make_assets.py --install` redraws every icon from `scripts/icon_art.py` and copies them into the
   apps: asset-catalog icons and AccentColor (Spazju, Direttur), the menu bar template icon and DMG background
   (Direttur), `AppIcon.icns` (Folja), README banners (all four). Needs `brew install librsvg` and `pip3 install pillow`.

## Rules of thumb

- Reach for a token before a number. If none fits, add one to `tokens.json` rather than a one-off.
- One accent per screen. Don't put a second app's colour inside an app.
- Colour is never the only signal: pair it with a symbol, a word or position.
- New shared components go here only when two apps need them; app-specific ones stay in the app.
- Icons: 824-pt body on the 1024 grid, radius 185, top-to-bottom accent gradient, one soft drop shadow,
  paper `#FBF9F4` and ink `#2B2724` for objects, no texture, no outline glyphs.
