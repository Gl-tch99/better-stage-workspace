# Better Stage

[English](README.md) | 简体中文

基于原生 Liquid Glass 的 macOS 主屏工作区管理工具。在底栏聚焦程序、从顶部预览架跨区拖放，或长按 `⌥` 呼出空间总览并松开直达。

[![60 秒了解 Better Stage：Liquid Glass 工作区、空间总览、牌组展开、紧凑预览架与布局](docs/promo.webp)](docs/promo.mp4)


## 功能亮点

- **原生 Liquid Glass 工作区与底栏**：基于 `NSGlassEffectView` 的工作区容器，支持实时调节质感样式、不透明度与深度；底部任务栏按 App 聚合窗格，支持聚焦、多窗口轮换、布局切换与非焦点调暗。
- **空间总览（长按 `⌥`）**：总览、预览架与菜单栏面板均内置实时空间缩略图；用 `← → ↑ ↓` 或指针选择，松开 `⌥` 切换（`Esc` 取消）。
- **卡片 / 紧凑胶囊双模式预览架**：悬停菜单栏指示器即可落下（也支持常驻固定），可在 **卡片缩略图** 与纤薄 `38pt` **紧凑胶囊** 之间实时切换，拖放窗口即可跨区归位。
- **每区独立三种布局**：
  - **平铺**（默认）：沿长边做 BSP 切分；拖到窗口边缘切分、拖到中央交换、拖动间隙调比例（双击均分）。
  - **牌组**：窗口叠放并在顶部露出标题边缘，点按置前；也可从面板或长按 `⌃⌥` 3D 扇形展开，选中卡牌带边缘辉光，按 `↑ ↓` 翻看。
  - **自由**：保留窗口原有位置与大小。
- **设置、窗口恢复与双语界面**：侧边栏设置支持实时预览、拖入 App 分配工作区、浮动规则、快捷键检索及中英文切换；仅接管主屏，退出或异常重启自动恢复窗口。

## 安装与运行

需要 macOS 26+ 与 Xcode 27（Swift 6.2+）。

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
./scripts/build-app.sh          # 生成 dist/Better Stage.app
open "dist/Better Stage.app"
```

首次启动请授予**辅助功能**权限并关闭系统**台前调度**。使用 Apple Development 证书（或 `SIGN_IDENTITY`）签名可在重编后保留权限；ad-hoc 签名每次重编需重新授权。

无需权限在模拟桌面试用（右键菜单栏指示器 › 退出）：

```sh
swift run BetterStage --demo                          # 可选：--tour、--cycle、--pinned、--compact-shelf
swift run BetterStage --demo --open overview          # 或：deck、fan、shelf、panel、settings
swift run BetterStage --demo --style glass --theme dark
```

测试：`swift test`（核心单元测试）与 `./scripts/e2e.sh`（真实窗口辅助功能端到端测试）。

## 快捷键与限制

- 默认仅启用**长按 `⌥`**（总览，`1 秒` 延迟避免误触 `⌥`-点击）。可在 **设置 › 快捷键** 开启**长按 `⌃⌥`** 展开牌组，并绑定工作区、移动、聚焦/交换、布局与分割比例快捷键。
- 不管理系统 Spaces、弹出框与子窗口；拖到屏幕最顶边会触发调度中心，请在触顶前放到预览架上。

## 代码结构

- `Sources/WorkspaceCore`：不依赖 AppKit 的状态模型、BSP 树、牌组、配置与几何计算（`Tests/WorkspaceCoreTests`）。
- `Sources/BetterStage/Platform`：辅助功能追踪与放置、快捷键、权限、恢复与设置存储（`Tests/BetterStageE2ETests`）。
- `Sources/BetterStage/UI` 与 `Coordinator+Stage.swift`：Liquid Glass 界面、菜单栏面板、预览架、总览、牌组展开、设置与手势编排。
