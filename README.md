# better-stage-workspace

English | [简体中文](README.zh-CN.md)

A macOS workspace manager that leaves the screen to your windows. At rest it is a row of colored dots in the menu bar; hold ⌥ to see every workspace in a row, let go to get there.

- **Menu bar dots**: one per workspace. The current one stretches and glows, workspaces with windows are solid, empty ones a ring.
- **Hold ⌥ for the overview**: live previews of every workspace in a row, a beam of light on the selected one. ← → ↑ ↓ or ⌥N choose, letting go of ⌥ switches, esc cancels. A quick ⌥N still switches directly.
- **Switching in order**: the workspace you leave recedes and the new one slides in from its side, in workspace order, while the windows move underneath.
- **Shelf**: point at the dots and a shelf of previews drops down below the menu bar. Drag a window to the top of the screen and drop it on a preview to move it there.
- **Three layouts**, per workspace: tiles (default), deck (windows lie on top of each other like a stack of cards, the top edge of every card behind showing above the front one with its title) and free.
- **Tiles by mouse**: drag a window onto another one and drop it on a side to split that cell, or in the middle to swap. Drag the gap between windows to move a split line, double-click it to even it out.
- **Settings window** for the common options; drop apps on a workspace to open their new windows there.
- **Main display only**: windows on other displays are left as they are.
- **Interface language**: English (default) and Simplified Chinese.

## Install and run

Requires macOS 26+ and Xcode 27 (Swift 6.2+).

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
./scripts/build-app.sh          # builds dist/Better Stage.app
open "dist/Better Stage.app"
```

On first launch a window walks you through Accessibility and Screen Recording permission and turning off the system Stage Manager, and closes itself once all three are done. Screen Recording is needed for previews and the switch animation; after granting it, reopen Better Stage. With ad-hoc signing you may need to grant them again after each rebuild; set `SIGN_IDENTITY` to a stable certificate to avoid that.

Try it on a simulated desktop, no permissions needed. The demo desktop covers the screen until you quit it from the menu bar dots (right-click › Quit):

```sh
swift run BetterStage --demo                  # simulated windows; hotkeys, overview, deck and shelf all work
swift run BetterStage --demo --tour           # plays every gesture once
swift run BetterStage --demo --cycle          # switches workspaces every 1.6 seconds
swift run BetterStage --demo --pinned         # with the shelf kept on screen
swift run BetterStage --demo --open overview  # opens one surface: overview, fan, shelf, panel or settings
```

Tests: `swift test` runs the core model tests; `./scripts/e2e.sh` runs end-to-end tests with real windows (the terminal needs Accessibility permission).

## Gestures and default hotkeys

| Keys | Command | Action |
| --- | --- | --- |
| hold ⌥ | | Overview: ← → ↑ ↓ or ⌥N to choose, release ⌥ to go, esc to cancel |
| hold ⌃⌥ | | In a deck: fan it out; ↑ ↓ to pick a card, release to bring it to the front |
| ⌥1 – ⌥9 | `workspace <N>` | Switch to workspace N |
| ⌥⇧1 – ⌥⇧9 | `move-window <N>` | Move the focused window to workspace N and stay here |
| ⌥⇥ | `workspace-back-and-forth` | Go back to the previous workspace |
| ⌥] / ⌥[ | `workspace-next` / `workspace-prev` | Next / previous workspace |
| ⌃⌥←↓↑→ or ⌃⌥H J K L | `focus left/down/up/right` | Move focus in a direction; in a deck, ↑ ↓ fan it out and look through it |
| ⌃⌥⇧←↓↑→ | `swap left/down/up/right` | Swap with the window in that direction |
| ⌃⌥= / ⌃⌥- | `resize grow` / `resize shrink` | Change the current split ratio by ±5% |
| ⌃⌥0 | `balance` | Even out all splits |
| ⌃⌥R | `rotate` | Rotate the focused window's subtree by 90° |
| ⌃⌥Space | `toggle-layout` | Cycle layouts: tiles → deck → free |
| ⌃⌥F | `toggle-float` | Toggle the focused window between floating and tiled |

Two more commands are unbound by default: `move-window-follow <name or number>` (move the window and follow it) and `layout tiles/deck/free` (set a layout directly).

`swap`, `resize`, `balance` and `rotate` only apply to the tiles layout; ⌥N hotkeys beyond the number of workspaces do nothing. The overview opens after holding ⌥ for 0.2 seconds, so ⌥ combinations typed quickly never show it; turn it off with `"overviewKey": "off"`.

## Configuration

Most options are in the settings window (click the menu bar dots › Settings…). Everything is stored in `~/.config/better-stage/config.json`, created on first launch and reloaded automatically when saved. Every field is optional; invalid entries are skipped and listed in the settings window under Config warnings.

```json
{
  "language": "en",
  "theme": "system",
  "overviewKey": "option",
  "dimInactiveWindows": true,
  "dimAmount": 0.18,
  "layout": { "default": "tiles" },
  "workspaces": [
    { "name": "Code", "color": "#4A8DFF" },
    { "name": "Design", "layout": "free" },
    { "name": "Research", "layout": "deck" },
    { },
    { }
  ],
  "appRules": [
    { "bundleId": "com.apple.dt.Xcode", "workspace": "Code", "follow": true },
    { "bundleId": "com.apple.Safari", "workspace": "Research" }
  ],
  "floatRules": [
    { "bundleId": "com.apple.systempreferences" },
    { "bundleId": "com.tinyspeck.slackmacgap", "title": "Huddle" }
  ],
  "gaps": { "outer": 12, "inner": 8 },
  "shelf": { "pinned": false, "height": 150, "showWallpaper": true, "livePreview": true },
  "hotkeys": {
    "ctrl+alt+b": "balance",
    "alt+shift+cmd+1": "move-window-follow Code",
    "ctrl+alt+r": "none"
  },
  "previewFPS": 8
}
```

| Field | Values | Default | Description |
| --- | --- | --- | --- |
| `language` | `en` / `zh` | `en` | Interface language |
| `theme` | `system` / `dark` / `light` | `system` | Appearance of the shelf, panel and settings; the overview is always dark |
| `overviewKey` | `option` / `off` | `option` | Hold ⌥ to see every workspace |
| `dimInactiveWindows` | bool | `true` | Dim windows of apps other than the focused one |
| `dimAmount` | 0.05–0.8 | `0.18` | How much to dim |
| `layout.default` | `tiles` / `deck` / `free` | `tiles` | Default layout (`bsp`, `stack` and `float` still work) |
| `workspaces` | array | 5 unnamed workspaces | Numbered in order; `name` can be used in rules and commands, `layout` overrides the default layout, `color` (`#RRGGBB`) is its dot and highlight color |
| `appRules` | array | none | New windows of the app go to `workspace`; with `follow: true` you follow them |
| `floatRules` | array | none | Windows matching `bundleId` (and optionally a `title` substring) float |
| `gaps.outer` / `gaps.inner` | 0–64 | `12` / `8` | Margin around the window area / gap between tiles |
| `shelf.pinned` | bool | `false` | Keep the shelf on screen below the menu bar; windows start below it |
| `shelf.height` | 96–320 | `150` | Height of the shelf |
| `shelf.showWallpaper` | bool | `true` | Draw the desktop picture in previews |
| `shelf.livePreview` | bool | `true` | Previews update live while shown; when off they keep a still |
| `hotkeys` | object | default hotkeys | See below |
| `previewFPS` | 1–15 | `8` | Maximum preview frame rate |

Out-of-range numbers are clamped to the nearest bound. The `sidebar` settings of earlier versions still set `showWallpaper` and `livePreview`; their position and size no longer apply. Look up a bundle ID with `osascript -e 'id of app "Xcode"'`. Windows that cannot be resized float automatically.

### Custom hotkeys

`hotkeys` maps `"combo": "command"` and is merged over the default hotkeys:

- For the same combo, the config wins; the command `"none"` unbinds it.
- Once you bind a command, all of its default combos are released (in the example above, `balance` no longer takes ⌃⌥0).

Combos are joined with `+` and need at least one modifier:

- Modifiers: `ctrl`, `alt` (`opt`), `shift`, `cmd`, or the symbols `⌃⌥⇧⌘`.
- Keys: letters, digits, `- = [ ] ; ' , . / \` and backtick, `left` `right` `up` `down`, `tab` `space` `return` `delete` `escape`, `f1`–`f12`. Keys follow the US keyboard layout; write the plus key as `=`.

## Usage

- **Deck**: the front window fills the window area below a band where the top edge of every card behind it peeks out, each a step higher and narrower than the one in front, showing its app and window title; click an edge to bring that card to the front. Hold ⌃⌥ and the deck fans out over a dimmed desktop, the front card in the middle; ↑ ↓ (or click) turn another card to the middle, and releasing ⌃⌥ brings it to the front; esc cancels. In the shelf and overview a deck shows as a small pile. ⌘Tab to a window of the deck brings it to the front.
- **Moving windows**: drag a window by its title bar to the top of the screen; the shelf drops down, drop it on a preview. Or right-click a preview › Move Current Window Here.
- **Tiles**: drag a window onto another one: the side you drop on splits that cell, the middle swaps. Drag the handle that appears in the gap between windows; double-click it to make both sides equal. Dragging a window edge also moves the split line.
- **Menu bar**: click the dots for the panel (workspaces, layout of the current one, dimming, live previews, settings); right-click for the config file, reload, launch at login and quit.
- **Other displays**: dragging a window to another display releases it; dragging it back to the main display adds it to the current workspace.
- **Hidden and full screen**: windows hidden with ⌘H or in native full screen give up their tile and rejoin when restored.
- **Window recovery**: windows of inactive workspaces are parked in a screen corner and all put back on quit; after a crash, the next launch restores them from `~/Library/Application Support/BetterStage/recovery.json`.

## Limitations

- System Spaces, the Space of a native full-screen window, popovers and child windows are not managed; the system Stage Manager must be off.
- The switch animation, overview and deck fan are drawn from window previews, so they need Screen Recording permission; without it, switching is instant.
- Holding ⌥ is watched globally and the key still reaches the focused app. A click or a typed key cancels a pending hold, but holding ⌥ for longer than 0.2 seconds before an ⌥-click opens the overview first; set `"overviewKey": "off"` if that gets in the way.
- Dragging a window to the very top edge may also trigger the system's Mission Control or tiling gestures; drop on the shelf before reaching the edge.
- Drag-to-swap, drop zones, the split handle, hiding and full screen, and taking over from other displays have not yet been fully tested on real hardware.

## Code layout

- `Sources/WorkspaceCore`: the AppKit-free state model, BSP tree, deck, config parsing and editing, geometry and capture plan, covered by `Tests/WorkspaceCoreTests`.
- `Sources/BetterStage/Platform`: Accessibility window tracking and placement, global hotkeys and modifier watching, permissions, the recovery file and the config watcher; `Tests/BetterStageE2ETests` verifies placement end to end.
- `Sources/BetterStage/Preview`: ScreenCaptureKit window capture and the screen snapshot behind the switch curtain.
- `Sources/BetterStage/UI`: menu bar marks and panel, shelf, overview, switch curtain, deck fan, drag feedback, settings and onboarding (SwiftUI, Core Animation and Liquid Glass).
- `Sources/BetterStage/Coordinator+Stage.swift`: how the gestures, the curtain and drag and drop drive the state.
