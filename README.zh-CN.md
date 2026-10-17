# better-stage-workspace

[English](README.md) | 简体中文

把屏幕留给窗口的 macOS 工作区管理器。平时它只是菜单栏里的一排彩色小点；按住 ⌥ 看到所有工作区排成一排，松开就过去。

- **菜单栏小点**：每个点是一个工作区。当前的拉长并发光，有窗口的是实心点，空的是空心圈。
- **按住 ⌥ 显示总览**：所有工作区的实时预览排成一排，选中的那个被一束光照亮。用 ← → ↑ ↓ 或 ⌥N 选择，松开 ⌥ 切换，esc 取消。快速按 ⌥N 仍然直接切换。
- **按顺序切换**：离开的工作区往后退，新的从它所在的一侧滑进来，窗口在底下同时就位。
- **预览架**：鼠标指向小点，菜单栏下方落下一排预览。把窗口拖到屏幕顶部，放到某个预览上，就移到那个工作区。
- **三种布局**，可按工作区设置：平铺（默认）、牌组（窗口像一叠卡片叠在一起，后面每张牌的顶部都露出在最前面那张上方，写着标题）、自由。
- **用鼠标调整平铺**：把窗口拖到另一个窗口上，放在某一侧就从那一侧切开，放在中间就交换。拖动窗口之间的缝隙移动分割线，双击让两边一样大。
- **设置窗口**管理常用选项；把 App 拖到工作区上，它的新窗口就会打开到那里。
- **只管理主显示器**，副屏窗口保持原样。
- **界面语言**：英文（默认）和简体中文。

## 安装与运行

需要 macOS 26+ 和 Xcode 27（Swift 6.2+）。

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
./scripts/build-app.sh          # 生成 dist/Better Stage.app
open "dist/Better Stage.app"
```

首次启动会弹出引导窗口：授予“辅助功能”和“屏幕录制”权限，关闭系统“台前调度”，三步完成后窗口自动关闭。预览和切换动画需要“屏幕录制”权限，授权后需重新打开 Better Stage。ad-hoc 签名重新构建后可能要重新授权，设置 `SIGN_IDENTITY` 使用固定证书可避免。

不授权也能在模拟桌面上试用。模拟桌面会盖住整个屏幕，从菜单栏小点右键 › 退出即可关闭：

```sh
swift run BetterStage --demo                  # 模拟窗口，快捷键、总览、牌组、预览架都能用
swift run BetterStage --demo --tour           # 自动把每个手势演示一遍
swift run BetterStage --demo --cycle          # 每 1.6 秒自动切换工作区
swift run BetterStage --demo --pinned         # 固定显示预览架
swift run BetterStage --demo --open overview  # 直接打开某个界面：overview、fan、shelf、panel 或 settings
```

测试：`swift test` 运行核心模型测试；`./scripts/e2e.sh` 用真实窗口做端到端测试（终端需有辅助功能权限）。

## 手势与默认键位

| 键位 | 命令 | 作用 |
| --- | --- | --- |
| 按住 ⌥ | | 总览：← → ↑ ↓ 或 ⌥N 选择，松开 ⌥ 前往，esc 取消 |
| 按住 ⌃⌥ | | 在牌组里展开；↑ ↓ 挑选，松开把它放到最前 |
| ⌥1 – ⌥9 | `workspace <N>` | 切换到第 N 个工作区 |
| ⌥⇧1 – ⌥⇧9 | `move-window <N>` | 把聚焦窗口移到第 N 个工作区，自己留在原处 |
| ⌥⇥ | `workspace-back-and-forth` | 回到上一个工作区 |
| ⌥] / ⌥[ | `workspace-next` / `workspace-prev` | 下一个 / 上一个工作区 |
| ⌃⌥←↓↑→ 或 ⌃⌥H J K L | `focus left/down/up/right` | 按方向切换焦点；在牌组里按 ↑ ↓ 展开并翻看 |
| ⌃⌥⇧←↓↑→ | `swap left/down/up/right` | 与该方向的窗口交换 |
| ⌃⌥= / ⌃⌥- | `resize grow` / `resize shrink` | 当前分割比例 ±5% |
| ⌃⌥0 | `balance` | 均分所有分割 |
| ⌃⌥R | `rotate` | 聚焦窗口所在子树旋转 90° |
| ⌃⌥Space | `toggle-layout` | 切换布局：平铺 → 牌组 → 自由 |
| ⌃⌥F | `toggle-float` | 聚焦窗口在浮动与平铺之间切换 |

另有两个默认未绑定的命令：`move-window-follow <名称或序号>`（移过去并跟过去）、`layout tiles/deck/free`（直接指定布局）。

`swap`、`resize`、`balance`、`rotate` 只作用于平铺布局；超出工作区数量的 ⌥N 键位不生效。按住 ⌥ 0.2 秒后才显示总览，所以快速输入的 ⌥ 组合键不会触发；可用 `"overviewKey": "off"` 关闭。

## 配置

常用选项在设置窗口里（点菜单栏小点 › 设置…）。所有设置都保存在 `~/.config/better-stage/config.json`，首次启动自动生成，保存后自动重新加载。所有字段均可省略；无效条目会被跳过，并列在设置窗口的“配置提示”里。

```json
{
  "language": "zh",
  "theme": "system",
  "overviewKey": "option",
  "dimInactiveWindows": true,
  "dimAmount": 0.18,
  "layout": { "default": "tiles" },
  "workspaces": [
    { "name": "代码", "color": "#4A8DFF" },
    { "name": "设计", "layout": "free" },
    { "name": "资料", "layout": "deck" },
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
  "shelf": { "pinned": false, "height": 150, "showWallpaper": true, "livePreview": true },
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
| `language` | `en` / `zh` | `en` | 界面语言 |
| `theme` | `system` / `dark` / `light` | `system` | 预览架、面板和设置的外观；总览始终是深色 |
| `overviewKey` | `option` / `off` | `option` | 按住 ⌥ 显示所有工作区 |
| `dimInactiveWindows` | bool | `true` | 调暗聚焦应用以外的窗口 |
| `dimAmount` | 0.05–0.8 | `0.18` | 调暗程度 |
| `layout.default` | `tiles` / `deck` / `free` | `tiles` | 默认布局（`bsp`、`stack`、`float` 仍然可用） |
| `workspaces` | 数组 | 5 个未命名工作区 | 按顺序编号；`name` 可在规则和命令中引用，`layout` 覆盖默认布局，`color`（`#RRGGBB`）是它的小点和高亮颜色 |
| `appRules` | 数组 | 无 | 该应用的新窗口进入 `workspace`；`follow: true` 时跟过去 |
| `floatRules` | 数组 | 无 | 匹配 `bundleId`（及可选的标题子串 `title`）的窗口浮动 |
| `gaps.outer` / `gaps.inner` | 0–64 | `12` / `8` | 窗口区外边距 / 平铺窗口间距 |
| `shelf.pinned` | bool | `false` | 预览架常驻菜单栏下方，窗口从它下面开始 |
| `shelf.height` | 96–320 | `150` | 预览架高度 |
| `shelf.showWallpaper` | bool | `true` | 预览中绘制桌面壁纸 |
| `shelf.livePreview` | bool | `true` | 显示时实时更新预览；关闭后只保留静态画面 |
| `hotkeys` | 对象 | 默认键位 | 见下文 |
| `previewFPS` | 1–15 | `8` | 预览最高帧率 |

超出范围的数值会取最近的边界。旧版本的 `sidebar` 设置仍会用于 `showWallpaper` 和 `livePreview`，位置和大小不再生效。Bundle ID 可用 `osascript -e 'id of app "Xcode"'` 查询。无法调整大小的窗口自动浮动。

### 自定义快捷键

`hotkeys` 写成 `"组合键": "命令"`，与默认键位合并：

- 同一组合键以配置为准；命令写 `"none"` 表示取消该组合键。
- 一旦给某个命令绑定了组合键，它的默认组合键全部释放（上例中 `balance` 不再占用 ⌃⌥0）。

组合键用 `+` 连接，至少包含一个修饰键：

- 修饰键：`ctrl`、`alt`（`opt`）、`shift`、`cmd`，或符号 `⌃⌥⇧⌘`。
- 按键：字母、数字、`- = [ ] ; ' , . / \` 和反引号、`left` `right` `up` `down`、`tab` `space` `return` `delete` `escape`、`f1`–`f12`。按键以美式键盘布局为准，加号写作 `=`。

## 使用

- **牌组**：最前面的窗口占满窗口区域，上方是一条层叠带，后面每张牌的顶部都露出来，一张比一张高一点、窄一点，写着 App 和窗口标题；点一下就把那张放到最前。按住 ⌃⌥ 时背景压暗，牌组像扇子一样展开，前台窗口在中间；↑ ↓（或点击）把另一张转到中间，松开 ⌃⌥ 就把它放到最前；esc 取消。预览架和总览里，牌组画成一小叠。用 ⌘Tab 切到牌组里的窗口也会把它放到最前。
- **移动窗口**：拖住窗口标题栏到屏幕顶部，预览架落下，放到某个预览上。也可以右键预览 › 将当前窗口移到这里。
- **平铺**：把窗口拖到另一个窗口上，放在哪一侧就从哪一侧切开，放在中间就交换。拖动窗口缝隙里出现的手柄移动分割线，双击让两边一样大。拖动窗口边缘也会移动分割线。
- **菜单栏**：点击小点打开面板（工作区、当前工作区布局、调暗、实时预览、设置）；右键打开配置文件、重新加载、登录时启动和退出。
- **副屏**：把窗口拖到副屏即不再管理；拖回主屏后加入当前工作区。
- **隐藏与全屏**：⌘H 隐藏或原生全屏的窗口让出格子，恢复后重新加入。
- **窗口恢复**：非活动工作区的窗口停放在屏幕角落，退出时全部放回；崩溃后下次启动会从 `~/Library/Application Support/BetterStage/recovery.json` 恢复。

## 限制

- 不管理系统 Spaces、原生全屏窗口所在的 Space、弹出框和子窗口；系统“台前调度”须关闭。
- 切换动画、总览和牌组展开都用窗口预览绘制，需要“屏幕录制”权限；没有权限时直接切换。
- 按住 ⌥ 是全局监听，按键仍会传给当前应用。点击鼠标或输入按键会取消尚未触发的总览，但如果先按住 ⌥ 超过 0.2 秒再 ⌥-点击，会先打开总览；如有干扰，设置 `"overviewKey": "off"`。
- 把窗口拖到屏幕最顶边可能同时触发系统的调度中心或窗口平铺手势；在碰到顶边前放到预览架上即可。
- 拖拽交换、放置区、分割线手柄、隐藏与全屏、从副屏接管等尚未在真机上完整测试。

## 代码结构

- `Sources/WorkspaceCore`：不依赖 AppKit 的状态模型、BSP 树、牌组、配置解析与写回、几何和采集计划，由 `Tests/WorkspaceCoreTests` 覆盖。
- `Sources/BetterStage/Platform`：辅助功能窗口追踪与放置、全局快捷键和修饰键监听、权限、恢复文件与配置监听；`Tests/BetterStageE2ETests` 做端到端放置验证。
- `Sources/BetterStage/Preview`：ScreenCaptureKit 窗口采集，以及切换盖板用的整屏截图。
- `Sources/BetterStage/UI`：菜单栏小点和面板、预览架、总览、切换盖板、牌组展开、拖放反馈、设置和首次引导（SwiftUI、Core Animation 与 Liquid Glass）。
- `Sources/BetterStage/Coordinator+Stage.swift`：手势、盖板和拖放如何驱动状态。
