# better-stage-workspace

macOS 工作区管理器：多工作区快捷键切换 + Stage Manager 风格的实时预览 sidebar。

- 只管理主显示器：sidebar 显示在主显示器上，实时预览所有工作区并高亮当前工作区；副屏上的窗口不受管理。
- 窗口区默认 BSP 平铺（交替分割：新窗口把最近聚焦的平铺窗口的格子对半分，方向与该格子所在的拆分相反，第一次沿窗口区的长边；新窗口直接放进分出的那一半），可按工作区切换为层叠布局（窗口叠成一摞，用快捷键上下翻动）或浮动布局；间距可配置。
- 快捷键切换工作区、迁移窗口；按应用规则分配新窗口；浮动规则排除不适合平铺的窗口。

## 安装与运行

需要 macOS 26+ 和 Xcode 27（Swift 6.2+）。

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
./scripts/build-app.sh          # 生成 dist/Better Stage.app
open "dist/Better Stage.app"
swift test                      # 运行核心模型测试
./scripts/e2e.sh                # 端到端放置测试：辅助应用在主屏上开真实窗口，需要终端有辅助功能权限
```

首次启动需授予“辅助功能”（管理窗口）和“屏幕录制”（实时预览）权限，并关闭系统“台前调度”。ad-hoc 签名每次重新构建后可能要重新授权，设置 `SIGN_IDENTITY` 使用固定证书可避免。

不授予权限也可以用模拟窗口预览界面：

```sh
swift run BetterStage --demo                  # 模拟窗口，支持 BSP、层叠与全部快捷键
swift run BetterStage --demo --cycle          # 每 1.2 秒自动切换工作区
swift run BetterStage --demo --position top   # sidebar 放在顶部
```

## 配置

配置文件：`~/.config/better-stage/config.json`。首次启动自动生成示例；保存后自动重新加载，也可用菜单栏“重新加载配置”。所有字段均可省略，省略即用默认值；无效条目会被跳过并列在菜单栏“配置提示”中。

重新加载时，已有工作区的 BSP 树、层叠顺序和布局模式保持不变，新的间距、默认布局和规则用于之后的操作。

### 完整示例

```json
{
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

### 字段一览

| 字段 | 类型 | 默认值 | 说明 |
| --- | --- | --- | --- |
| `theme` | `system` / `dark` / `light` | `system` | sidebar 与菜单的外观 |
| `dimInactiveWindows` | bool | `true` | 同屏非聚焦应用的窗口变暗 |
| `dimAmount` | 0.05–0.8 | `0.25` | 变暗程度 |
| `layout.default` | `bsp` / `stack` / `float` | `bsp` | 工作区的默认布局 |
| `workspaces` | 数组 | 5 个未命名工作区 | 见下文 |
| `appRules` | 数组 | 无 | 新窗口归属规则，见下文 |
| `floatRules` | 数组 | 无 | 不参与平铺的窗口，见下文 |
| `gaps.outer` | 0–64 | `12` | 屏幕可见区域边缘、sidebar、窗口区之间的距离 |
| `gaps.inner` | 0–64 | `8` | 相邻平铺窗口之间的距离 |
| `sidebar.position` | `left` / `right` / `top` | `left` | sidebar 位置 |
| `sidebar.size` | 96–480 | `212`（顶部为 `150`） | 宽度；位于顶部时为高度 |
| `sidebar.showWallpaper` | bool | `true` | 预览卡片是否绘制桌面背景 |
| `sidebar.livePreview` | bool | `true` | 其他工作区的预览是否实时更新 |
| `hotkeys` | 对象 | 见默认键位 | 合并到默认键位之上，已配置命令的默认键位会释放，见下文 |
| `previewFPS` | 1–15 | `8` | 实时预览帧率上限 |

数值超出范围时取最近的边界值。旧字段名 `strip` 仍可代替 `sidebar`，但会在“配置提示”里提示改名。

### `workspaces`

按数组顺序创建工作区，序号从 1 开始。每项可选：

- `name`：显示名称，也可在规则和命令中引用。省略时显示序号。名称重复、或与其他工作区的序号冲突（例如第 3 个叫 `"1"`）时改用序号。
- `layout`：`bsp`、`stack` 或 `float`，覆盖 `layout.default`。运行中可用 `layout` 命令、`toggle-layout` 或菜单栏切换。

所有工作区都在主显示器上。旧版本的 `display` 字段已不再支持，写了会被忽略并在“配置提示”中提示。

### `appRules`

决定应用**新打开的窗口**进入哪个工作区；之后仍可手动迁走，启动时已存在的窗口不受影响。没有匹配规则的新窗口进入当前工作区。

- `bundleId`：应用的 Bundle ID，可用 `osascript -e 'id of app "Xcode"'` 查询。
- `workspace`：工作区名称或序号。
- `follow`：默认 `false`，新窗口被送到其他工作区时不切换；为 `true` 时切换过去。

### `floatRules`

匹配的窗口不参与平铺，浮动在平铺窗口之上。

- `bundleId`：必填。
- `title`：可选，窗口标题包含该文本即匹配（不区分大小写）；省略则匹配该应用的所有窗口。

不可调整尺寸的窗口自动浮动。

应用最小尺寸放不进格子时，窗口不会转为浮动，仍留在当前工作区的布局中：BSP 布局记下它的最小尺寸并移动拆分线，从相邻窗口让出空间（相邻窗口各自已知的最小尺寸、以及每侧至少 10% 的份额会保留）；双方的最小尺寸加起来仍放不下时按比例分摊不足部分。仍放不下（或在层叠布局中超出窗口区）时，窗口保持应用要求的尺寸停在格子上，可能盖住一部分相邻窗口，不会被反复拉回。只有应用对多次放置都回以同一个更大的尺寸（约 1 秒）才算放不进；应用忙、尚未完成调整或把窗口挪回原位时会重新放置。

### 层叠布局（`stack`）

工作区的平铺窗口叠成一摞卡片，一次只看最前面的一张：

- 最前面的窗口占满窗口区，只在顶部让出一条卡片带：后面的窗口像一摞卡片从它背后露出上沿，越深越窄、越靠上，显示应用图标和窗口标题。最多露出 3 张，更深的在最上面一张上记作“+N”。只有一个窗口时没有卡片带，窗口占满整个窗口区。
- 后面的窗口停放在屏幕角落，预览照常采集。
- `focus up`（⌃⌥↑ 或 ⌃⌥K）把紧贴在后面的那张翻到最前，原来最前面的放到最后；`focus down`（⌃⌥↓ 或 ⌃⌥J）反向翻，把最后一张翻回最前。一直按同一个方向会轮流经过每个窗口。最近一张卡片上显示 `focus up` 的快捷键，改了键位也会跟着变。
- 点击卡片带中的某一张、或用 ⌘Tab / 程序坞激活后面的窗口，会把它转到最前，其他卡片保持原来的循环顺序。
- 新窗口放在最前面；关闭最前面的窗口后，后面一张接上来。
- 浮动窗口不进入这一摞，照常浮在上面。

### `sidebar.livePreview`

- 开启：其他工作区的预览持续实时更新。
- 关闭：工作区离开屏幕时拍一张画面，之后保持不变，节省采集资源。

当前工作区的卡片始终不采集（窗口就在屏幕上），切走后再恢复。采集失败时卡片保留最近一张画面，从未采集过的窗口显示应用图标。菜单栏“实时预览”可直接切换并写回配置。

### `hotkeys`

格式为 `"组合键": "命令"`，合并到默认键位之上：同一组合键以配置为准，命令写 `"none"` 表示解绑默认键位。为某个命令配置了键位后，该命令的默认键位全部释放（例如 `"ctrl+alt+b": "balance"` 会让 ⌃⌥0 不再绑定；`"cmd+alt+h": "focus left"` 同时释放 ⌃⌥← 和 ⌃⌥H）。命令按解析结果比较，`workspace 代码` 与 `workspace 1` 视为同一命令；无效命令和 `"none"` 不释放任何命令的默认键位。

**组合键写法**：修饰键与按键用 `+` 连接，至少包含一个修饰键。

- 修饰键：`ctrl` / `control`、`alt` / `opt` / `option`、`shift`、`cmd` / `command`，也可写符号 `⌃⌥⇧⌘`（如 `⌥⇧tab`）。
- 按键：字母、数字、符号 `-` `=` `[` `]` `;` `'` `,` `.` `/` `\` 和反引号、`left` `right` `up` `down`、`tab` `space` `return` `delete` `escape`、`f1`–`f12`。加号键请写 `=`。按键位置按美式 ANSI 布局识别。

**命令与默认键位**：

| 命令 | 作用 | 默认键位 |
| --- | --- | --- |
| `workspace <名称或序号>` | 切换到工作区 | ⌥1–9 |
| `move-window <名称或序号>` | 把聚焦窗口移过去，自己留在原处 | ⌥⇧1–9 |
| `move-window-follow <名称或序号>` | 把聚焦窗口移过去并跟过去 | 未绑定 |
| `workspace-back-and-forth` | 回到上一个工作区 | ⌥⇥ |
| `workspace-next` / `workspace-prev` | 下一个 / 上一个工作区 | ⌥] / ⌥[ |
| `focus left/down/up/right` | 按方向切换焦点；层叠布局中 up / down 翻动 | ⌃⌥ ←↓↑→，或 ⌃⌥ H/J/K/L |
| `swap left/down/up/right` | 与该方向的平铺窗口交换 | ⌃⌥⇧ ←↓↑→ |
| `resize grow` / `resize shrink` | 当前拆分比例 ±5% | ⌃⌥= / ⌃⌥- |
| `balance` | 均分所有拆分 | ⌃⌥0 |
| `rotate` | 聚焦窗口所在子树旋转 90° | ⌃⌥R |
| `layout bsp/stack/float` | 当前工作区改用指定布局 | 未绑定 |
| `toggle-layout` | 当前工作区依次切换到下一种布局：BSP → 层叠 → 浮动 → BSP | ⌃⌥Space |
| `toggle-float` | 聚焦窗口单独浮动 / 回到平铺 | ⌃⌥F |

`swap`、`resize`、`balance`、`rotate` 只作用于 BSP 平铺窗口，层叠布局中不做任何事；浮动布局下 `focus` 按窗口中心找最近的邻居。超出工作区数量的默认 ⌥N 键位会被忽略。

## 其他交互

- **鼠标**：拖动平铺窗口落到另一个平铺窗口上会交换，落空则弹回原格子；拖动平铺窗口的边缘只移动被拖动那条边的拆分线。只有在窗口上（或其边缘附近）按下的鼠标才算拖动，应用自己挪动窗口不会被当成拖动。
- **副屏**：只管理主显示器。启动时位于副屏的窗口、在副屏上新开的窗口都保持原样；把窗口拖到副屏即脱离管理，留在原处；把副屏窗口拖到主屏（或副屏断开、窗口被移到主屏）后，它加入主屏的当前工作区。
- **布局保持**：每次放置后都会回读窗口位置，应用没跟上、把窗口挪回原位或之后自己移动窗口时会重新放回格子（同一窗口 10 秒内最多纠正 3 次，避免与不断调整尺寸的应用拉锯）；停放的窗口被移回屏幕时会重新停放。关闭的窗口即使漏发通知也会被定期清理，不留空格子。
- **隐藏与全屏**：应用被隐藏（⌘H）或窗口进入原生全屏时，它的格子让给其他窗口；恢复显示或退出全屏后重新插入布局。
- **浮动提示**：BSP 或层叠布局的工作区里有浮动窗口时，sidebar 卡片名称右侧显示橙色的浮动图标和窗口数。浮动窗口不占格子，新窗口不会与它分屏；悬停可看到是哪些应用，聚焦它后按 `toggle-float`（⌃⌥F）回到平铺。浮动状态记在恢复文件里，重新启动后保持不变。
- **菜单栏**：可切换当前工作区的布局、“实时预览”“淡化其他应用窗口”“主题”（只改写配置中的对应一项）和“开机启动”（需从应用包运行），以及重新加载配置、查看配置提示、“恢复所有窗口并退出”。
- **窗口恢复**：非当前工作区的窗口被停放在屏幕角落。正常退出时会全部放回；工作区归属、BSP 树和层叠顺序运行中持续写入 `~/Library/Application Support/BetterStage/recovery.json`，崩溃后重新启动可据此恢复。

## 限制与验证状态

- 原生全屏窗口只让出格子，不管理它所在的 Space；不处理系统 Spaces、弹窗与子窗口；需要关闭系统“台前调度”。
- 已验证：核心模型测试全部通过；`--demo` 下 sidebar 渲染、实时帧管线与切换正常；端到端测试（`scripts/e2e.sh`）用真实窗口验证了放置、回读重试、最小尺寸判定、字符网格、无响应应用、连续放置只执行最后一次、停放与纠正次数上限，以及层叠布局下翻动、关闭最前窗口时的显示与停放。
- 尚未在授权后的真机上完整验收：拖动交换与边缘调整、隐藏应用与原生全屏、停放窗口的持续采集、副屏窗口的脱离与接管，以及层叠布局在完整应用中的使用（卡片带点击、⌘Tab）。
- 层叠布局的卡片带由 Better Stage 绘制，不是真实窗口的边缘：macOS 激活应用时会把它的所有窗口一起提到前面，无法可靠地让不同应用的真实窗口交错叠放。

## 代码结构

- `Sources/WorkspaceCore`：不依赖 AppKit 的状态模型、BSP 树、层叠（`WindowStack`）、配置解析与几何计算，由 `Tests/WorkspaceCoreTests` 覆盖。
- `Sources/BetterStage/Platform`：Accessibility 窗口跟踪、放置与回读校验（`PlacementSupervisor`）、全局快捷键、权限、恢复文件、配置监听。`Tests/BetterStageE2ETests` 用 `Tests/E2EWindowHost` 的真实窗口端到端验证放置。
- `Sources/BetterStage/Preview`：ScreenCaptureKit 逐窗口采集。
- `Sources/BetterStage/UI`：主显示器的 sidebar（SwiftUI + Liquid Glass）和层叠布局的卡片带（`StackBand`）。
