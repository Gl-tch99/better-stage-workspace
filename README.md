# Better Stage

English | [简体中文](README.zh-CN.md)

Arrange native macOS windows in workspaces on your main display. Click an app in the bottom taskbar to focus it, or hold `⌥` to preview every workspace and release to switch.

[![Better Stage in 30 seconds: overview, deck fan, shelf, and layouts](docs/promo.webp)](docs/promo.mp4)

Recorded from the built-in demo tour via `./scripts/make-promo.sh` ([full MP4](docs/promo.mp4)).

## Features

- **Application panes and taskbar**: Each workspace fills the usable display. Ordinary windows from one running app share a pane within that workspace. The bottom taskbar lists its apps and highlights the focused one. Click an app to focus it (or click the focused multi-window app to cycle its windows), right-click to choose a specific window, click the workspace name to switch workspaces, or click the adjacent layout button to change layouts.
- **Menu bar indicator**: Displays the active workspace's layout icon, name, and colored dots (the active one glows as a pill, occupied ones are solid, empty ones are rings). Click for the quick panel; right-click for Settings or Quit.
- **Overview**: Hold `⌥` to see every workspace with open app icons. Select with `← → ↑ ↓` or the pointer, release `⌥` to switch, or press `Esc` to cancel.
- **Shelf**: Hover over the menu bar indicator to drop down workspace cards. Drag a window to the top of the screen and drop it onto a card to move it there, or pin the shelf below the menu bar.
- **Three layouts per workspace**:
  - **Tiles** (default): Splits the focused window along its longer side (like yabai). Drop a window onto another window's edge to split or center to swap; drag the gap to resize, or double-click it to balance.
  - **Deck**: Stacks windows like cards with background title edges peeking out at the top. Click an edge to bring it to front, or fan out the deck from the menu bar panel (or by holding `⌃⌥` once enabled) and browse with `↑ ↓`.
  - **Free**: Leaves windows wherever you put them.
- **Main display & lifecycle**: Manages only the main display; secondary displays stay untouched until a window is dragged back. Hidden (`⌘H`) and full-screen windows rejoin on restore. Inactive workspace windows are parked in a screen corner and restored on quit or relaunch after a crash.
- **Bilingual**: English and Simplified Chinese under **Settings › General**.

## Install & Run

Requires macOS 26+ and Xcode 27 (Swift 6.2+).

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
./scripts/build-app.sh          # outputs dist/Better Stage.app
open "dist/Better Stage.app"
```

On first launch, grant **Accessibility** permission and turn off system **Stage Manager**. Builds are signed with your Apple Development certificate (or `SIGN_IDENTITY`) to keep permissions across rebuilds; ad-hoc builds require re-granting after each rebuild.

Try it without permissions on a simulated desktop (right-click the menu bar dots › Quit to exit):

```sh
swift run BetterStage --demo                  # optional: --tour, --cycle, --pinned
swift run BetterStage --demo --open overview  # or: deck, fan, shelf, panel, settings
```

Tests: `swift test` for core tests; `./scripts/e2e.sh` for real-window end-to-end tests (requires Accessibility permission for your terminal).

## Shortcuts

Out of the box, only **hold `⌥`** (Overview) is active; everything else works via clicks, drags, and the menu bar panel. Under **Settings › Shortcuts**, you can enable **hold `⌃⌥`** to fan out a deck and bind shortcuts to:

- Switch to a workspace, next/previous, or back to the previous one
- Move the focused window to a workspace (optionally following it) or toggle float
- Switch directly to the previous or next app in Deck. Each app has one card, even with several documents open.
- Focus or swap with an adjacent window (in Deck, the up/down focus commands cycle cards)
- Cycle or set layouts; adjust split ratio by ±5%, balance all splits, or rotate a subtree 90°

With the deck fanned out, keep `⌃⌥` held and press `↑` or `↓` to highlight a card. Release either modifier to focus it, or press `Esc` to cancel. If you opened the deck from the menu, use plain arrows and press `Return` to confirm.

Swap, resize, balance, and rotate apply to **Tiles** only. The 1-second hold delay prevents other apps' `⌥` or `⌃⌥` shortcuts from triggering overlays.

## Settings

Open from the menu bar indicator › **Settings…**; changes apply immediately.

- **General**: Language, appearance, launch at login.
- **Shelf**: Pinning and height.
- **Workspaces**: Name, color, layout, and app rules (drag apps from Dock or Finder onto a workspace to route new windows; right-click an app to follow on launch).
- **Windows**: Default layout, outer/inner gaps, inactive-app dimming, and always-float rules (optionally filtered by window title; non-resizable windows float automatically).
- **Shortcuts**: Hold gestures (`⌥` / `⌃⌥`), hold delay, and per-command shortcuts (assigning an occupied shortcut moves it over).

## Limitations

- System Spaces, popovers, and child windows are not managed; macOS Stage Manager must be off.
- Holding `⌥` past the hold delay before an `⌥`-click opens Overview first; disable it under **Settings › Shortcuts** if needed.
- Dragging a window to the very top edge may trigger Mission Control or system tiling; drop onto the Shelf before hitting the screen edge.
- Drag-to-swap, split-handle dragging, hiding, full-screen restoration, and multi-display behavior need broader hardware testing.

## Architecture

- `Sources/WorkspaceCore`: AppKit-free state model, BSP tree, deck stack, config, and geometry (`Tests/WorkspaceCoreTests`).
- `Sources/BetterStage/Platform`: Accessibility window tracking/placement, hotkeys, permissions, crash recovery, and settings storage (`Tests/BetterStageE2ETests`).
- `Sources/BetterStage/UI`: Menu bar indicator/panel, shelf, overview, deck band/fan, settings, and onboarding.
- `Sources/BetterStage/Coordinator+Stage.swift`: Gesture and drag-and-drop orchestration.
