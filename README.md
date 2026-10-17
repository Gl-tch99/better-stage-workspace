# better-stage-workspace

English | [简体中文](README.zh-CN.md)

A macOS workspace manager: switch between workspaces with hotkeys, with a Stage Manager–style sidebar showing a live preview of every workspace.

- **Main display only**: windows on other displays are left as they are.
- **Three layouts**, set per workspace: BSP tiling (default), stack (windows piled into a deck you flip through with hotkeys), and float.
- **Rules**: send new windows of an app to a given workspace; exclude windows from tiling.
- **Interface language**: English (default) and Simplified Chinese, switchable from the menu bar under Language.

## Install and run

Requires macOS 26+ and Xcode 27 (Swift 6.2+).

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
./scripts/build-app.sh          # builds dist/Better Stage.app
open "dist/Better Stage.app"
```

On first launch, grant Accessibility and Screen Recording permissions, and turn off the system Stage Manager. With ad-hoc signing you may need to grant them again after each rebuild; set `SIGN_IDENTITY` to a stable certificate to avoid that.

Try it with simulated windows, no permissions needed:

```sh
swift run BetterStage --demo                  # simulated windows, every layout and hotkey works
swift run BetterStage --demo --cycle          # switch workspaces every 1.2 seconds
swift run BetterStage --demo --position top   # sidebar at the top
```

Tests: `swift test` runs the core model tests; `./scripts/e2e.sh` runs end-to-end tests with real windows (the terminal needs Accessibility permission).

## Default hotkeys

| Keys | Command | Action |
| --- | --- | --- |
| ⌥1 – ⌥9 | `workspace <N>` | Switch to workspace N |
| ⌥⇧1 – ⌥⇧9 | `move-window <N>` | Move the focused window to workspace N and stay here |
| ⌥⇥ | `workspace-back-and-forth` | Go back to the previous workspace |
| ⌥] / ⌥[ | `workspace-next` / `workspace-prev` | Next / previous workspace |
| ⌃⌥←↓↑→ or ⌃⌥H J K L | `focus left/down/up/right` | Move focus in a direction; flips the deck in stack layout with ↑ ↓ |
| ⌃⌥⇧←↓↑→ | `swap left/down/up/right` | Swap with the window in that direction |
| ⌃⌥= / ⌃⌥- | `resize grow` / `resize shrink` | Change the current split ratio by ±5% |
| ⌃⌥0 | `balance` | Even out all splits |
| ⌃⌥R | `rotate` | Rotate the focused window's subtree by 90° |
| ⌃⌥Space | `toggle-layout` | Cycle layouts: BSP → stack → float |
| ⌃⌥F | `toggle-float` | Toggle the focused window between floating and tiled |

Two more commands are unbound by default: `move-window-follow <name or number>` (move the window and follow it) and `layout bsp/stack/float` (set a layout directly).

`swap`, `resize`, `balance` and `rotate` only apply to the BSP layout; ⌥N hotkeys beyond the number of workspaces do nothing.

## Configuration

The config file is `~/.config/better-stage/config.json`. It is created on first launch and reloaded automatically when saved. Every field is optional; invalid entries are skipped and listed under Config Warnings in the menu bar.

```json
{
  "language": "en",
  "theme": "system",
  "dimInactiveWindows": true,
  "dimAmount": 0.25,
  "layout": { "default": "bsp" },
  "workspaces": [
    { "name": "Code" },
    { "name": "Design", "layout": "float" },
    { "name": "Research", "layout": "stack" },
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
  "sidebar": { "position": "left", "size": 212, "showWallpaper": true, "livePreview": true },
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
| `language` | `en` / `zh` | `en` | Interface language (menus, sidebar, config warnings) |
| `theme` | `system` / `dark` / `light` | `system` | Appearance |
| `dimInactiveWindows` | bool | `true` | Dim windows of apps other than the focused one |
| `dimAmount` | 0.05–0.8 | `0.25` | How much to dim |
| `layout.default` | `bsp` / `stack` / `float` | `bsp` | Default layout |
| `workspaces` | array | 5 unnamed workspaces | Numbered in order; `name` can be used in rules and commands, `layout` overrides the default layout |
| `appRules` | array | none | New windows of the app go to `workspace`; with `follow: true` you follow them |
| `floatRules` | array | none | Windows matching `bundleId` (and optionally a `title` substring) float |
| `gaps.outer` / `gaps.inner` | 0–64 | `12` / `8` | Outer margin / gap between windows |
| `sidebar.position` | `left` / `right` / `top` | `left` | Sidebar position |
| `sidebar.size` | 96–480 | `212` (`150` at top) | Sidebar width (height when at the top) |
| `sidebar.showWallpaper` | bool | `true` | Draw the desktop wallpaper in preview cards |
| `sidebar.livePreview` | bool | `true` | Keep previews of other workspaces live; when off they keep the frame from when you left |
| `hotkeys` | object | default hotkeys | See below |
| `previewFPS` | 1–15 | `8` | Maximum preview frame rate |

Out-of-range numbers are clamped to the nearest bound. Look up a bundle ID with `osascript -e 'id of app "Xcode"'`. Windows that cannot be resized float automatically.

### Custom hotkeys

`hotkeys` maps `"combo": "command"` and is merged over the default hotkeys:

- For the same combo, the config wins; the command `"none"` unbinds it.
- Once you bind a command, all of its default combos are released (in the example above, `balance` no longer takes ⌃⌥0).

Combos are joined with `+` and need at least one modifier:

- Modifiers: `ctrl`, `alt` (`opt`), `shift`, `cmd`, or the symbols `⌃⌥⇧⌘`.
- Keys: letters, digits, `- = [ ] ; ' , . / \` and backtick, `left` `right` `up` `down`, `tab` `space` `return` `delete` `escape`, `f1`–`f12`. Keys follow the US keyboard layout; write the plus key as `=`.

## Usage

- **Stack layout**: the front window fills the window area, and the windows behind it peek out as cards along the top (up to 3; the rest show as "+N"). Flip with ⌃⌥↑ / ⌃⌥↓; clicking a card or activating a window with ⌘Tab brings it to the front.
- **Mouse**: drag a tiled window onto another to swap them; drag a window edge to resize the split.
- **Other displays**: dragging a window to another display releases it; dragging it back to the main display adds it to the current workspace.
- **Hidden and full screen**: windows hidden with ⌘H or in native full screen give up their tile and rejoin when restored.
- **Floating badge**: when a tiling workspace has floating windows, its sidebar card shows an orange icon with their count.
- **Menu bar**: switch workspaces and layouts, live preview, dimming, appearance, language, launch at login, open or reload the config.
- **Window recovery**: windows of inactive workspaces are parked in a screen corner and all put back on quit; after a crash, the next launch restores them from `~/Library/Application Support/BetterStage/recovery.json`.

## Limitations

- System Spaces, the Space of a native full-screen window, popovers and child windows are not managed; the system Stage Manager must be off.
- The cards of the stack layout are drawn by Better Stage, not real windows: macOS brings all of an app's windows forward when it is activated, so windows of different apps cannot be interleaved in one pile.
- Drag-to-swap, hiding and full screen, taking over from other displays, and clicking and ⌘Tab in the stack layout have not yet been fully tested on real hardware.

## Code layout

- `Sources/WorkspaceCore`: the AppKit-free state model, BSP tree, stack, config parsing and geometry, covered by `Tests/WorkspaceCoreTests`.
- `Sources/BetterStage/Platform`: Accessibility window tracking and placement, global hotkeys, permissions, the recovery file and the config watcher; `Tests/BetterStageE2ETests` verifies placement end to end.
- `Sources/BetterStage/Preview`: ScreenCaptureKit window capture.
- `Sources/BetterStage/UI`: the sidebar (SwiftUI + Liquid Glass) and the stack card band.
