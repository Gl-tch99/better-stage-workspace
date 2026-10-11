# better-stage-workspace

面向 macOS 的独立工作区管理程序，结合多工作区快捷键切换与 Stage Manager 风格的可视化预览。

已有可运行实现（macOS 26+）：工作区模型、BSP 平铺与浮动布局、窗口停放、全局快捷键、应用归属与浮动规则、多显示器，以及带实时预览的 Liquid Glass sidebar。真实窗口控制与实时采集尚未在授权后的真机上完成验收，见下文“验证状态”。

整体布局铺满屏幕可见区域：左侧常驻 sidebar 展示本屏所有工作区的实时预览并高亮当前工作区；右侧窗口区默认用 BSP 平铺，可以按工作区切换成浮动布局。屏幕边缘、sidebar 与窗口区之间的 `outer` 间距和窗口之间的 `inner` 间距都可配置。全局工作区按显示器分配，各屏独立切换。

工作区按配置初始化，可命名或使用默认序号；快捷键可以切换工作区，把聚焦窗口送到其他工作区（停留原处或跟过去）。新窗口优先按应用归属规则分配，无规则时进入当前工作区。设计示意见 [ADR-0008](docs/decisions/0008-bsp-tiling-and-gaps.md)。

## 构建与运行

需要 Xcode 27（Swift 6.2+）。命令行工具自带的 Swift Testing 不可用时，用 `DEVELOPER_DIR` 指向 Xcode：

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
swift test                      # 核心模型测试
./scripts/build-app.sh          # 生成 dist/Better Stage.app
swift scripts/make-icon.swift   # 修改图标设计后重新生成 Support/AppIcon.icns
open "dist/Better Stage.app"
```

首次启动会请求“辅助功能”（管理窗口）和“屏幕录制”（实时预览）权限，并关闭系统“台前调度”后使用。ad-hoc 签名在每次重新构建后可能需要重新授权；设置 `SIGN_IDENTITY` 使用固定证书可以避免。

不授予任何权限也可以预览界面：

```sh
swift run BetterStage --demo                  # 模拟窗口与持续变化的内容，支持 BSP 与 ⌃⌥ 快捷键
swift run BetterStage --demo --cycle          # 每 1.2 秒自动切换，用于观察动画与性能
swift run BetterStage --demo --position top   # 顶部布局
```

## 配置

`~/.config/better-stage/config.json`，首次启动自动生成；保存后自动重新加载，菜单栏“重新加载配置”也可以手动触发。重新加载时已有的 BSP 树和布局模式保留，新的 gaps、默认模式和规则用于之后的操作。

```json
{
  "theme": "system",
  "dimInactiveWindows": true,
  "dimAmount": 0.25,
  "layout": { "default": "bsp" },
  "workspaces": [ { "name": "代码" }, { "name": "设计", "layout": "float" }, { "name": "资料", "display": "secondary" } ],
  "appRules": [ { "bundleId": "com.apple.dt.Xcode", "workspace": "代码", "follow": true } ],
  "floatRules": [ { "bundleId": "com.apple.systempreferences" }, { "bundleId": "com.tinyspeck.slackmacgap", "title": "Huddle" } ],
  "gaps": { "outer": 12, "inner": 8 },
  "sidebar": { "position": "left", "size": 212, "showWallpaper": true, "livePreview": true },
  "hotkeys": { "ctrl+alt+b": "balance", "alt+shift+cmd+1": "move-window-follow 代码", "ctrl+alt+r": "none" },
  "previewFPS": 8
}
```

- `theme`：`system`（默认，跟随系统）、`dark` 或 `light`，作用于 sidebar 和菜单。
- `dimInactiveWindows`：聚焦窗口所属的应用保持明亮，同屏其他应用的窗口变暗（默认开启）；其他显示器上以最近聚焦的应用为准。`dimAmount` 为变暗程度，范围 0.05–0.8，默认 0.25。遮罩不拦截点击。
- `layout`：`bsp` 或 `float`。`layout.default` 是全局默认值，`workspaces[].layout` 可以单独覆盖。
- `display`：`main`、`secondary`、从左到右的序号，或显示器名称的一部分。
- `appRules`：只决定应用新开窗口进入哪个工作区，之后仍可手动移走；`follow: true` 时切换过去。
- `floatRules`：匹配的窗口不参与平铺，浮动在平铺窗口之上；`title` 按“包含”匹配，不区分大小写。不可调整尺寸的窗口自动浮动。
- `gaps`：`outer` 是屏幕边缘、sidebar 与窗口区之间的距离，`inner` 是平铺窗口之间的距离，范围 0–64。
- `sidebar`：`position` 为 `left`（默认）、`right` 或 `top`，`size` 为宽度（顶部时为高度）。旧名 `strip` 仍可用。
- `sidebar.livePreview`：其他工作区的预览是否实时更新（默认 `true`）；关闭后只在离开工作区时拍一张，之后保持不变。当前工作区的卡片始终不采集，切走后再恢复；菜单栏菜单里的“实时预览”可以直接切换并写回配置。采集不可用时显示最近一张画面，见 [ADR-0009](docs/decisions/0009-preview-capture-policy.md)。
- `hotkeys` 合并到默认键位之上：同一组合键以配置为准，写 `"none"` 解绑。

命令与默认键位：

| 命令 | 默认键位 |
| --- | --- |
| `workspace <名称或序号>` | ⌥1–9 |
| `move-window <名称或序号>`（迁移后留在原处） | ⌥⇧1–9 |
| `move-window-follow <名称或序号>`（迁移后跟过去） | 未绑定 |
| `workspace-back-and-forth` / `workspace-next` / `workspace-prev` | ⌥⇥ / ⌥] / ⌥[ |
| `move-workspace-to-next-display` | ⌃⌥⌘→ |
| `focus left/down/up/right` | ⌃⌥ ←↓↑→，或 ⌃⌥ H/J/K/L |
| `swap left/down/up/right` | ⌃⌥⇧ ←↓↑→ |
| `resize grow` / `resize shrink`（当前拆分比例 ±5%） | ⌃⌥= / ⌃⌥- |
| `balance` / `rotate` | ⌃⌥0 / ⌃⌥R |
| `toggle-layout`（当前工作区 BSP ↔ 浮动） | ⌃⌥Space |
| `toggle-float`（聚焦窗口单独浮动或回到平铺） | ⌃⌥F |

鼠标：拖动平铺窗口落到另一个平铺窗口上会交换，落空会弹回原格子，拖到另一块屏会并入那里的当前工作区；拖动平铺窗口的边缘会移动对应的拆分线。应用的最小尺寸放不进格子时，窗口自动改为浮动并记入“配置提示”。

菜单栏菜单里可以直接切换“实时预览”“淡化其他应用窗口”和“主题”（写回配置文件，只改动这一项），以及“开机启动”（使用系统登录项，需要从应用包运行；若系统要求批准，会打开“系统设置 › 通用 › 登录项”）。

无效条目会被跳过，并列在菜单栏“配置提示”中。

开放问题采用的默认行为见 [ADR-0007](docs/decisions/0007-first-implementation-defaults.md)。

## 代码结构

- `Sources/WorkspaceCore`：不依赖 AppKit 的状态模型、BSP 树（`BSPTree.swift`）、配置解析、几何计算，由 `Tests/WorkspaceCoreTests` 覆盖验收场景。
- `Sources/BetterStage/Platform`：Accessibility 窗口跟踪与停放、全局快捷键、权限、恢复文件（含各工作区的布局和 BSP 树）、配置文件监听。
- `Sources/BetterStage/Preview`：ScreenCaptureKit 逐窗口采集，帧直接送入 Core Animation 图层。
- `Sources/BetterStage/UI`：各显示器的 sidebar（SwiftUI + Liquid Glass）。

## 验证状态

- 已验证：核心模型测试全部通过（含 BSP 树、布局切换、平铺命令、配置合并）；`--demo` 模式下 sidebar 渲染、实时帧管线与切换正常，release 构建在 8 个模拟窗口、8 fps、每 1.2 秒切换时 CPU 约 6–8%（BSP 之前的测量）。
- 未验证：授权后对真实应用的平铺放置、拖动交换与边缘调整、最小尺寸转浮动、窗口停放 / 恢复、外部激活跟随、ScreenCaptureKit 对停放窗口的持续采集、双屏行为。请按 [技术验证计划](docs/technical-feasibility.md) 的实验矩阵在本机确认。

## 设计文档

- [产品需求与验收场景](docs/product-requirements.md)
- [领域词汇与模型](docs/domain-model.md)
- [技术可行性与验证计划](docs/technical-feasibility.md)
- [建议的实现顺序](docs/implementation-plan.md)
- [ADR-0001：独立管理、自由布局与实时预览](docs/decisions/0001-standalone-floating-live-previews.md)
- [ADR-0002：各屏独立切换与预留空间](docs/decisions/0002-independent-displays-reserved-strip.md)
- [ADR-0003：全局工作区与逐窗口归属](docs/decisions/0003-global-workspaces-window-membership.md)
- [ADR-0004：焦点路由与外部激活](docs/decisions/0004-focus-routing-and-external-activation.md)
- [ADR-0005：首版范围与预览降级](docs/decisions/0005-first-version-scope-and-preview-fallback.md)
- [ADR-0006：工作区配置、快捷键迁移与应用归属](docs/decisions/0006-workspace-configuration-and-app-routing.md)
- [ADR-0007：首版实现采用的默认行为](docs/decisions/0007-first-implementation-defaults.md)
- [ADR-0008：BSP 平铺、按工作区切换布局与 gutter](docs/decisions/0008-bsp-tiling-and-gaps.md)
- [ADR-0009：预览采集策略与实时预览开关](docs/decisions/0009-preview-capture-policy.md)