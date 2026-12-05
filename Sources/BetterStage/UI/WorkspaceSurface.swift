import AppKit
import Observation
import QuartzCore
import WorkspaceCore

/// One task button per running app in this workspace. Windows are in recent-focus order.
struct WorkspaceTask: Identifiable, Equatable {
    let id: pid_t
    let name: String
    let windows: [ManagedWindow]

    var preferredWindow: WindowID? {
        (windows.first { !$0.isSuspended } ?? windows.first { !$0.isFullscreen })?.id
    }

    var eligibleWindows: [ManagedWindow] {
        windows.filter { !$0.isFullscreen }
    }

    var isAllSuspended: Bool { windows.allSatisfy(\.isSuspended) }
    var isAppHidden: Bool { isAllSuspended && windows.contains(where: \.isAppHidden) }
    var isMinimizedOnly: Bool { isAllSuspended && !isAppHidden && windows.contains(where: \.isMinimized) }
    var isFullscreenOnly: Bool { preferredWindow == nil }

    /// Cycles to the next eligible window of this app in stable window-ID order.
    func nextWindow(after current: WindowID?) -> WindowID? {
        let sorted = eligibleWindows.sorted { $0.id < $1.id }
        guard sorted.count > 1 else { return preferredWindow }
        if let current, let index = sorted.firstIndex(where: { $0.id == current }) {
            return sorted[(index + 1) % sorted.count].id
        }
        return preferredWindow
    }
}

struct WorkspaceSummary: Identifiable, Equatable {
    let id: WorkspaceID
    let index: Int
    let name: String
    let color: StageColor
    let layout: LayoutMode
    let windowCount: Int
    let hotkey: String?
    let isActive: Bool
}

@MainActor
@Observable
final class WorkspaceSurfaceModel {
    struct Content: Equatable {
        let workspace: WorkspaceID
        let name: String
        let color: StageColor
        let layout: LayoutMode
        let tasks: [WorkspaceTask]
        let focusedPID: pid_t?
        let focusedWindow: WindowID?
        let workspaces: [WorkspaceSummary]

        init(workspace ws: Workspace, windows: [WindowID: ManagedWindow], focus: WindowID?,
             appName: (pid_t) -> String, workspaces: [WorkspaceSummary] = []) {
            workspace = ws.id
            name = ws.name ?? tr("Workspace \(ws.index)", "工作区 \(ws.index)")
            color = ws.color
            layout = ws.layout
            let members = ws.windowOrder.compactMap { windows[$0] }
            tasks = Dictionary(grouping: members, by: \.pid).map { pid, group in
                WorkspaceTask(id: pid, name: appName(pid), windows: group)
            }.sorted {
                let order = $0.name.localizedStandardCompare($1.name)
                return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
            }
            let focusedMember = members.first { $0.id == focus && !$0.isSuspended }
            focusedPID = focusedMember?.pid
            focusedWindow = focusedMember?.id
            self.workspaces = workspaces
        }

        init(copying base: Content, focusedPID: pid_t?, focusedWindow: WindowID?) {
            workspace = base.workspace
            name = base.name
            color = base.color
            layout = base.layout
            tasks = base.tasks
            self.focusedPID = focusedPID
            self.focusedWindow = focusedWindow
            workspaces = base.workspaces
        }
    }

    var content: Content?
    @ObservationIgnored var icon: (pid_t) -> CGImage? = { _ in nil }
    @ObservationIgnored var title: (WindowID) -> String? = { _ in nil }
    @ObservationIgnored var prepareTitles: ([WindowID]) -> Void = { _ in }
    @ObservationIgnored var select: (WindowID) -> Void = { _ in }
    @ObservationIgnored var setLayout: (LayoutMode) -> Void = { _ in }
    @ObservationIgnored var switchWorkspace: (WorkspaceID) -> Void = { _ in }
    @ObservationIgnored var openOverview: () -> Void = {}
}

// MARK: - Taskbar Capsule View Hierarchy

private extension NSColor {
    static func dynamic(dark: NSColor, light: NSColor, isDark: Bool) -> NSColor {
        isDark ? dark : light
    }
}

private final class TaskPillView: NSView {
    private static let pillHeight: CGFloat = 28
    private static let cornerRadius: CGFloat = 14
    private static let titleFont = NSFont.systemFont(ofSize: 12, weight: .medium)
    private static let selectedFont = NSFont.systemFont(ofSize: 12, weight: .semibold)
    private static let badgeFont = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .semibold)
    private static let maxTitleWidth: CGFloat = 148
    private static var widthCache: [String: CGFloat] = [:]

    private static func textWidth(_ text: String, font: NSFont, bold: Bool) -> CGFloat {
        let key = "\(bold ? 1 : 0)|\(text)"
        if let cached = widthCache[key] { return cached }
        let w = ceil((text as NSString).size(withAttributes: [.font: font]).width) + 6
        if widthCache.count > 256 { widthCache.removeAll(keepingCapacity: true) }
        widthCache[key] = w
        return w
    }

    private let hoverLayer = CALayer()
    private let iconLayer = CALayer()
    private let fallbackIconView = NSImageView()
    private let titleField = NSTextField(labelWithString: "")
    private let badgeContainer = CALayer()
    private let badgeField = NSTextField(labelWithString: "")
    private let statusIconView = NSImageView()

    private var task: WorkspaceTask?
    private var isSelected = false
    private var isFocusedWindow: WindowID?
    private var isHovered = false
    private var isDark = false
    private var increaseContrast = false
    private var cachedIconPID: pid_t?
    private var cachedIconImage: CGImage?
    private var measuredWidth: CGFloat = 60

    var onSelect: (WorkspaceTask) -> Void = { _ in }
    var onHoverStart: (WorkspaceTask) -> Void = { _ in }
    var onMakeContextMenu: (WorkspaceTask) -> NSMenu = { _ in NSMenu() }
    var onShowMenu: (NSView, NSMenu) -> Void = { anchor, menu in
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: anchor.bounds.height + 6), in: anchor)
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = Self.cornerRadius
        layer?.cornerCurve = .continuous

        hoverLayer.cornerRadius = Self.cornerRadius
        hoverLayer.cornerCurve = .continuous
        hoverLayer.opacity = 0
        hoverLayer.actions = ["opacity": NSNull(), "backgroundColor": NSNull()]
        layer?.addSublayer(hoverLayer)

        iconLayer.contentsGravity = .resizeAspect
        iconLayer.actions = ["contents": NSNull(), "position": NSNull(), "bounds": NSNull()]
        layer?.addSublayer(iconLayer)

        fallbackIconView.image = NSImage(systemSymbolName: "macwindow", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .medium))
        fallbackIconView.imageScaling = .scaleProportionallyDown
        fallbackIconView.isHidden = true
        addSubview(fallbackIconView)

        titleField.font = Self.titleFont
        titleField.lineBreakMode = .byTruncatingTail
        titleField.maximumNumberOfLines = 1
        titleField.cell?.truncatesLastVisibleLine = true
        titleField.isSelectable = false
        addSubview(titleField)

        badgeContainer.cornerRadius = 7
        badgeContainer.cornerCurve = .continuous
        badgeContainer.actions = ["backgroundColor": NSNull(), "position": NSNull(), "bounds": NSNull()]
        layer?.addSublayer(badgeContainer)

        badgeField.font = Self.badgeFont
        badgeField.alignment = .center
        badgeField.isSelectable = false
        addSubview(badgeField)

        statusIconView.imageScaling = .scaleProportionallyDown
        statusIconView.isHidden = true
        addSubview(statusIconView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) {
        if let task { onHoverStart(task) }
        guard task?.isFullscreenOnly == false else { return }
        isHovered = true
        updateHoverAppearance()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        updateHoverAppearance()
    }

    override func mouseDown(with event: NSEvent) {
        guard let task else { return }
        if event.modifierFlags.contains(.control) {
            showMenu(with: event, task: task)
            return
        }
        guard !task.isFullscreenOnly else { return }
        animateScale(0.965)
    }

    override func mouseUp(with event: NSEvent) {
        animateScale(1.0)
        guard let task, !task.isFullscreenOnly else { return }
        let pt = convert(event.locationInWindow, from: nil)
        if bounds.contains(pt) {
            onSelect(task)
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        guard let task else { return }
        showMenu(with: event, task: task)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        task.map(onMakeContextMenu)
    }

    private func showMenu(with event: NSEvent, task: WorkspaceTask) {
        let menu = onMakeContextMenu(task)
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    private func animateScale(_ scale: CGFloat) {
        guard let layer else { return }
        let target = CATransform3DMakeScale(scale, scale, 1)
        if Motion.reduceMotion {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
            layer.transform = target
            CATransaction.commit()
            return
        }
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.14)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        layer.transform = target
        CATransaction.commit()
    }

    func update(task: WorkspaceTask, selected: Bool, focusedWindow: WindowID?, icon: CGImage?,
                isDark: Bool, increaseContrast: Bool) -> CGFloat {
        let nameChanged = self.task?.name != task.name
        let countChanged = self.task?.windows.count != task.windows.count
        let stateChanged = self.isSelected != selected
            || self.task?.isAllSuspended != task.isAllSuspended
            || self.task?.isAppHidden != task.isAppHidden
            || self.task?.isMinimizedOnly != task.isMinimizedOnly
            || self.task?.isFullscreenOnly != task.isFullscreenOnly
            || self.isDark != isDark
            || self.increaseContrast != increaseContrast

        self.task = task
        self.isSelected = selected
        self.isFocusedWindow = focusedWindow
        self.isDark = isDark
        self.increaseContrast = increaseContrast

        if cachedIconPID != task.id || cachedIconImage !== icon {
            cachedIconPID = task.id
            cachedIconImage = icon
            iconLayer.contents = icon
            iconLayer.isHidden = icon == nil
            fallbackIconView.isHidden = icon != nil
        }

        if nameChanged {
            titleField.stringValue = task.name
        }
        if countChanged {
            let count = task.windows.count
            let showBadge = count > 1
            badgeContainer.isHidden = !showBadge
            badgeField.isHidden = !showBadge
            if showBadge {
                badgeField.stringValue = String(count)
            }
        }
        if nameChanged || stateChanged {
            titleField.font = selected ? Self.selectedFont : Self.titleFont
            applyVisualState(task: task, selected: selected, isDark: isDark, increaseContrast: increaseContrast)
            applyAccessibility(task: task, selected: selected)
            measuredWidth = computeWidth(task: task)
        } else if countChanged {
            measuredWidth = computeWidth(task: task)
        }
        return measuredWidth
    }

    private func applyVisualState(task: WorkspaceTask, selected: Bool, isDark: Bool, increaseContrast: Bool) {
        let fgAlpha: CGFloat
        if task.isFullscreenOnly {
            fgAlpha = 0.48
        } else if task.isAllSuspended {
            fgAlpha = 0.62
        } else if selected {
            fgAlpha = 1.0
        } else {
            fgAlpha = increaseContrast ? 0.96 : 0.88
        }
        let fgColor = NSColor.dynamic(
            dark: NSColor.white.withAlphaComponent(fgAlpha),
            light: NSColor.black.withAlphaComponent(fgAlpha),
            isDark: isDark
        )
        let secondaryColor = NSColor.dynamic(
            dark: NSColor.white.withAlphaComponent(0.60),
            light: NSColor.black.withAlphaComponent(0.55),
            isDark: isDark
        )
        titleField.textColor = fgColor
        fallbackIconView.contentTintColor = fgColor
        iconLayer.opacity = Float(task.isFullscreenOnly ? 0.55 : task.isAllSuspended ? 0.68 : 1.0)

        badgeField.textColor = NSColor.dynamic(
            dark: NSColor.white.withAlphaComponent(selected ? 0.94 : 0.78),
            light: NSColor.black.withAlphaComponent(selected ? 0.90 : 0.74),
            isDark: isDark
        )
        badgeContainer.backgroundColor = NSColor.dynamic(
            dark: NSColor.white.withAlphaComponent(selected ? 0.18 : 0.12),
            light: NSColor.black.withAlphaComponent(selected ? 0.13 : 0.08),
            isDark: isDark
        ).cgColor

        if task.isFullscreenOnly {
            statusIconView.isHidden = false
            statusIconView.image = NSImage(systemSymbolName: "arrow.up.left.and.arrow.down.right", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 9.5, weight: .semibold))
            statusIconView.contentTintColor = secondaryColor
            toolTip = tr("\(task.name) — In native full screen", "\(task.name) — 处于系统全屏")
        } else if task.isAppHidden {
            statusIconView.isHidden = false
            statusIconView.image = NSImage(systemSymbolName: "eye.slash", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 9.5, weight: .semibold))
            statusIconView.contentTintColor = secondaryColor
            toolTip = tr("\(task.name) — Hidden (click to show)", "\(task.name) — 已隐藏（点按显示）")
        } else if task.isMinimizedOnly {
            statusIconView.isHidden = false
            statusIconView.image = NSImage(systemSymbolName: "minus.circle", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 9.5, weight: .semibold))
            statusIconView.contentTintColor = secondaryColor
            toolTip = tr("\(task.name) — Minimized (click to restore)", "\(task.name) — 已最小化（点按恢复）")
        } else {
            statusIconView.isHidden = true
            toolTip = task.windows.count > 1 && selected
                ? tr("\(task.name) (\(task.windows.count) windows · click to cycle)", "\(task.name)（\(task.windows.count) 个窗口 · 点按轮换）")
                : task.name
        }
        updateHoverAppearance()
    }

    private func updateHoverAppearance() {
        hoverLayer.backgroundColor = NSColor.dynamic(
            dark: NSColor.white.withAlphaComponent(0.10),
            light: NSColor.black.withAlphaComponent(0.07),
            isDark: isDark
        ).cgColor
        hoverLayer.opacity = (isHovered && !isSelected) ? 1 : 0
    }

    private func applyAccessibility(task: WorkspaceTask, selected: Bool) {
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityIdentifier("workspace-task-\(task.id)")
        setAccessibilityLabel(task.name)
        setAccessibilitySelected(selected)
        setAccessibilityEnabled(!task.isFullscreenOnly)
        var parts: [String] = []
        if selected { parts.append(tr("Focused", "已聚焦")) }
        if task.windows.count > 1 {
            parts.append(tr("\(task.windows.count) windows", "\(task.windows.count) 个窗口"))
        }
        if task.isAppHidden { parts.append(tr("Hidden", "已隐藏")) }
        else if task.isMinimizedOnly { parts.append(tr("Minimized", "已最小化")) }
        else if task.isFullscreenOnly { parts.append(tr("Full screen", "全屏")) }
        setAccessibilityValue(parts.joined(separator: " · "))
    }

    override func isAccessibilityEnabled() -> Bool {
        !(task?.isFullscreenOnly ?? false)
    }

    override func accessibilityPerformPress() -> Bool {
        guard let task, !task.isFullscreenOnly else { return false }
        onSelect(task)
        return true
    }

    override func accessibilityPerformShowMenu() -> Bool {
        guard let task, !task.windows.isEmpty else { return false }
        onShowMenu(self, onMakeContextMenu(task))
        return true
    }

    var titleColor: NSColor? { titleField.textColor }

    private func computeWidth(task: WorkspaceTask) -> CGFloat {
        let leftPad: CGFloat = 8
        let rightPad: CGFloat = 9
        let iconSide: CGFloat = 18
        let iconGap: CGFloat = 5
        let textW = min(Self.textWidth(task.name, font: isSelected ? Self.selectedFont : Self.titleFont, bold: isSelected), Self.maxTitleWidth)
        var width = leftPad + iconSide + iconGap + textW + rightPad
        if !statusIconView.isHidden {
            width += 3 + 12
        }
        if task.windows.count > 1 {
            let bw = max(18, Self.textWidth(String(task.windows.count), font: Self.badgeFont, bold: true) + 2)
            width += 4 + bw
        }
        return width
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        hoverLayer.frame = bounds
        let h = bounds.height
        var x: CGFloat = 8
        let iconSide: CGFloat = 18
        let iconFrame = CGRect(x: x, y: (h - iconSide) / 2, width: iconSide, height: iconSide)
        iconLayer.frame = iconFrame
        fallbackIconView.frame = iconFrame
        x += iconSide + 5

        var trailingReserved: CGFloat = 9
        let badgeCount = task?.windows.count ?? 0
        var badgeW: CGFloat = 0
        if badgeCount > 1 {
            badgeW = max(18, Self.textWidth(String(badgeCount), font: Self.badgeFont, bold: true) + 2)
            trailingReserved += badgeW + 4
        }
        let statusW: CGFloat = statusIconView.isHidden ? 0 : 12
        if statusW > 0 {
            trailingReserved += statusW + 3
        }

        let textW = max(12, bounds.width - x - trailingReserved)
        let textH: CGFloat = 16
        titleField.frame = CGRect(x: x - 2, y: (h - textH) / 2 + 0.5, width: textW + 2, height: textH)
        x += textW

        if statusW > 0 {
            x += 3
            statusIconView.frame = CGRect(x: x, y: (h - 12) / 2, width: 12, height: 12)
            x += statusW
        }
        if badgeCount > 1 {
            x += 4
            let bh: CGFloat = 15
            let bFrame = CGRect(x: x, y: (h - bh) / 2, width: badgeW, height: bh)
            badgeContainer.frame = bFrame
            badgeField.frame = CGRect(x: bFrame.minX, y: bFrame.minY + 1, width: badgeW, height: 13)
        }
        CATransaction.commit()
    }
}

private final class WorkspaceSwitcherButton: NSView {
    private static let font = NSFont.systemFont(ofSize: 12.5, weight: .semibold)
    private static let maxLabelWidth: CGFloat = 136
    private static var labelWidthCache: [String: CGFloat] = [:]

    private let hoverLayer = CALayer()
    private let dotLayer = CALayer()
    private let labelField = NSTextField(labelWithString: "")
    private let chevronView = NSImageView()
    private var hovered = false
    private var isDark = false
    private var labelWidth: CGFloat = 40

    var onPopUpMenu: (NSView) -> Void = { _ in }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 14
        layer?.cornerCurve = .continuous

        hoverLayer.cornerRadius = 14
        hoverLayer.cornerCurve = .continuous
        hoverLayer.opacity = 0
        hoverLayer.actions = ["opacity": NSNull(), "backgroundColor": NSNull()]
        layer?.addSublayer(hoverLayer)

        dotLayer.cornerRadius = 4
        dotLayer.cornerCurve = .continuous
        dotLayer.actions = ["backgroundColor": NSNull()]
        layer?.addSublayer(dotLayer)

        labelField.font = Self.font
        labelField.lineBreakMode = .byTruncatingTail
        labelField.maximumNumberOfLines = 1
        labelField.cell?.truncatesLastVisibleLine = true
        labelField.isSelectable = false
        addSubview(labelField)

        chevronView.image = NSImage(systemSymbolName: "chevron.up.chevron.down", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 9, weight: .semibold))
        chevronView.imageScaling = .scaleProportionallyDown
        addSubview(chevronView)

        setAccessibilityElement(true)
        setAccessibilityRole(.popUpButton)
        setAccessibilityIdentifier("workspace-switcher")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) {
        hovered = true
        hoverLayer.opacity = 1
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
        hoverLayer.opacity = 0
    }

    override func mouseDown(with event: NSEvent) {
        onPopUpMenu(self)
    }

    override func isAccessibilityEnabled() -> Bool { true }

    override func accessibilityPerformPress() -> Bool {
        onPopUpMenu(self)
        return true
    }

    override func accessibilityPerformShowMenu() -> Bool {
        accessibilityPerformPress()
    }

    var labelColor: NSColor? { labelField.textColor }

    func update(name: String, color: StageColor, isDark: Bool) -> CGFloat {
        self.isDark = isDark
        if labelField.stringValue != name {
            labelField.stringValue = name
            if let cached = Self.labelWidthCache[name] {
                labelWidth = cached
            } else {
                let measured = min(ceil((name as NSString).size(withAttributes: [.font: Self.font]).width) + 6, Self.maxLabelWidth)
                Self.labelWidthCache[name] = measured
                labelWidth = measured
            }
        }
        dotLayer.backgroundColor = color.cgColor
        labelField.textColor = isDark ? .white : .black
        chevronView.contentTintColor = NSColor.dynamic(
            dark: NSColor.white.withAlphaComponent(0.62),
            light: NSColor.black.withAlphaComponent(0.55),
            isDark: isDark
        )
        hoverLayer.backgroundColor = NSColor.dynamic(
            dark: NSColor.white.withAlphaComponent(0.10),
            light: NSColor.black.withAlphaComponent(0.07),
            isDark: isDark
        ).cgColor
        setAccessibilityLabel(name)
        setAccessibilityValue(tr("Switch workspace", "切换工作区"))
        toolTip = tr("Switch workspace", "切换工作区") + " · " + name
        return 10 + 8 + 5 + labelWidth + 3 + 10 + 8
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        hoverLayer.frame = bounds
        let h = bounds.height
        dotLayer.frame = CGRect(x: 10, y: (h - 8) / 2, width: 8, height: 8)
        let labelX: CGFloat = 21
        let labelW = max(12, bounds.width - labelX - 20)
        labelField.frame = CGRect(x: labelX, y: (h - 16) / 2 + 0.5, width: labelW, height: 16)
        chevronView.frame = CGRect(x: bounds.width - 18, y: (h - 11) / 2, width: 10, height: 11)
        CATransaction.commit()
    }
}

private final class LayoutPickerButton: NSView {
    private let hoverLayer = CALayer()
    private let iconView = NSImageView()
    private var currentMode: LayoutMode?
    private var isDark = false

    var onPopUpMenu: (NSView) -> Void = { _ in }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 14
        layer?.cornerCurve = .continuous

        hoverLayer.cornerRadius = 14
        hoverLayer.cornerCurve = .continuous
        hoverLayer.opacity = 0
        hoverLayer.actions = ["opacity": NSNull(), "backgroundColor": NSNull()]
        layer?.addSublayer(hoverLayer)

        iconView.imageScaling = .scaleProportionallyDown
        addSubview(iconView)

        setAccessibilityElement(true)
        setAccessibilityRole(.popUpButton)
        setAccessibilityIdentifier("workspace-layout")
        setAccessibilityLabel(tr("Workspace layout", "工作区布局"))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) { hoverLayer.opacity = 1 }
    override func mouseExited(with event: NSEvent) { hoverLayer.opacity = 0 }
    override func mouseDown(with event: NSEvent) { onPopUpMenu(self) }

    override func isAccessibilityEnabled() -> Bool { true }

    override func accessibilityPerformPress() -> Bool {
        onPopUpMenu(self)
        return true
    }

    override func accessibilityPerformShowMenu() -> Bool {
        accessibilityPerformPress()
    }

    func update(layout mode: LayoutMode, isDark: Bool) {
        self.isDark = isDark
        if currentMode != mode {
            currentMode = mode
            iconView.image = NSImage(systemSymbolName: mode.symbolName, accessibilityDescription: mode.title)?
                .withSymbolConfiguration(.init(pointSize: 12, weight: .medium))
            setAccessibilityValue(mode.title)
            toolTip = tr("Workspace layout", "工作区布局") + " · " + mode.title
        }
        iconView.contentTintColor = NSColor.dynamic(
            dark: NSColor.white.withAlphaComponent(0.88),
            light: NSColor.black.withAlphaComponent(0.86),
            isDark: isDark
        )
        hoverLayer.backgroundColor = NSColor.dynamic(
            dark: NSColor.white.withAlphaComponent(0.10),
            light: NSColor.black.withAlphaComponent(0.07),
            isDark: isDark
        ).cgColor
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        hoverLayer.frame = bounds
        iconView.frame = CGRect(x: (bounds.width - 16) / 2, y: (bounds.height - 16) / 2, width: 16, height: 16)
        CATransaction.commit()
    }
}

private final class TaskScrollView: NSScrollView {
    var onScrollOffsetChange: () -> Void = {}

    override func scrollWheel(with event: NSEvent) {
        guard let doc = documentView, doc.frame.width > contentView.bounds.width + 1 else {
            super.scrollWheel(with: event)
            return
        }
        let delta = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY)
            ? -event.scrollingDeltaX
            : -event.scrollingDeltaY
        let maxX = max(0, doc.frame.width - contentView.bounds.width)
        let nextX = min(max(0, contentView.bounds.origin.x + delta), maxX)
        contentView.setBoundsOrigin(NSPoint(x: nextX, y: 0))
        reflectScrolledClipView(contentView)
        onScrollOffsetChange()
    }
}

/// Pure AppKit floating-capsule taskbar with pooled task pills, sliding focus indicator,
/// native macOS 26 Liquid Glass / Classic material parity, and workspace switcher.
@MainActor
final class WorkspaceTaskbarView: NSView {
    static let capsuleHeight: CGFloat = 38
    static let capsuleCornerRadius: CGFloat = 19
    static let panelMargin: CGFloat = 12
    private static let pillHeight: CGFloat = 28
    private static let pillSpacing: CGFloat = 4
    private static let innerPadX: CGFloat = 8

    private let model: WorkspaceSurfaceModel
    private let stageAppearance: StageAppearance

    private let chromeContainer = NSView()
    private let classicEffectView = NSVisualEffectView()
    private let classicBackingLayer = CALayer()
    private let classicInnerHighlightLayer = CALayer()
    private let opaqueView = NSView()
    private let glassView = NSGlassEffectView()
    private let innerContentView = NSView()

    private let switcherButton = WorkspaceSwitcherButton()
    private let layoutButton = LayoutPickerButton()
    private let dividerLayer = CALayer()
    private let scrollContainer = NSView()
    private let scrollMaskLayer = CAGradientLayer()
    private let scrollView = TaskScrollView()
    private let documentView = NSView()
    private let focusIndicatorLayer = CALayer()
    private let emptyLabel = NSTextField(labelWithString: tr("No open apps", "没有打开的程序"))

    private var pillPool: [TaskPillView] = []
    private var pillFrames: [pid_t: CGRect] = [:]
    private var content: WorkspaceSurfaceModel.Content?
    private var lastWorkspace: WorkspaceID?
    private var cachedCapsuleWidth: CGFloat = 240
    private var leftClusterWidth: CGFloat = 110
    private var stripContentWidth: CGFloat = 100
    private weak var lastTaskMenu: NSMenu?
    private var lastTaskMenuItems: [(window: ManagedWindow, item: NSMenuItem)] = []

    var presentMenu: (NSMenu, NSView) -> Void = { menu, anchor in
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: anchor.bounds.height + 6), in: anchor)
    }

    init(model: WorkspaceSurfaceModel, appearance: StageAppearance) {
        self.model = model
        self.stageAppearance = appearance
        super.init(frame: .zero)
        wantsLayer = true
        setUpViews()
        applyMaterialAndAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func setUpViews() {
        chromeContainer.wantsLayer = true
        chromeContainer.layer?.cornerRadius = Self.capsuleCornerRadius
        chromeContainer.layer?.cornerCurve = .continuous
        addSubview(chromeContainer)

        classicEffectView.blendingMode = .behindWindow
        classicEffectView.state = .active
        classicEffectView.material = .popover
        classicEffectView.wantsLayer = true
        classicBackingLayer.cornerRadius = Self.capsuleCornerRadius
        classicBackingLayer.cornerCurve = .continuous
        classicBackingLayer.actions = ["backgroundColor": NSNull(), "bounds": NSNull(), "position": NSNull()]
        classicEffectView.layer?.addSublayer(classicBackingLayer)
        classicInnerHighlightLayer.cornerRadius = Self.capsuleCornerRadius - 1
        classicInnerHighlightLayer.cornerCurve = .continuous
        classicInnerHighlightLayer.borderWidth = 0.75
        classicInnerHighlightLayer.actions = ["borderColor": NSNull(), "bounds": NSNull(), "position": NSNull()]
        classicEffectView.layer?.addSublayer(classicInnerHighlightLayer)

        opaqueView.wantsLayer = true
        opaqueView.layer?.cornerRadius = Self.capsuleCornerRadius
        opaqueView.layer?.cornerCurve = .continuous

        glassView.wantsLayer = true
        glassView.style = .regular
        glassView.cornerRadius = Self.capsuleCornerRadius

        switcherButton.onPopUpMenu = { [weak self] anchor in self?.showWorkspaceMenu(from: anchor) }
        layoutButton.onPopUpMenu = { [weak self] anchor in self?.showLayoutMenu(from: anchor) }

        dividerLayer.cornerRadius = 0.5
        dividerLayer.actions = ["backgroundColor": NSNull()]

        scrollContainer.wantsLayer = true
        scrollMaskLayer.startPoint = CGPoint(x: 0, y: 0.5)
        scrollMaskLayer.endPoint = CGPoint(x: 1, y: 0.5)
        scrollMaskLayer.actions = ["colors": NSNull(), "locations": NSNull(), "bounds": NSNull(), "position": NSNull()]

        scrollView.drawsBackground = false
        scrollView.hasHorizontalScroller = false
        scrollView.hasVerticalScroller = false
        scrollView.borderType = .noBorder
        scrollView.contentView.postsBoundsChangedNotifications = true
        scrollView.onScrollOffsetChange = { [weak self] in self?.updateScrollFadeMask() }

        documentView.wantsLayer = true
        focusIndicatorLayer.cornerRadius = 14
        focusIndicatorLayer.cornerCurve = .circular
        focusIndicatorLayer.borderWidth = 1
        focusIndicatorLayer.opacity = 0
        let indicatorSpring = SpringAction(duration: 0.34, bounce: 0.12)
        focusIndicatorLayer.actions = [
            "position": indicatorSpring,
            "bounds": indicatorSpring,
            "backgroundColor": NSNull(),
            "borderColor": NSNull(),
            "opacity": NSNull(),
        ]
        documentView.layer?.addSublayer(focusIndicatorLayer)

        emptyLabel.font = NSFont.systemFont(ofSize: 12, weight: .regular)
        emptyLabel.isSelectable = false
        emptyLabel.isHidden = true
        documentView.addSubview(emptyLabel)

        scrollView.documentView = documentView
        scrollContainer.addSubview(scrollView)

        innerContentView.addSubview(switcherButton)
        innerContentView.addSubview(layoutButton)
        innerContentView.layer = CALayer()
        innerContentView.wantsLayer = true
        innerContentView.layer?.addSublayer(dividerLayer)
        innerContentView.addSubview(scrollContainer)
    }

    func fittingCapsuleWidth(maxWidth: CGFloat) -> CGFloat {
        min(maxWidth, max(210, cachedCapsuleWidth))
    }

    func update(_ content: WorkspaceSurfaceModel.Content, force: Bool = false) {
        let prev = self.content
        if !force, let prev, prev.workspace == content.workspace, prev.name == content.name,
           prev.color == content.color, prev.layout == content.layout, prev.tasks == content.tasks {
            if prev.focusedPID != content.focusedPID || prev.focusedWindow != content.focusedWindow {
                updateFocusOnly(to: content, from: prev.focusedPID)
            } else if prev.workspaces != content.workspaces {
                self.content = content
            }
            return
        }

        let workspaceChanged = lastWorkspace != nil && lastWorkspace != content.workspace
        let firstLoad = lastWorkspace == nil
        self.content = content
        self.lastWorkspace = content.workspace

        let isDark = stageAppearance.effectiveIsDark
        let increaseContrast = stageAppearance.increaseContrast

        let switcherW = switcherButton.update(name: content.name, color: content.color, isDark: isDark)
        layoutButton.update(layout: content.layout, isDark: isDark)
        leftClusterWidth = Self.innerPadX + switcherW + 4 + 28 + 6 + 1 + 6

        var x: CGFloat = 0
        pillFrames.removeAll(keepingCapacity: true)

        if content.tasks.isEmpty {
            for pill in pillPool { pill.isHidden = true }
            emptyLabel.isHidden = false
            emptyLabel.textColor = NSColor.dynamic(
                dark: NSColor.white.withAlphaComponent(0.58),
                light: NSColor.black.withAlphaComponent(0.55),
                isDark: isDark
            )
            emptyLabel.sizeToFit()
            let ew = ceil(emptyLabel.frame.width) + 12
            emptyLabel.frame = CGRect(x: 6, y: (Self.capsuleHeight - 16) / 2 + 0.5, width: ew, height: 16)
            stripContentWidth = ew
        } else {
            emptyLabel.isHidden = true
            while pillPool.count < content.tasks.count {
                let pill = TaskPillView(frame: .zero)
                pill.onSelect = { [weak self] task in self?.handleTaskSelect(task) }
                pill.onHoverStart = { [weak self] task in self?.model.prepareTitles(task.windows.map(\.id)) }
                pill.onMakeContextMenu = { [weak self] task in self?.makeTaskMenu(for: task) ?? NSMenu() }
                pill.onShowMenu = { [weak self] anchor, menu in self?.presentMenu(menu, anchor) }
                documentView.addSubview(pill)
                pillPool.append(pill)
            }
            for (index, pill) in pillPool.enumerated() {
                if index < content.tasks.count {
                    let task = content.tasks[index]
                    let selected = task.id == content.focusedPID
                    let w = pill.update(task: task, selected: selected, focusedWindow: selected ? content.focusedWindow : nil,
                                        icon: model.icon(task.id), isDark: isDark, increaseContrast: increaseContrast)
                    let rect = CGRect(x: x, y: (Self.capsuleHeight - Self.pillHeight) / 2, width: w, height: Self.pillHeight)
                    if pill.frame != rect { pill.frame = rect }
                    pill.isHidden = false
                    pillFrames[task.id] = rect
                    x += w + Self.pillSpacing
                } else {
                    pill.isHidden = true
                }
            }
            stripContentWidth = max(40, x - Self.pillSpacing)
        }

        cachedCapsuleWidth = leftClusterWidth + stripContentWidth + Self.innerPadX
        layout()
        updateFocusIndicator(animated: !firstLoad && !workspaceChanged && !Motion.reduceMotion)
        updateGlassTint(content.color, isDark: isDark)

        if let pid = content.focusedPID, let rect = pillFrames[pid],
           stripContentWidth > scrollContainer.bounds.width + 1 {
            scrollView.contentView.scrollToVisible(rect.insetBy(dx: -12, dy: 0))
            updateScrollFadeMask()
        }
    }

    /// O(1) focus-only update: skips switcher/layout buttons, pill measuring, and container relayout.
    func updateFocusOnly(to updated: WorkspaceSurfaceModel.Content, from oldPID: pid_t?) {
        self.content = updated
        let isDark = stageAppearance.effectiveIsDark
        let increaseContrast = stageAppearance.increaseContrast
        let newPID = updated.focusedPID
        if oldPID != newPID {
            for (index, task) in updated.tasks.enumerated() where task.id == oldPID || task.id == newPID {
                let selected = task.id == newPID
                _ = pillPool[index].update(
                    task: task,
                    selected: selected,
                    focusedWindow: selected ? updated.focusedWindow : nil,
                    icon: model.icon(task.id),
                    isDark: isDark,
                    increaseContrast: increaseContrast
                )
            }
            updateFocusIndicator(animated: !Motion.reduceMotion)
        } else if let newPID, let index = updated.tasks.firstIndex(where: { $0.id == newPID }) {
            _ = pillPool[index].update(
                task: updated.tasks[index],
                selected: true,
                focusedWindow: updated.focusedWindow,
                icon: model.icon(newPID),
                isDark: isDark,
                increaseContrast: increaseContrast
            )
        }
        if let pid = newPID, let rect = pillFrames[pid],
           stripContentWidth > scrollContainer.bounds.width + 1 {
            scrollView.contentView.scrollToVisible(rect.insetBy(dx: -12, dy: 0))
            updateScrollFadeMask()
        }
    }

    var currentContent: WorkspaceSurfaceModel.Content? { content }
    var focusIndicatorFrame: CGRect { focusIndicatorLayer.frame }
    var focusIndicatorOpacity: Float { focusIndicatorLayer.opacity }
    func pillFrame(for pid: pid_t) -> CGRect? { pillFrames[pid] }
    func performTaskSelect(for pid: pid_t) {
        guard let task = content?.tasks.first(where: { $0.id == pid }) else { return }
        handleTaskSelect(task)
    }
    func contextMenu(for pid: pid_t) -> NSMenu? {
        guard let task = content?.tasks.first(where: { $0.id == pid }) else { return nil }
        return makeTaskMenu(for: task)
    }

    var switcherLabelColor: NSColor? { switcherButton.labelColor }
    func pillTitleColor(for pid: pid_t) -> NSColor? {
        guard let index = content?.tasks.firstIndex(where: { $0.id == pid }), index < pillPool.count else { return nil }
        return pillPool[index].titleColor
    }

    func updateAppearance() {
        applyMaterialAndAppearance()
        if let content { update(content, force: true) }
    }

    private func applyMaterialAndAppearance() {
        let isDark = stageAppearance.effectiveIsDark
        let reduceTransparency = stageAppearance.reduceTransparency
        let increaseContrast = stageAppearance.increaseContrast
        self.appearance = stageAppearance.nsAppearance

        let material: NSView = if reduceTransparency { opaqueView }
            else if stageAppearance.style == .glass { glassView }
            else { classicEffectView }
        if material.superview !== chromeContainer {
            // The glass view owns its content. Clear that relationship before reparenting it.
            glassView.contentView = nil
            chromeContainer.subviews = [material]
            if material === glassView {
                glassView.contentView = innerContentView
            } else {
                material.addSubview(innerContentView)
            }
        }

        if reduceTransparency {
            opaqueView.layer?.backgroundColor = NSColor.dynamic(
                dark: NSColor(white: 0.13, alpha: 0.98),
                light: NSColor(white: 0.96, alpha: 0.98),
                isDark: isDark
            ).cgColor
            opaqueView.layer?.borderWidth = increaseContrast ? 1.5 : 1
            opaqueView.layer?.borderColor = NSColor.dynamic(
                dark: NSColor.white.withAlphaComponent(increaseContrast ? 0.36 : 0.24),
                light: NSColor.black.withAlphaComponent(increaseContrast ? 0.30 : 0.20),
                isDark: isDark
            ).cgColor
            applyDropShadow(isDark: isDark, enabled: true)
        } else if stageAppearance.style == .glass {
            glassView.layer?.borderWidth = increaseContrast ? 1 : 0
            glassView.layer?.borderColor = NSColor.dynamic(
                dark: NSColor.white.withAlphaComponent(0.32),
                light: NSColor.black.withAlphaComponent(0.24),
                isDark: isDark
            ).cgColor
            applyDropShadow(isDark: isDark, enabled: false)
        } else {
            classicEffectView.appearance = stageAppearance.nsAppearance
            classicEffectView.maskImage = ClassicBackdropView.cachedMaskImage(cornerRadius: Self.capsuleCornerRadius)
            classicBackingLayer.backgroundColor = NSColor.dynamic(
                dark: NSColor(white: 0.11, alpha: increaseContrast ? 0.74 : 0.50),
                light: NSColor(white: 0.98, alpha: increaseContrast ? 0.74 : 0.54),
                isDark: isDark
            ).cgColor
            classicEffectView.layer?.borderWidth = increaseContrast ? 1.25 : 1
            classicEffectView.layer?.borderColor = NSColor.dynamic(
                dark: NSColor.white.withAlphaComponent(increaseContrast ? 0.30 : 0.18),
                light: NSColor.black.withAlphaComponent(increaseContrast ? 0.24 : 0.14),
                isDark: isDark
            ).cgColor
            classicInnerHighlightLayer.borderColor = NSColor.white.withAlphaComponent(isDark ? 0.08 : 0.55).cgColor
            applyDropShadow(isDark: isDark, enabled: true)
        }

        dividerLayer.backgroundColor = NSColor.dynamic(
            dark: NSColor.white.withAlphaComponent(0.16),
            light: NSColor.black.withAlphaComponent(0.14),
            isDark: isDark
        ).cgColor
        lastGlassTintKey = nil
        if let content { updateGlassTint(content.color, isDark: isDark) }
    }

    private func applyDropShadow(isDark: Bool, enabled: Bool) {
        guard let layer = chromeContainer.layer else { return }
        if enabled {
            layer.shadowColor = NSColor.black.cgColor
            layer.shadowOpacity = isDark ? 0.42 : 0.18
            layer.shadowRadius = 10
            layer.shadowOffset = CGSize(width: 0, height: -2)
        } else {
            layer.shadowOpacity = 0
        }
    }

    private var lastGlassTintKey: (StageColor, Bool)?

    private func updateGlassTint(_ color: StageColor, isDark: Bool) {
        guard stageAppearance.style == .glass, !stageAppearance.reduceTransparency else { return }
        if let key = lastGlassTintKey, key.0 == color, key.1 == isDark { return }
        lastGlassTintKey = (color, isDark)
        glassView.tintColor = color.nsColor.withAlphaComponent(isDark ? 0.12 : 0.08)
    }

    private func updateFocusIndicator(animated: Bool) {
        let isDark = stageAppearance.effectiveIsDark
        let increaseContrast = stageAppearance.increaseContrast
        let accent = content?.color.nsColor ?? .controlAccentColor

        CATransaction.begin()
        CATransaction.setDisableActions(!animated)
        if let pid = content?.focusedPID, let rect = pillFrames[pid] {
            focusIndicatorLayer.opacity = 1
            focusIndicatorLayer.bounds = CGRect(origin: .zero, size: rect.size)
            focusIndicatorLayer.position = CGPoint(x: rect.midX, y: rect.midY)
            focusIndicatorLayer.backgroundColor = accent.withAlphaComponent(isDark ? 0.24 : 0.16).cgColor
            focusIndicatorLayer.borderColor = accent.withAlphaComponent(increaseContrast ? 0.78 : (isDark ? 0.56 : 0.46)).cgColor
            focusIndicatorLayer.borderWidth = increaseContrast ? 1.25 : 1
        } else {
            focusIndicatorLayer.opacity = 0
        }
        CATransaction.commit()
    }

    private func handleTaskSelect(_ task: WorkspaceTask) {
        if task.id == content?.focusedPID, task.eligibleWindows.count > 1,
           let next = task.nextWindow(after: content?.focusedWindow) {
            model.select(next)
        } else if let target = task.preferredWindow {
            model.select(target)
        }
    }

    private func taskMenuLabel(for window: ManagedWindow) -> String {
        let rawTitle = model.title(window.id).flatMap { $0.isEmpty ? nil : $0 }
            ?? tr("Window \(window.id)", "窗口 \(window.id)")
        var label = rawTitle
        if window.isFullscreen { label += tr(" (Full screen)", "（全屏）") }
        else if window.isMinimized { label += tr(" (Minimized)", "（已最小化）") }
        else if window.isAppHidden { label += tr(" (Hidden)", "（已隐藏）") }
        return label
    }

    private func makeTaskMenu(for task: WorkspaceTask) -> NSMenu {
        model.prepareTitles(task.windows.map(\.id))
        let menu = NSMenu()
        let sorted = task.windows.sorted { $0.id < $1.id }
        var trackedItems: [(window: ManagedWindow, item: NSMenuItem)] = []
        trackedItems.reserveCapacity(sorted.count)
        for window in sorted {
            let item = ClosureMenuItem(title: taskMenuLabel(for: window)) { [weak self] in
                self?.model.select(window.id)
            }
            item.isEnabled = !window.isFullscreen
            if window.id == content?.focusedWindow { item.state = .on }
            menu.addItem(item)
            trackedItems.append((window, item))
        }
        lastTaskMenu = menu
        lastTaskMenuItems = trackedItems
        return menu
    }

    func refreshOpenTaskMenuTitles() {
        guard lastTaskMenu != nil else {
            lastTaskMenuItems.removeAll()
            return
        }
        for (window, item) in lastTaskMenuItems {
            let updated = taskMenuLabel(for: window)
            if item.title != updated { item.title = updated }
        }
    }

    private func showWorkspaceMenu(from anchor: NSView) {
        guard let content else { return }
        let menu = NSMenu()
        if content.workspaces.isEmpty {
            let item = NSMenuItem(title: content.name, action: nil, keyEquivalent: "")
            item.state = .on
            menu.addItem(item)
        } else {
            for ws in content.workspaces {
                var title = ws.name
                if ws.windowCount > 0 { title += "  (\(ws.windowCount))" }
                if let hotkey = ws.hotkey, !hotkey.isEmpty { title += "  \(hotkey)" }
                let item = ClosureMenuItem(title: title) { [weak self] in
                    self?.model.switchWorkspace(ws.id)
                }
                item.state = ws.isActive ? .on : .off
                item.image = Self.swatchImage(color: ws.color.nsColor)
                menu.addItem(item)
            }
            menu.addItem(.separator())
            menu.addItem(ClosureMenuItem(title: tr("Show All Workspaces (Hold ⌥)", "显示所有工作区（长按 ⌥）")) { [weak self] in
                self?.model.openOverview()
            })
        }
        presentMenu(menu, anchor)
    }

    private func showLayoutMenu(from anchor: NSView) {
        guard let content else { return }
        let menu = NSMenu()
        for mode in LayoutMode.allCases {
            let item = ClosureMenuItem(title: mode.title) { [weak self] in
                self?.model.setLayout(mode)
            }
            item.state = mode == content.layout ? .on : .off
            item.image = NSImage(systemSymbolName: mode.symbolName, accessibilityDescription: mode.title)
            menu.addItem(item)
        }
        presentMenu(menu, anchor)
    }

    private static var swatchCache: [StageColor: NSImage] = [:]
    private static func swatchImage(color: NSColor) -> NSImage {
        let key = StageColor(red: Double(color.redComponent), green: Double(color.greenComponent), blue: Double(color.blueComponent))
        if let cached = swatchCache[key] { return cached }
        let image = NSImage(size: NSSize(width: 10, height: 10), flipped: false) { rect in
            color.setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1)).fill()
            return true
        }
        swatchCache[key] = image
        return image
    }

    private func updateScrollFadeMask() {
        let viewportW = scrollContainer.bounds.width
        guard viewportW > 4, stripContentWidth > viewportW + 2 else {
            scrollContainer.layer?.mask = nil
            return
        }
        let offsetX = scrollView.contentView.bounds.origin.x
        let fadeStart = offsetX > 2
        let fadeEnd = offsetX + viewportW < stripContentWidth - 2
        let edgeFrac = min(0.14, 18.0 / viewportW)

        let clear = NSColor.clear.cgColor
        let opaque = NSColor.black.cgColor
        scrollMaskLayer.frame = scrollContainer.bounds
        switch (fadeStart, fadeEnd) {
        case (true, true):
            scrollMaskLayer.colors = [clear, opaque, opaque, clear]
            scrollMaskLayer.locations = [0, NSNumber(value: edgeFrac), NSNumber(value: 1 - edgeFrac), 1]
        case (true, false):
            scrollMaskLayer.colors = [clear, opaque, opaque]
            scrollMaskLayer.locations = [0, NSNumber(value: edgeFrac), 1]
        case (false, true):
            scrollMaskLayer.colors = [opaque, opaque, clear]
            scrollMaskLayer.locations = [0, NSNumber(value: 1 - edgeFrac), 1]
        case (false, false):
            scrollContainer.layer?.mask = nil
            return
        }
        scrollContainer.layer?.mask = scrollMaskLayer
    }

    override func layout() {
        super.layout()
        let maxW = max(120, bounds.width - 2 * Self.panelMargin)
        let capsuleW = fittingCapsuleWidth(maxWidth: maxW)
        let capsuleX = ((bounds.width - capsuleW) / 2).rounded()
        let capsuleY = ((bounds.height - Self.capsuleHeight) / 2).rounded()
        let capsuleRect = CGRect(x: capsuleX, y: capsuleY, width: capsuleW, height: Self.capsuleHeight)
        chromeContainer.frame = capsuleRect

        let localBounds = CGRect(origin: .zero, size: capsuleRect.size)
        classicEffectView.frame = localBounds
        opaqueView.frame = localBounds
        glassView.frame = localBounds
        innerContentView.frame = localBounds

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        classicBackingLayer.frame = localBounds
        classicInnerHighlightLayer.frame = localBounds.insetBy(dx: 1, dy: 1)
        chromeContainer.layer?.shadowPath = CGPath(roundedRect: localBounds, cornerWidth: Self.capsuleCornerRadius,
                                                   cornerHeight: Self.capsuleCornerRadius, transform: nil)

        var x = Self.innerPadX
        let switcherW = max(60, leftClusterWidth - Self.innerPadX - 4 - 28 - 6 - 1 - 6)
        switcherButton.frame = CGRect(x: x, y: (Self.capsuleHeight - 28) / 2, width: switcherW, height: 28)
        x += switcherW + 4
        layoutButton.frame = CGRect(x: x, y: (Self.capsuleHeight - 28) / 2, width: 28, height: 28)
        x += 28 + 6
        dividerLayer.frame = CGRect(x: x, y: (Self.capsuleHeight - 16) / 2, width: 1, height: 16)
        x += 1 + 6

        let stripW = max(1, capsuleW - x - Self.innerPadX)
        scrollContainer.frame = CGRect(x: x, y: 0, width: stripW, height: Self.capsuleHeight)
        scrollView.frame = scrollContainer.bounds
        documentView.frame = CGRect(x: 0, y: 0, width: max(stripW, stripContentWidth), height: Self.capsuleHeight)
        CATransaction.commit()

        updateScrollFadeMask()
    }
}

// MARK: - Workspace Backdrop

private final class WorkspaceBackdropView: NSView {
    let glass: WorkspaceGlassView
    private static let glowHeight: CGFloat = 20
    private let gradient = CAGradientLayer()
    private let hairline = CALayer()
    private var currentColor: StageColor?
    private var lastDark: Bool?
    private var lastReduced: Bool?

    init(appearance: StageAppearance) {
        glass = WorkspaceGlassView(appearance: appearance, blendingMode: .behindWindow)
        super.init(frame: .zero)
        wantsLayer = true
        addSubview(glass)
        gradient.startPoint = CGPoint(x: 0.5, y: 0.0)
        gradient.endPoint = CGPoint(x: 0.5, y: 1.0)
        gradient.actions = ["colors": NSNull(), "bounds": NSNull(), "position": NSNull()]
        layer?.addSublayer(gradient)

        hairline.actions = ["backgroundColor": NSNull(), "bounds": NSNull(), "position": NSNull()]
        layer?.addSublayer(hairline)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func update(color: StageColor, isDark: Bool, reduceTransparency: Bool, animated: Bool) {
        guard currentColor != color || lastDark != isDark || lastReduced != reduceTransparency else { return }
        currentColor = color
        lastDark = isDark
        lastReduced = reduceTransparency

        let run = {
            if reduceTransparency {
                self.gradient.isHidden = true
                self.hairline.isHidden = false
                self.hairline.backgroundColor = color.nsColor.withAlphaComponent(0.55).cgColor
            } else {
                self.hairline.isHidden = true
                self.gradient.isHidden = false
                let baseAlpha: CGFloat = isDark ? 0.24 : 0.16
                self.gradient.colors = [
                    color.nsColor.withAlphaComponent(baseAlpha).cgColor,
                    color.nsColor.withAlphaComponent(baseAlpha * 0.35).cgColor,
                    color.nsColor.withAlphaComponent(0).cgColor,
                ]
                self.gradient.locations = [0, 0.45, 1]
            }
        }
        if animated && !Motion.reduceMotion {
            CATransaction.begin()
            CATransaction.setAnimationDuration(0.24)
            run()
            CATransaction.commit()
        } else {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            run()
            CATransaction.commit()
        }
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gradient.frame = CGRect(x: 0, y: 0, width: bounds.width, height: min(Self.glowHeight, bounds.height))
        hairline.frame = CGRect(x: 0, y: 0, width: bounds.width, height: 2)
        CATransaction.commit()
    }
}

// MARK: - Controller

/// The glass workspace surface and bottom glow sit below app windows in a click-through panel.
/// Only the separate taskbar panel receives clicks.
@MainActor
final class WorkspaceSurfaceController {
    let model = WorkspaceSurfaceModel()
    private let appearance: StageAppearance
    private let backdrop = OverlayPanel(level: .init(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) + 1), interactive: false)
    private let backdropView: WorkspaceBackdropView
    private let taskbar = OverlayPanel(level: .normal)
    let taskbarView: WorkspaceTaskbarView
    private var lastContent: WorkspaceSurfaceModel.Content?
    private var isDemo = false
    private var lastPanelRectAX = CGRect.zero
    private var cover: UInt32?
    var windowsOnScreen: () -> [ScreenWindow] = { ScreenWindows.onScreen() }

    init(appearance: StageAppearance? = nil) {
        let resolved = appearance ?? .shared
        self.appearance = resolved
        taskbarView = WorkspaceTaskbarView(model: model, appearance: resolved)
        backdropView = WorkspaceBackdropView(appearance: resolved)
        backdrop.title = tr("Workspace backdrop", "工作区背景")
        backdrop.contentView = backdropView

        taskbar.title = tr("Workspace taskbar", "工作区任务栏")
        taskbar.contentView = taskbarView
    }

    var taskbarFrame: CGRect { taskbar.frame }
    var taskbarLevel: NSWindow.Level { taskbar.level }
    var taskbarWindowNumber: Int { taskbar.windowNumber }
    var taskbarCover: UInt32? { cover }
    func refreshOpenMenuTitles() { taskbarView.refreshOpenTaskMenuTitles() }

    /// Fast path when only keyboard focus moved within the currently shown workspace.
    /// Returns false if full content sync is needed (e.g. different workspace or membership changed).
    func fastUpdateFocus(workspace: WorkspaceID, focusedPID: pid_t?, focusedWindow: WindowID?, expectedMemberCount: Int) -> Bool {
        guard let current = lastContent, current.workspace == workspace,
              current.tasks.reduce(0, { $0 + $1.windows.count }) == expectedMemberCount else {
            return false
        }
        guard current.focusedPID != focusedPID || current.focusedWindow != focusedWindow else {
            if !isDemo && (focusedPID == nil || cover != nil) { updateCover() }
            return true
        }
        let updated = WorkspaceSurfaceModel.Content(
            copying: current,
            focusedPID: focusedPID,
            focusedWindow: focusedWindow
        )
        lastContent = updated
        model.content = updated
        taskbarView.updateFocusOnly(to: updated, from: current.focusedPID)
        if !isDemo && (focusedPID == nil || cover != nil) { updateCover() }
        return true
    }

    func show(_ content: WorkspaceSurfaceModel.Content, visibleFrame: CGRect, settings: StageSettings = .init(), demo: Bool) {
        isDemo = demo
        let desiredLevel: NSWindow.Level = demo ? NSWindow.Level(rawValue: StageLevel.demoDesktop.rawValue + 1) : .normal
        if taskbar.level != desiredLevel { taskbar.level = desiredLevel }

        let contentChanged = lastContent != content
        if contentChanged {
            lastContent = content
            model.content = content
            taskbarView.update(content)
        }
        if !demo {
            backdrop.place(visibleFrame)
            let glassFrame = StageGeometry.workspaceGlassFrame(visibleFrame: visibleFrame, settings: settings)
            // The backdrop view uses bottom-left coordinates; the stage uses top-left coordinates.
            let local = CGRect(x: glassFrame.minX - visibleFrame.minX, y: visibleFrame.maxY - glassFrame.maxY,
                               width: glassFrame.width, height: glassFrame.height)
            backdropView.glass.update(frame: local, color: content.color)
            backdropView.update(color: content.color, isDark: appearance.effectiveIsDark,
                                reduceTransparency: appearance.reduceTransparency, animated: contentChanged)
            if !backdrop.isVisible { backdrop.orderFrontRegardless() }
        } else if backdrop.isVisible {
            backdrop.orderOut(nil)
        }

        let band = StageGeometry.taskbarFrame(visibleFrame: visibleFrame)
        let margin = WorkspaceTaskbarView.panelMargin
        let maxCapsuleW = max(210, band.width - 2 * margin)
        let capsuleW = taskbarView.fittingCapsuleWidth(maxWidth: maxCapsuleW)
        let panelW = capsuleW + 2 * margin
        let panelH = WorkspaceTaskbarView.capsuleHeight + 2 * margin
        let capsuleTop = band.minY + (band.height - WorkspaceTaskbarView.capsuleHeight) / 2
        let panelRect = CGRect(x: band.midX - panelW / 2, y: capsuleTop - margin, width: panelW, height: panelH)
        lastPanelRectAX = panelRect
        taskbar.place(panelRect)
        if !taskbar.isVisible { taskbar.orderFrontRegardless() }
        if demo {
            cover = nil
        } else {
            updateCover()
        }
    }

    /// Steps behind unmanaged `.normal` windows overlapping the capsule so native dialogs remain clickable.
    func updateCover() {
        guard !isDemo, lastPanelRectAX.width > 0 else { return }
        guard NSEvent.pressedMouseButtons & 1 == 0 else { return }
        let capsule = lastPanelRectAX.insetBy(dx: WorkspaceTaskbarView.panelMargin, dy: WorkspaceTaskbarView.panelMargin)
        let found = StageGeometry.shelfCover(glass: capsule, windows: windowsOnScreen(),
                                             ignoring: [UInt32(taskbar.windowNumber)])
        guard found != cover else { return }
        cover = found
        if let found {
            taskbar.level = .normal
            taskbar.order(.below, relativeTo: Int(found))
        } else if taskbar.isVisible {
            taskbar.level = .normal
            taskbar.orderFrontRegardless()
        }
    }

    func updateAppearance() {
        taskbar.appearance = appearance.nsAppearance
        taskbarView.updateAppearance()
        if let content = lastContent {
            backdropView.glass.updateAppearance()
            backdropView.update(color: content.color, isDark: appearance.effectiveIsDark,
                                reduceTransparency: appearance.reduceTransparency, animated: false)
        }
    }

    func close() {
        cover = nil
        taskbar.orderOut(nil)
        backdrop.orderOut(nil)
    }
}
