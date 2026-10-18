# better-stage-workspace

English | [简体中文](README.zh-CN.md)

A macOS workspace manager that leaves the screen to your windows. At rest it is a row of colored dots in the menu bar; hold ⌥ to see every workspace in a row, let go to get there.

- **Menu bar dots**: one per workspace. The current one stretches and glows, workspaces with windows are solid, empty ones a ring.
- **Hold ⌥ for the overview**: live previews of every workspace in a row, a beam of light on the selected one, and under each preview the icons of the apps it holds. ← → ↑ ↓ or ⌥N choose, letting go of ⌥ switches, esc cancels. A quick ⌥N still switches directly.
- **Shelf**: point at the dots and a shelf of previews drops down below the menu bar. Drag a window to the top of the screen and drop it on a preview to move it there.
- **Three layouts**, per workspace: tiles (default), deck (windows lie on top of each other like a stack of cards, the top edge of every card behind showing above the front one with its title) and free.
- **Tiles by mouse**: drag a window onto another one and drop it on a side to split that cell, or in the middle to swap. Drag the gap between windows to move a split line, double-click it to even it out.
- **Settings window** for the common options; drop apps on a workspace to open their new windows there.
- **Main display only**: windows on other displays are left as they are.
- **Interface language**: English (default) and Simplified Chinese, switched under Settings › General; every surface changes at once.

## Install and run

Requires macOS 26+ and Xcode 27 (Swift 6.2+).

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
./scripts/build-app.sh          # builds dist/Better Stage.app
open "dist/Better Stage.app"
```

On first launch a window walks you through Accessibility and Screen Recording permission and turning off the system Stage Manager, and closes itself once all three are done. Screen Recording is needed for previews; after granting it, reopen Better Stage. With ad-hoc signing you may need to grant them again after each rebuild; set `SIGN_IDENTITY` to a stable certificate to avoid that.

Try it on a simulated desktop, no permissions needed. The demo desktop covers the screen until you quit it from the menu bar dots (right-click › Quit):

```sh
swift run BetterStage --demo                  # simulated windows; hotkeys, overview, deck and shelf all work
swift run BetterStage --demo --tour           # plays every gesture once
swift run BetterStage --demo --cycle          # switches workspaces every 1.6 seconds
swift run BetterStage --demo --pinned         # with the shelf kept on screen
swift run BetterStage --demo --open overview  # opens one surface: overview, deck, fan, shelf, panel or settings
```

Tests: `swift test` runs the core model tests; `./scripts/e2e.sh` runs end-to-end tests with real windows (the terminal needs Accessibility permission).

## Gestures and default hotkeys

| Keys | Action |
| --- | --- |
| hold ⌥ | Overview: ← → ↑ ↓ or ⌥N to choose, release ⌥ to go, esc to cancel |
| hold ⌃⌥ | In a deck: fan it out; ↑ ↓ to pick a card, release to bring it to the front |
| ⌥1 – ⌥9 | Switch to workspace N |
| ⌥⇧1 – ⌥⇧9 | Move the focused window to workspace N and stay here |
| ⌥⇥ | Go back to the previous workspace |
| ⌥] / ⌥[ | Next / previous workspace |
| ⌃⌥←↓↑→ or ⌃⌥H J K L | Move focus in a direction; in a deck, ↑ ↓ fan it out and look through it |
| ⌃⌥⇧←↓↑→ | Swap with the window in that direction |
| ⌃⌥= / ⌃⌥- | Change the current split ratio by ±5% |
| ⌃⌥0 | Even out all splits |
| ⌃⌥R | Rotate the focused window's subtree by 90° |
| ⌃⌥Space | Cycle layouts: tiles → deck → free |
| ⌃⌥F | Toggle the focused window between floating and tiled |

Moving a window and following it, and choosing a layout directly, have no shortcut by default; add them under Settings › Shortcuts.

Swapping, resizing, evening out and rotating only apply to the tiles layout; ⌥N hotkeys beyond the number of workspaces do nothing. The overview opens after holding ⌥ for 1 second (the deck fan likewise for ⌃⌥), so ⌥ combinations and other apps' shortcuts never show it; change the hold delay (0.1–2 seconds) or turn the overview off under Settings › Previews.

## Settings

Everything is set in the settings window (click the menu bar dots › Settings…) and applies at once:

- **General**: language, appearance and launch at login.
- **Previews**: holding ⌥ for the overview and how long to hold; keeping the shelf on screen and its height; the desktop picture in previews, live previews and their frame rate.
- **Workspaces**: how many there are, and the name, color and layout of each. Drop apps from the Dock or Finder on a workspace, or click +, and their new windows open there; right-click an app to follow its new windows.
- **Windows**: the layout new workspaces start with, the margin around windows and the gap between tiles; dimming other apps' windows and how much; and apps whose windows always float, either all of them or only those whose title contains a text. Windows that cannot be resized float automatically.
- **Shortcuts**: every command and its shortcuts. Click a shortcut to record a new one, + to add another, × to remove it; a shortcut that another command had moves over. Shortcuts need at least one modifier, and Restore Defaults brings back the table above.

Settings are kept in the app's preferences. Earlier versions used `~/.config/better-stage/config.json`; on the first launch without saved settings its settings are carried over, and the file is not read again.

## Usage

- **Deck**: the front window fills the window area below a band where the top edge of every card behind it peeks out, each a step higher and narrower than the one in front, showing its app and window title; click an edge to bring that card to the front. Hold ⌃⌥ and the deck fans out over a dimmed desktop, the front card in the middle; ↑ ↓ (or click) turn another card to the middle, and releasing ⌃⌥ brings it to the front; esc cancels. In the shelf and overview a deck shows as a small pile. ⌘Tab to a window of the deck brings it to the front.
- **Moving windows**: drag a window by its title bar to the top of the screen; the shelf drops down, drop it on a preview. Or right-click a preview › Move Current Window Here.
- **Tiles**: drag a window onto another one: the side you drop on splits that cell, the middle swaps. Drag the handle that appears in the gap between windows; double-click it to make both sides equal. Dragging a window edge also moves the split line.
- **Menu bar**: click the dots for the panel (workspaces, layout of the current one, dimming, live previews, settings); right-click for settings, launch at login and quit.
- **Other displays**: dragging a window to another display releases it; dragging it back to the main display adds it to the current workspace.
- **Hidden and full screen**: windows hidden with ⌘H or in native full screen give up their tile and rejoin when restored.
- **Previews and CPU**: windows are captured only while previews are on screen (the overview, the shelf, the menu bar panel or the deck fan). The rest of the time nothing streams; a window that was on screen gets a single still once its workspace is left, so the next overview opens on a recent picture. Turning off live previews or lowering their frame rate under Settings › Previews captures less while previews show.
- **Window recovery**: windows of inactive workspaces are parked in a screen corner and all put back on quit; after a crash, the next launch restores them from `~/Library/Application Support/BetterStage/recovery.json`.

## Limitations

- System Spaces, the Space of a native full-screen window, popovers and child windows are not managed; the system Stage Manager must be off.
- Previews need Screen Recording permission; without it the overview, shelf and deck fan show app icons in place of windows.
- The permission prompts are shown by macOS in the system language, whatever the interface language.
- Holding ⌥ is watched globally and the key still reaches the focused app. A click or a typed key cancels a pending hold, but holding ⌥ for longer than the hold delay before an ⌥-click opens the overview first; turn it off under Settings › Previews if that gets in the way.
- Dragging a window to the very top edge may also trigger the system's Mission Control or tiling gestures; drop on the shelf before reaching the edge.
- Drag-to-swap, drop zones, the split handle, hiding and full screen, and taking over from other displays have not yet been fully tested on real hardware.

## Code layout

- `Sources/WorkspaceCore`: the AppKit-free state model, BSP tree, deck, settings and shortcut resolution, geometry and capture plan, covered by `Tests/WorkspaceCoreTests`.
- `Sources/BetterStage/Platform`: Accessibility window tracking and placement, global hotkeys and modifier watching, permissions, the recovery file and the settings store; `Tests/BetterStageE2ETests` verifies placement end to end.
- `Sources/BetterStage/Preview`: ScreenCaptureKit window capture.
- `Sources/BetterStage/UI`: menu bar marks and panel, shelf, overview, deck fan, drag feedback, settings and onboarding (SwiftUI, Core Animation and Liquid Glass).
- `Sources/BetterStage/Coordinator+Stage.swift`: how the gestures and drag and drop drive the state.
