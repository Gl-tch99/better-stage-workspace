# better-stage-workspace

[English](README.md) | 简体中文

macOS 工作区管理器：用快捷键切换多个工作区，侧栏以 Stage Manager 的方式实时预览每个工作区。

- **只管理主显示器**，副屏窗口保持原样。
- **三种布局**，可按工作区设置：BSP 平铺（默认）、层叠（窗口叠成一摞，用快捷键翻动）、浮动。
- **规则**：按应用把新窗口分到指定工作区；指定不参与平铺的窗口。
- **界面语言**：英文（默认）和简体中文，可在菜单栏“语言”中切换。

## 安装与运行

需要 macOS 26+ 和 Xcode 27（Swift 6.2+）。

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
./scripts/build-app.sh          # 生成 dist/Better Stage.app
open "dist/Better Stage.app"
```

首次启动需授予“辅助功能”和“屏幕录制”权限，并关闭系统“台前调度”。ad-hoc 签名重新构建后可能要重新授权，设置 `SIGN_IDENTITY` 使用固定证书可避免。

不授权也能用模拟窗口试用：

```sh
swift run BetterStage --demo                  # 模拟窗口，支持全部布局与快捷键
swift run BetterStage --demo --cycle          # 每 1.2 秒自动切换工作区
swift run BetterStage --demo --position top   # 侧栏放在顶部
```

测试：`swift test` 运行核心模型测试；`./scripts/e2e.sh` 用真实窗口做端到端测试（终端需有辅助功能权限）。

## 默认键位

| 键位 | 命令 | 作用 |
| --- | --- | --- |
| ⌥1 – ⌥9 | `workspace <N>` | 切换到第 N 个工作区 |
| ⌥⇧1 – ⌥⇧9 | `move-window <N>` | 把聚焦窗口移到第 N 个工作区，自己留在原处 |
| ⌥⇥ | `workspace-back-and-forth` | 回到上一个工作区 |
| ⌥] / ⌥[ | `workspace-next` / `workspace-prev` | 下一个 / 上一个工作区 |
| ⌃⌥←↓↑→ 或 ⌃⌥H J K L | `focus left/down/up/right` | 按方向切换焦点；层叠布局中 ↑ ↓ 翻动 |
| ⌃⌥⇧←↓↑→ | `swap left/down/up/right` | 与该方向的窗口交换 |
| ⌃⌥= / ⌃⌥- | `resize grow` / `resize shrink` | 当前拆分比例 ±5% |
| ⌃⌥0 | `balance` | 均分所有拆分 |
| ⌃⌥R | `rotate` | 聚焦窗口所在子树旋转 90° |
| ⌃⌥Space | `toggle-layout` | 切换布局：BSP → 层叠 → 浮动 |
| ⌃⌥F | `toggle-float` | 聚焦窗口在浮动与平铺之间切换 |

另有两个默认未绑定的命令：`move-window-follow <名称或序号>`（移过去并跟过去）、`layout bsp/stack/float`（直接指定布局）。

`swap`、`resize`、`balance`、`rotate` 只作用于 BSP 布局；超出工作区数量的 ⌥N 键位不生效。

## 配置

配置文件 `~/.config/better-stage/config.json`，首次启动自动生成，保存后自动重新加载。所有字段均可省略；无效条目会被跳过，并列在菜单栏的“配置提示”里。

```json
{
  "language": "zh",
  "theme": "system",
  "dimInactiveWindows": true,
  "dimAmount": 0.25,
  "layout": { "default": "bsp" },
  "workspaces": [
    { "name": "代码" },
    { "name": "设计", "layout": "float" },
    { "name": "资料", "layout": "stack" },
    { },
    { }
  ],
  "appRules": [
    { "bundleId": "com.apple.dt.Xcode", "workspace": "代码", "follow": true },
    { "bundleId": "com.apple.Safari", "workspace": "资料" }
  ],
  "floatRules": [
    { "bundleId": "com.apple.systempreferences" },
    { "bundleId": "com.tinyspeck.slackmacgap", "title": "Huddle" }
  ],
  "gaps": { "outer": 12, "inner": 8 },
  "sidebar": { "position": "left", "size": 212, "showWallpaper": true, "livePreview": true },
  "hotkeys": {
    "ctrl+alt+b": "balance",
    "alt+shift+cmd+1": "move-window-follow 代码",
    "ctrl+alt+r": "none"
  },
  "previewFPS": 8
}
```

| 字段 | 取值 | 默认 | 说明 |
| --- | --- | --- | --- |
| `language` | `en` / `zh` | `en` | 界面语言（菜单、侧栏、配置提示） |
| `theme` | `system` / `dark` / `light` | `system` | 外观 |
| `dimInactiveWindows` | bool | `true` | 调暗聚焦应用以外的窗口 |
| `dimAmount` | 0.05–0.8 | `0.25` | 调暗程度 |
| `layout.default` | `bsp` / `stack` / `float` | `bsp` | 默认布局 |
| `workspaces` | 数组 | 5 个未命名工作区 | 按顺序编号；`name` 可在规则和命令中引用，`layout` 覆盖默认布局 |
| `appRules` | 数组 | 无 | 应用新开的窗口进入 `workspace`；`follow: true` 时跟过去 |
| `floatRules` | 数组 | 无 | 匹配 `bundleId`（及可选的标题片段 `title`）的窗口浮动 |
| `gaps.outer` / `gaps.inner` | 0–64 | `12` / `8` | 外边距 / 窗口间距 |
| `sidebar.position` | `left` / `right` / `top` | `left` | 侧栏位置 |
| `sidebar.size` | 96–480 | `212`（顶部 `150`） | 侧栏宽度（顶部时为高度） |
| `sidebar.showWallpaper` | bool | `true` | 预览卡片绘制桌面背景 |
| `sidebar.livePreview` | bool | `true` | 其他工作区持续实时预览；关闭后停在离开时的画面 |
| `hotkeys` | 对象 | 默认键位 | 见下文 |
| `previewFPS` | 1–15 | `8` | 预览帧率上限 |

数值超出范围时取最近的边界。Bundle ID 可用 `osascript -e 'id of app "Xcode"'` 查询。不可调整尺寸的窗口自动浮动。

### 自定义键位

`hotkeys` 的格式是 `"组合键": "命令"`，合并到默认键位之上：

- 同一组合键以配置为准；命令写 `"none"` 即解绑。
- 为某个命令配置了键位后，它的默认键位全部释放（例如上例的 `balance` 不再占用 ⌃⌥0）。

组合键用 `+` 连接，至少一个修饰键：

- 修饰键：`ctrl`、`alt`（`opt`）、`shift`、`cmd`，或符号 `⌃⌥⇧⌘`。
- 按键：字母、数字、`- = [ ] ; ' , . / \` 和反引号、`left` `right` `up` `down`、`tab` `space` `return` `delete` `escape`、`f1`–`f12`。按美式键盘布局识别，加号键写 `=`。

## 使用

- **层叠布局**：最前面的窗口占满窗口区，后面的窗口在顶部露出卡片（最多 3 张，其余记作“+N”）。⌃⌥↑ / ⌃⌥↓ 翻动；点击卡片或用 ⌘Tab 激活某个窗口会把它翻到最前。
- **鼠标**：把平铺窗口拖到另一个窗口上即交换，拖动窗口边缘调整拆分。
- **副屏**：窗口拖到副屏即脱离管理；拖回主屏后加入当前工作区。
- **隐藏与全屏**：⌘H 隐藏或原生全屏的窗口让出格子，恢复后重新加入。
- **浮动标记**：平铺工作区里有浮动窗口时，侧栏卡片上显示橙色图标和数量。
- **菜单栏**：切换工作区和布局、实时预览、调暗、外观、语言、登录时启动，打开或重新加载配置。
- **窗口恢复**：非当前工作区的窗口停放在屏幕角落，退出时全部放回；崩溃后重新启动会从 `~/Library/Application Support/BetterStage/recovery.json` 恢复。

## 限制

- 不管理系统 Spaces、原生全屏所在的 Space、弹窗与子窗口；需关闭系统“台前调度”。
- 层叠布局的卡片由 Better Stage 绘制，不是真实窗口：macOS 激活应用时会把它的所有窗口一起提前，无法让不同应用的窗口交错叠放。
- 拖动交换、隐藏与全屏、副屏接管、层叠布局的点击与 ⌘Tab 尚未在真机上完整验收。

## 代码结构

- `Sources/WorkspaceCore`：不依赖 AppKit 的状态模型、BSP 树、层叠、配置解析与几何计算，由 `Tests/WorkspaceCoreTests` 覆盖。
- `Sources/BetterStage/Platform`：Accessibility 窗口跟踪与放置、全局快捷键、权限、恢复文件、配置监听；`Tests/BetterStageE2ETests` 端到端验证放置。
- `Sources/BetterStage/Preview`：ScreenCaptureKit 窗口采集。
- `Sources/BetterStage/UI`：侧栏（SwiftUI + Liquid Glass）与层叠卡片带。
