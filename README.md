# Better Stage

English | [简体中文](README.zh-CN.md)

Native macOS workspace manager built with Liquid Glass. Arrange windows on your main display, switch from the bottom taskbar or top shelf, or hold `⌥` to preview every workspace in space.

[![Better Stage in 60 seconds: Liquid Glass workspaces, spatial overview, deck fan, compact shelf, and layouts](docs/promo.webp)](docs/promo.mp4)


## Features

- **Liquid Glass workspaces & taskbar**: Native `NSGlassEffectView` containers with live style, opacity, and depth controls. The bottom taskbar groups windows by app, cycles multi-window apps, switches workspaces/layouts, and dims inactive apps on request.
- **Spatial overview (`hold ⌥`)**: Live spatial mini-maps across Overview, Shelf, and the menu bar quick panel. Pick with `← → ↑ ↓` or pointer and release `⌥` to switch (`Esc` cancels).
- **Cards & Compact Shelf**: Hover the menu bar indicator (or pin it) to drop down **Cards** mini-maps or the slim `38pt` **Compact Capsule** bar; drag windows onto any item to move them across workspaces.
- **Three layouts per workspace**:
  - **Tiles** (default): BSP split along the longer edge; drag onto edges to split, center to swap, or divider gaps to resize (double-click to balance).
  - **Deck**: Stacked cards with peeking title tabs at top; click to focus, or fan out in 3D with edge-glow highlighting (`hold ⌃⌥` or menu panel) and browse with `↑ ↓`.
  - **Free**: Unmanaged window positions and sizes.
- **Settings, lifecycle & bilingual UI**: Sidebar Settings with live previews, drag-and-drop app routing, float rules, searchable shortcuts, and English / Simplified Chinese UI. Manages only the main display and restores windows on quit or crash relaunch.

## Install & Run

Requires macOS 26+ and Xcode 27 (Swift 6.2+).

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
./scripts/build-app.sh          # outputs dist/Better Stage.app
open "dist/Better Stage.app"
```

On first launch, grant **Accessibility** permission and turn off system **Stage Manager**. Signed builds (`SIGN_IDENTITY` / Apple Development) keep permissions across rebuilds; ad-hoc builds re-prompt.

Try on a simulated desktop without permissions (menu bar dots › Quit to exit):

```sh
swift run BetterStage --demo                          # optional: --tour, --cycle, --pinned, --compact-shelf
swift run BetterStage --demo --open overview          # or: deck, fan, shelf, panel, settings
swift run BetterStage --demo --style glass --theme dark
```

Tests: `swift test` (core) and `./scripts/e2e.sh` (real-window Accessibility tests).

## Shortcuts & Limitations

- Out of the box, only **hold `⌥`** (Overview) is active (`1s` hold delay avoids `⌥`-click conflicts). Under **Settings › Shortcuts**, enable **hold `⌃⌥`** to fan decks or bind workspace, move, focus/swap, layout, and split-ratio shortcuts.
- System Spaces, popovers, and child windows are not managed; dragging to the very top screen edge triggers Mission Control unless dropped onto the Shelf first.

## Architecture

- `Sources/WorkspaceCore`: AppKit-free state model, BSP tree, deck stack, config, and geometry (`Tests/WorkspaceCoreTests`).
- `Sources/BetterStage/Platform`: Accessibility tracking/placement, hotkeys, permissions, recovery, and settings (`Tests/BetterStageE2ETests`).
- `Sources/BetterStage/UI` & `Coordinator+Stage.swift`: Liquid Glass surfaces, menu bar panel, shelf, overview, deck fan, settings, and gesture orchestration.
