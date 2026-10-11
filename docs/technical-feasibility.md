# 实时工作区预览：可行性与验证计划

状态：完成文档及源码调研；尚未运行原型、窗口控制、授权或性能实验。以下区分官方行为、候选方案和待验证问题。

## 结论

值得先做小规模技术原型。ScreenCaptureKit 提供独立单窗口捕获，即使窗口被遮挡或移出屏幕也可以捕获其完整内容。结合窗口位置管理和缩略图合成，有满足当前产品方向的候选路径。

但捕获接口可用不等于所有应用始终绘制新画面，不能承诺任意应用、任意窗口数量都能达到 5–10 帧/秒。逐窗口识别、退场位置、多屏露窗和特殊窗口都需要验证。

## 已有证据

| 问题 | 来源支持的结论 | 产品含义 |
| --- | --- | --- |
| 被遮挡、移出屏幕的窗口 | Apple 说明独立单窗口流包含完整内容，且 display / space independent | 可以验证把后台窗口移到角落后继续捕获 |
| 最小化窗口 | Apple 说明输出暂停，取消最小化后恢复 | 不使用最小化作为常规工作区退场机制 |
| 单窗口中的弹窗与子窗口 | 不自动包含在独立单窗口流中 | 需额外识别和组合，或明确首版支持边界 |
| 基于显示器的捕获 | 移出显示器的窗口会从该流中移除 | 不能仅捕获屏幕来生成非当前工作区预览 |
| 帧率配置 | minimumFrameInterval 设置输出频率上限；仍受源内容刷新率影响 | 5–10 fps 是初始目标，不是保证每秒产生新画面的下限 |
| AeroSpace 的模拟工作区 | 非当前工作区的窗口放到屏幕底部左侧或右侧角落，切回时恢复 | 可借鉴机制，无须依赖其程序或平铺模式 |
| 角落退场限制 | AeroSpace 文档记录 1 像素残留及相邻屏幕露窗问题 | 必须检查实际屏幕排列，不能假定任意离屏坐标都合法 |
| AX 对象与窗口 ID | AeroSpace 固定版本 README 明确使用私有 `_AXUIElementGetWindow` | “不需要关闭 SIP”不等于“只使用公开 API”；映射策略仍待决定 |

主要来源：

1. [Apple WWDC22：Take ScreenCaptureKit to the next level](https://developer.apple.com/videos/play/wwdc2022/10155/)。其中明确说明 off-screen / occluded、minimized、child windows 和 frame rate 行为，并演示单窗口实时缩略图。
2. [AeroSpace 工作区模拟文档，固定提交源码](https://github.com/nikitabobko/AeroSpace/blob/74a1bf17e82d70e0a21945ba04bb4f590bf19f83/docs/guide.adoc#emulation-of-virtual-workspaces)。工作区模拟和显示器排列段落记录退场机制、1 像素限制及跨屏露窗问题。
3. [AeroSpace README，固定提交](https://github.com/nikitabobko/AeroSpace/blob/74a1bf17e82d70e0a21945ba04bb4f590bf19f83/README.md)。Project values 中列出 `_AXUIElementGetWindow` 的使用。
4. [Apple：Work When Visible](https://developer.apple.com/library/archive/documentation/Performance/Conceptual/power_efficiency_guidelines_osx/WorkWhenVisible.html) 与 [App Nap](https://developer.apple.com/library/archive/documentation/Performance/Conceptual/power_efficiency_guidelines_osx/AppNap.html)。说明不可见应用可能减少工作；不能据此断言正在被捕获的每个应用一定停绘。

## 候选技术方案，尚未采纳为实现承诺

- Swift + AppKit 管理应用生命周期、显示器、焦点和预览栏窗口；设置界面可采用 SwiftUI。
- Accessibility API 跟踪及控制第三方窗口，需要辅助功能授权。
- ScreenCaptureKit 逐窗口采集，采用 `SCContentFilter(desktopIndependentWindow:)`，需要屏幕录制授权。
- 保存窗口的逻辑布局与层叠顺序，与实际暂存位置分离；按逻辑布局合成工作区预览。
- 当前工作区与其余工作区通过窗口位置切换；不按应用整体隐藏，因为同一应用窗口可以跨工作区。
- 为可见条目的捕获分配资源，列表不可见条目的策略另行确定。
- 优先验证公开接口。若无法无歧义匹配 AX 窗口与采集窗口，再依据分发目标决定是否采用隔离的私有接口适配。

## 最小实验

1. 先使用两个逻辑工作区和少量测试窗口，至少包含同一应用的两个窗口。
2. 以可见计时器或不断变化的内容作为新画面证据，覆盖原生应用、浏览器、Electron；后续加入视频和 GPU 内容。
3. 对每个测试窗口比较：正常显示、完全遮挡、角落暂存、尝试完全离屏、用户最小化、用户隐藏应用。
4. 分别测试先开启捕获再移开窗口，以及先移开窗口再开启捕获。
5. 记录 AX 请求与读回的位置、采集窗口 ID、`SCFrameStatus`、画面内容的新鲜度、切回后布局与焦点。
6. 先通过单屏实验，再测试不同相对位置、分辨率和缩放比例的双屏配置。
7. 按可见条目和窗口数逐步增加流数量，测量 CPU、GPU、内存与切换耗时，不预先宣称性能已达标。
8. 退出原型时恢复测试窗口的位置，提供明确的恢复操作；验证异常退出后的恢复策略。

## 原型通过条件

- 同一应用的窗口可分属两个工作区，非当前窗口不会被意外整体激活。
- 切换后持续变化的源内容仍可在可见预览中观察到；重复旧帧或仅有回调不算通过。
- 切回时能够恢复窗口的位置、尺寸及焦点。
- 双屏切换符合各屏独立和按工作区归属跳转的规则。
- 按 ADR-0005 对可确认的受限状态显式降级；不因正常静态内容没有新帧而误报故障。对无法识别的停绘情况如实记录限制。

## 尚未解决

- macOS 具体版本和各应用对窗口位置写入的限制。
- 公开 API 下，重名、重叠的同进程窗口如何可靠对应 AX 对象与 `SCWindow.windowID`。
- 应用不可见后是否继续绘制，以及捕获对其节能状态的实际影响。
- 预留预览栏区域时，系统最大化、窗口最小尺寸约束和手动拖拽的协调。
- ADR-0005 已限定普通窗口优先、关闭系统 Stage Manager；原生全屏进入／退出、系统 Spaces、弹窗与应用手动隐藏的具体行为仍待细化。
- 显示器断开与程序崩溃后，已暂存窗口的恢复机制。
