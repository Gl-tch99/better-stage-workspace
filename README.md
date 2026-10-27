# better-stage-workspace

English | [简体中文](README.zh-CN.md)

A macOS workspace manager that leaves the screen to your windows. At rest it is a row of colored dots in the menu bar; hold ⌥ to see every workspace, let go to get there.

[![Better Stage in 30 seconds: the overview, a deck fanning out, the shelf and layouts](docs/promo.webp)](docs/promo.mp4)

Recorded from the built-in demo tour with `./scripts/make-promo.sh`; the [MP4](docs/promo.mp4) is the full-quality version.

## Features

- **Menu bar dots**: one per workspace; the current one glows, empty ones are rings. Click for a panel, right-click for settings and quit.
- **Overview**: hold ⌥ for live previews of every workspace with their app icons. ← → ↑ ↓ choose, releasing ⌥ switches, esc cancels.
- **Shelf**: point at the dots and previews drop down below the menu bar. Drag a window to the top of the screen and drop it on a preview to move it there.
- **Three layouts** per workspace:
  - **Tiles** (default): a new window splits the focused one along its longer side, as in yabai. Drop a window on another one's side to split it, in the middle to swap. Drag the gap between windows to move the split, double-click to even it out.
  - **Deck**: windows stack like cards, the top edge of each one behind peeking out with its title; click an edge to bring it to the front, or fan the deck out from the menu bar panel (or by holding ⌃⌥, once turned on) and pick a card with ↑ ↓.
  - **Free**: windows stay where you put them.
- **Main display only**: windows on other displays are left alone; dragging one back adds it to the current workspace. Hidden (⌘H) and full-screen windows rejoin when restored.
- **Window recovery**: windows of inactive workspaces are parked in a screen corner and all put back on quit, or on the next launch after a crash.
- **English and Simplified Chinese**, switched under Settings › General.

## Install and run

Requires macOS 26+ and Xcode 27 (Swift 6.2+).

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
./scripts/build-app.sh          # builds dist/Better Stage.app
open "dist/Better Stage.app"
```

On first launch, grant Accessibility and Screen Recording (for previews; reopen the app afterwards) and turn off the system Stage Manager. The build is signed with your Apple Development certificate if you have one (or `SIGN_IDENTITY`), which keeps the permissions across rebuilds; ad-hoc builds need them again after each rebuild.

Try it without permissions on a simulated desktop, which covers the screen until you quit from the dots (right-click › Quit):

```sh
swift run BetterStage --demo                  # add --tour, --cycle or --pinned
swift run BetterStage --demo --open overview  # or deck, fan, shelf, panel, settings
```

Tests: `swift test`; `./scripts/e2e.sh` for end-to-end tests with real windows (the terminal needs Accessibility permission).

## Keys

Out of the box the only key is **hold ⌥** for the overview; everything else is done with clicks: the menu bar dots and panel, the shelf, the deck edges and drag and drop. Settings › Shortcuts can turn on holding ⌃⌥ to fan out a deck, and give any of these commands a shortcut:

- Switch to a workspace, the next or previous one, or back to the previous one
- Move the focused window to a workspace, with or without following it; toggle floating
- Move focus or swap with the window in a direction (in a deck, focus up and down look through it)
- Cycle layouts or choose one; change the split ratio by ±5%, even out all splits, rotate a subtree by 90°

Swap, resize, even out and rotate apply to tiles only. The overview and the deck fan open after a 1-second hold, so shortcuts of other apps that start with ⌥ or ⌃⌥ never trigger them.

## Settings

Open them from the menu bar dots › Settings…; changes apply at once.

- **General**: language, appearance, launch at login.
- **Previews**: the shelf, live previews and their frame rate.
- **Workspaces**: name, color and layout of each. Drop apps from the Dock or Finder on a workspace to open their new windows there; right-click an app to follow them.
- **Windows**: default layout, gaps, dimming of other apps, and apps that always float (optionally by window title). Windows that cannot be resized always float.
- **Shortcuts**: holding ⌥ for the overview and ⌃⌥ for the deck fan, with their hold delay; and a shortcut for every command: click + to record one, or a shortcut to change it. A shortcut taken from another command moves over.

Settings live in the app's preferences.

## Limitations

- System Spaces, popovers and child windows are not managed; the system Stage Manager must be off.
- Without Screen Recording, previews show app icons. Windows are only captured while previews are on screen.
- Holding ⌥ longer than the hold delay before an ⌥-click opens the overview first; turn it off under Settings › Previews if that gets in the way.
- Dragging a window to the very top edge may trigger Mission Control or system tiling; drop on the shelf before reaching it.
- Drag-to-swap, the split handle, hiding, full screen and other displays are not yet fully tested on real hardware.

## Code layout

- `Sources/WorkspaceCore`: AppKit-free state model, BSP tree, deck, settings, geometry and capture plan (`Tests/WorkspaceCoreTests`).
- `Sources/BetterStage/Platform`: Accessibility window tracking and placement, hotkeys, permissions, recovery and settings storage (`Tests/BetterStageE2ETests`).
- `Sources/BetterStage/Preview`: ScreenCaptureKit window capture.
- `Sources/BetterStage/UI`: menu bar, shelf, overview, deck fan, settings and onboarding.
- `Sources/BetterStage/Coordinator+Stage.swift`: how gestures and drag and drop drive the state.
