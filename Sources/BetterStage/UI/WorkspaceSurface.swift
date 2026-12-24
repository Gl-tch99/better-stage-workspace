import AppKit
import Observation
import QuartzCore
import WorkspaceCore

struct WorkspaceTask: Identifiable, Equatable {
    let id: pid_t, name: String, windows: [ManagedWindow]
    let isZoomedApp: Bool
    let isZoomTucked: Bool
    init(id: pid_t, name: String, windows: [ManagedWindow], isZoomedApp: Bool = false, isZoomTucked: Bool = false) {
        self.id = id; self.name = name; self.windows = windows
        self.isZoomedApp = isZoomedApp; self.isZoomTucked = isZoomTucked
    }
    var preferredWindow: WindowID? { (windows.first { !$0.isSuspended } ?? windows.first { !$0.isFullscreen })?.id }
    var eligibleWindows: [ManagedWindow] { windows.filter { !$0.isFullscreen } }
    var isAllSuspended: Bool { windows.allSatisfy(\.isSuspended) }
    var isAppHidden: Bool { isAllSuspended && windows.contains(where: \.isAppHidden) }
    var isMinimizedOnly: Bool { isAllSuspended && !isAppHidden && windows.contains(where: \.isMinimized) }
    var isFullscreenOnly: Bool { preferredWindow == nil }

    func nextWindow(after current: WindowID?) -> WindowID? {
        let sorted = eligibleWindows.sorted { $0.id < $1.id }; guard sorted.count > 1 else { return preferredWindow }
        if let current, let i = sorted.firstIndex(where: { $0.id == current }) { return sorted[(i + 1) % sorted.count].id }
        return preferredWindow
    }
}

struct WorkspaceSummary: Identifiable, Equatable {
    let id: WorkspaceID, index: Int, name: String, color: StageColor, layout: LayoutMode, windowCount: Int, hotkey: String?, isActive: Bool
}

@MainActor @Observable
final class WorkspaceSurfaceModel {
    struct Content: Equatable {
        let workspace: WorkspaceID, name: String, color: StageColor, layout: LayoutMode
        let tasks: [WorkspaceTask], focusedPID: pid_t?, focusedWindow: WindowID?, workspaces: [WorkspaceSummary]
        let zoomedWindow: WindowID?, tuckedWindows: Set<WindowID>, canZoom: Bool, zoomHotkey: String?
        var isZoomed: Bool { zoomedWindow != nil }
        init(workspace ws: Workspace, windows: [WindowID: ManagedWindow], focus: WindowID?, appName: (pid_t) -> String,
             workspaces: [WorkspaceSummary] = [], zoomedWindow: WindowID? = nil, tuckedWindows: Set<WindowID> = [],
             canZoom: Bool = false, zoomHotkey: String? = nil) {
            workspace = ws.id; name = ws.name ?? tr("Workspace \(ws.index)", "工作区 \(ws.index)"); color = ws.color; layout = ws.layout
            self.zoomedWindow = zoomedWindow; self.tuckedWindows = tuckedWindows; self.canZoom = canZoom; self.zoomHotkey = zoomHotkey
            let members = ws.windowOrder.compactMap { windows[$0] }
            let grouped = Dictionary(grouping: members, by: \.pid).map { pid, wins in
                let zoomedApp = zoomedWindow.map { z in wins.contains { $0.id == z } } ?? false
                let liveWins = wins.filter { !$0.isSuspended }
                let tucked = zoomedWindow != nil && !zoomedApp && !liveWins.isEmpty && liveWins.allSatisfy { tuckedWindows.contains($0.id) }
                return WorkspaceTask(id: pid, name: appName(pid), windows: wins, isZoomedApp: zoomedApp, isZoomTucked: tucked)
            }
            tasks = grouped.count <= 1 ? grouped : grouped.sorted {
                let order = $0.name.localizedStandardCompare($1.name); return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
            }
            let fm = members.first { $0.id == focus && !$0.isSuspended }
            focusedPID = fm?.pid; focusedWindow = fm?.id; self.workspaces = workspaces
        }
        init(copying base: Content, focusedPID: pid_t?, focusedWindow: WindowID?) {
            workspace = base.workspace; name = base.name; color = base.color; layout = base.layout
            tasks = base.tasks; self.focusedPID = focusedPID; self.focusedWindow = focusedWindow; workspaces = base.workspaces
            zoomedWindow = base.zoomedWindow; tuckedWindows = base.tuckedWindows; canZoom = base.canZoom; zoomHotkey = base.zoomHotkey
        }
    }
    var content: Content?
    @ObservationIgnored var icon: (pid_t) -> CGImage? = { _ in nil }
    @ObservationIgnored var title: (WindowID) -> String? = { _ in nil }
    @ObservationIgnored var prepareTitles: ([WindowID]) -> Void = { _ in }
    @ObservationIgnored var select: (WindowID) -> Void = { _ in }
    @ObservationIgnored var setLayout: (LayoutMode) -> Void = { _ in }
    @ObservationIgnored var switchWorkspace: (WorkspaceID) -> Void = { _ in }
    @ObservationIgnored var moveWindow: (WindowID, WorkspaceID) -> Void = { _, _ in }
    @ObservationIgnored var openOverview: () -> Void = {}
    @ObservationIgnored var toggleZoom: () -> Void = {}
    @ObservationIgnored var zoomWindow: (WindowID) -> Void = { _ in }
}

private extension NSColor {
    static func dyn(_ dark: Bool, _ d: NSColor, _ l: NSColor) -> NSColor { dark ? d : l }
    static func mono(_ dark: Bool, _ dA: CGFloat, _ lA: CGFloat) -> NSColor { (dark ? NSColor.white : .black).withAlphaComponent(dark ? dA : lA) }
}
private extension CALayer {
    func style(radius: CGFloat = 0, continuous: Bool = true, keys: [String] = ["backgroundColor", "bounds", "position"]) {
        if radius > 0 { cornerRadius = radius; cornerCurve = continuous ? .continuous : .circular }
        actions = Dictionary(uniqueKeysWithValues: keys.map { ($0, NSNull()) })
    }
}

private class HoverPillControl: NSView {
    private static var widthCache: [String: CGFloat] = [:]
    static func measure(_ text: String, font: NSFont, tag: String) -> CGFloat {
        let key = "\(tag)|\(text)"; if let c = widthCache[key] { return c }
        let w = ceil((text as NSString).size(withAttributes: [.font: font]).width) + 6
        if widthCache.count > 256 { widthCache.removeAll(keepingCapacity: true) }; widthCache[key] = w; return w
    }
    let hoverLayer = CALayer(); var isDark = false, onPopUpMenu: (NSView) -> Void = { _ in }, onSecondaryAction: ((NSView) -> Void)?
    override init(frame: NSRect) {
        super.init(frame: frame); wantsLayer = true; layer?.style(radius: 14, keys: [])
        hoverLayer.style(radius: 14, keys: ["opacity", "backgroundColor"]); hoverLayer.opacity = 0; layer?.addSublayer(hoverLayer)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func isAccessibilityEnabled() -> Bool { true }
    override func updateTrackingAreas() { super.updateTrackingAreas(); installTrackingArea(self) }
    override func mouseEntered(with event: NSEvent) { hoverLayer.opacity = 1 }
    override func mouseExited(with event: NSEvent) { hoverLayer.opacity = 0 }
    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control), let secondary = onSecondaryAction { secondary(self); return }
        animateScale(0.965)
    }
    override func mouseUp(with event: NSEvent) {
        animateScale(1.0)
        guard bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        onPopUpMenu(self)
    }
    override func rightMouseDown(with event: NSEvent) {
        if let secondary = onSecondaryAction { secondary(self) } else { onPopUpMenu(self) }
    }
    override func accessibilityPerformPress() -> Bool { onPopUpMenu(self); return true }
    override func accessibilityPerformShowMenu() -> Bool { accessibilityPerformPress() }
    func updateHoverColor() { hoverLayer.backgroundColor = NSColor.mono(isDark, 0.10, 0.07).cgColor }
    func animateScale(_ scale: CGFloat) {
        guard let layer else { return }
        CATransaction.begin()
        if Motion.reduceMotion { CATransaction.setDisableActions(true) }
        else { CATransaction.setAnimationDuration(0.14); CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut)) }
        if abs(scale - 1.0) < 0.001 {
            layer.transform = CATransform3DIdentity
        } else {
            let cx = bounds.midX, cy = bounds.midY
            var t = CATransform3DMakeTranslation(cx, cy, 0)
            t = CATransform3DScale(t, scale, scale, 1)
            t = CATransform3DTranslate(t, -cx, -cy, 0)
            layer.transform = t
        }
        CATransaction.commit()
    }
    override func layout() { super.layout(); CATransaction.begin(); CATransaction.setDisableActions(true); hoverLayer.frame = bounds; CATransaction.commit() }
}

private final class TaskPillView: HoverPillControl {
    private static let titleFont = NSFont.systemFont(ofSize: 12, weight: .medium), selectedFont = NSFont.systemFont(ofSize: 12, weight: .semibold)
    private static let badgeFont = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .semibold), maxTitleWidth: CGFloat = 148
    private let iconLayer = CALayer(), fallbackIcon = NSImageView(), titleField = NSTextField(labelWithString: "")
    private let badgeBg = CALayer(), badgeField = NSTextField(labelWithString: ""), statusIcon = NSImageView()
    private var task: WorkspaceTask?, isSelected = false, isHovered = false, increaseContrast = false, accentColor = StageColor.palette[0]
    private var cachedPID: pid_t?, cachedIcon: CGImage?, measuredWidth: CGFloat = 60
    var onSelect: (WorkspaceTask) -> Void = { _ in }, onHoverStart: (WorkspaceTask) -> Void = { _ in }, onMakeContextMenu: (WorkspaceTask) -> NSMenu = { _ in NSMenu() }
    var onShowMenu: (NSView, NSMenu) -> Void = { $1.popUp(positioning: nil, at: NSPoint(x: 0, y: $0.bounds.height + 6), in: $0) }
    var titleColor: NSColor? { titleField.textColor }
    var iconOpacity: Float { iconLayer.opacity }

    override init(frame: NSRect) {
        super.init(frame: frame)
        iconLayer.contentsGravity = .resizeAspect; iconLayer.style(keys: ["contents", "position", "bounds"]); layer?.addSublayer(iconLayer)
        fallbackIcon.image = NSImage(systemSymbolName: "macwindow", accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 12, weight: .medium))
        fallbackIcon.imageScaling = .scaleProportionallyDown; fallbackIcon.isHidden = true; addSubview(fallbackIcon)
        titleField.font = Self.titleFont; titleField.lineBreakMode = .byTruncatingTail; titleField.maximumNumberOfLines = 1
        titleField.cell?.truncatesLastVisibleLine = true; titleField.isSelectable = false; addSubview(titleField)
        badgeBg.style(radius: 7); layer?.addSublayer(badgeBg)
        badgeField.font = Self.badgeFont; badgeField.alignment = .center; badgeField.isSelectable = false; addSubview(badgeField)
        statusIcon.imageScaling = .scaleProportionallyDown; statusIcon.isHidden = true; addSubview(statusIcon)
    }

    override func mouseEntered(with event: NSEvent) {
        if let task { onHoverStart(task) }; if task?.isFullscreenOnly == false { isHovered = true; hoverLayer.opacity = isSelected ? 0 : 1 }
    }
    override func mouseExited(with event: NSEvent) { isHovered = false; hoverLayer.opacity = 0 }
    override func mouseDown(with event: NSEvent) {
        guard let task else { return }; if event.modifierFlags.contains(.control) { NSMenu.popUpContextMenu(onMakeContextMenu(task), with: event, for: self); return }
        if !task.isFullscreenOnly { animateScale(0.965) }
    }
    override func mouseUp(with event: NSEvent) { animateScale(1.0); guard let task, !task.isFullscreenOnly, bounds.contains(convert(event.locationInWindow, from: nil)) else { return }; onSelect(task) }
    override func rightMouseDown(with event: NSEvent) { if let task { NSMenu.popUpContextMenu(onMakeContextMenu(task), with: event, for: self) } }
    override func menu(for event: NSEvent) -> NSMenu? { task.map(onMakeContextMenu) }
    override func isAccessibilityEnabled() -> Bool { !(task?.isFullscreenOnly ?? false) }
    override func accessibilityPerformPress() -> Bool { guard let task, !task.isFullscreenOnly else { return false }; onSelect(task); return true }
    override func accessibilityPerformShowMenu() -> Bool { guard let task, !task.windows.isEmpty else { return false }; onShowMenu(self, onMakeContextMenu(task)); return true }

    func update(task: WorkspaceTask, selected: Bool, icon: CGImage?, accent: StageColor, isDark: Bool, increaseContrast: Bool) -> CGFloat {
        let nameChg = self.task?.name != task.name, countChg = self.task?.windows.count != task.windows.count
        let stateChg = isSelected != selected || self.task?.isAllSuspended != task.isAllSuspended || self.task?.isAppHidden != task.isAppHidden
            || self.task?.isMinimizedOnly != task.isMinimizedOnly || self.task?.isFullscreenOnly != task.isFullscreenOnly
            || self.task?.isZoomTucked != task.isZoomTucked || self.task?.isZoomedApp != task.isZoomedApp
            || self.isDark != isDark || self.increaseContrast != increaseContrast || self.accentColor != accent
        self.task = task; isSelected = selected; self.isDark = isDark; self.increaseContrast = increaseContrast; self.accentColor = accent
        if cachedPID != task.id || cachedIcon !== icon { cachedPID = task.id; cachedIcon = icon; iconLayer.contents = icon; iconLayer.isHidden = icon == nil; fallbackIcon.isHidden = icon != nil }
        if nameChg { titleField.stringValue = task.name }
        if countChg { let show = task.windows.count > 1; badgeBg.isHidden = !show; badgeField.isHidden = !show; if show { badgeField.stringValue = String(task.windows.count) } }
        if nameChg || stateChg {
            titleField.font = selected ? Self.selectedFont : Self.titleFont; applyVisualState(task: task, selected: selected, accent: accent, isDark: isDark, hc: increaseContrast)
            applyAccessibility(task: task, selected: selected); measuredWidth = computeWidth(task: task)
        } else if countChg { measuredWidth = computeWidth(task: task) }
        return measuredWidth
    }

    private func applyVisualState(task: WorkspaceTask, selected: Bool, accent: StageColor, isDark: Bool, hc: Bool) {
        let tucked = task.isZoomTucked && !task.isAllSuspended && !task.isFullscreenOnly
        let a: CGFloat = task.isFullscreenOnly ? 0.48 : task.isAllSuspended ? 0.62 : tucked ? (hc ? 0.72 : 0.55) : selected ? 1.0 : (hc ? 0.96 : 0.88)
        let fg = NSColor.mono(isDark, a, a); titleField.textColor = fg; fallbackIcon.contentTintColor = fg
        iconLayer.opacity = Float(task.isFullscreenOnly ? 0.55 : task.isAllSuspended ? 0.68 : tucked ? (hc ? 0.72 : 0.55) : 1.0)
        badgeField.textColor = NSColor.mono(isDark, selected ? 0.96 : 0.78, selected ? 0.92 : 0.74)
        badgeBg.backgroundColor = (selected && task.windows.count > 1)
            ? accent.nsColor.withAlphaComponent(isDark ? 0.34 : 0.22).cgColor
            : NSColor.mono(isDark, selected ? 0.18 : 0.12, selected ? 0.13 : 0.08).cgColor
        let st: (String, String)? = task.isFullscreenOnly ? ("arrow.up.left.and.arrow.down.right", tr("\(task.name) — In native full screen", "\(task.name) — 处于系统全屏"))
            : task.isAppHidden ? ("eye.slash", tr("\(task.name) — Hidden (click to show)", "\(task.name) — 已隐藏（点按显示）"))
            : task.isMinimizedOnly ? ("minus.circle", tr("\(task.name) — Minimized (click to restore)", "\(task.name) — 已最小化（点按恢复）")) : nil
        if let st {
            statusIcon.isHidden = false; statusIcon.image = NSImage(systemSymbolName: st.0, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 9.5, weight: .semibold))
            statusIcon.contentTintColor = NSColor.mono(isDark, 0.60, 0.55); toolTip = st.1
        } else {
            statusIcon.isHidden = true
            toolTip = tucked
                ? tr("\(task.name) — Tucked while zoomed (click to restore & focus)", "\(task.name) — 放大期间暂存（点按恢复平铺并聚焦）")
                : (task.windows.count > 1 && selected ? tr("\(task.name) (\(task.windows.count) windows · click to cycle)", "\(task.name)（\(task.windows.count) 个窗口 · 点按轮换）") : task.name)
        }
        updateHoverColor(); hoverLayer.opacity = (isHovered && !isSelected) ? 1 : 0
    }

    private func applyAccessibility(task: WorkspaceTask, selected: Bool) {
        setAccessibilityElement(true); setAccessibilityRole(.button); setAccessibilityIdentifier("workspace-task-\(task.id)")
        setAccessibilityLabel(task.name); setAccessibilitySelected(selected); setAccessibilityEnabled(!task.isFullscreenOnly)
        var p: [String] = []; if selected { p.append(tr("Focused", "已聚焦")) }
        if task.isZoomedApp { p.append(tr("Zoomed", "已放大")) } else if task.isZoomTucked { p.append(tr("Tucked while zoomed", "放大期间暂存")) }
        if task.windows.count > 1 { p.append(tr("\(task.windows.count) windows", "\(task.windows.count) 个窗口")) }
        if task.isAppHidden { p.append(tr("Hidden", "已隐藏")) } else if task.isMinimizedOnly { p.append(tr("Minimized", "已最小化")) } else if task.isFullscreenOnly { p.append(tr("Full screen", "全屏")) }
        setAccessibilityValue(p.joined(separator: " · "))
    }

    private func computeWidth(task: WorkspaceTask) -> CGFloat {
        let tw = min(Self.measure(task.name, font: isSelected ? Self.selectedFont : Self.titleFont, tag: isSelected ? "p1" : "p0"), Self.maxTitleWidth)
        return 40 + tw + (statusIcon.isHidden ? 0 : 15) + (task.windows.count > 1 ? 4 + max(18, Self.measure(String(task.windows.count), font: Self.badgeFont, tag: "b") + 2) : 0)
    }

    override func layout() {
        super.layout(); CATransaction.begin(); CATransaction.setDisableActions(true)
        let h = bounds.height; var x: CGFloat = 8; let ir = CGRect(x: x, y: (h - 18) / 2, width: 18, height: 18); iconLayer.frame = ir; fallbackIcon.frame = ir; x += 23
        let count = task?.windows.count ?? 0, bw = count > 1 ? max(18, Self.measure(String(count), font: Self.badgeFont, tag: "b") + 2) : 0, sw: CGFloat = statusIcon.isHidden ? 0 : 12
        let textW = max(12, bounds.width - x - 9 - (bw > 0 ? bw + 4 : 0) - (sw > 0 ? sw + 3 : 0))
        titleField.frame = CGRect(x: x - 2, y: (h - 16) / 2 + 0.5, width: textW + 2, height: 16); x += textW
        if sw > 0 { x += 3; statusIcon.frame = CGRect(x: x, y: (h - 12) / 2, width: 12, height: 12); x += sw }
        if bw > 0 { x += 4; let br = CGRect(x: x, y: (h - 15) / 2, width: bw, height: 15); badgeBg.frame = br; badgeField.frame = CGRect(x: br.minX, y: br.minY + 1, width: bw, height: 13) }
        CATransaction.commit()
    }
}

private final class WorkspaceSwitcherButton: HoverPillControl {
    private static let font = NSFont.systemFont(ofSize: 12.5, weight: .semibold), maxLabelWidth: CGFloat = 136
    private let restBgLayer = CALayer(), dotLayer = CALayer(), labelField = NSTextField(labelWithString: ""), chevronView = NSImageView(); private var labelWidth: CGFloat = 40
    var labelColor: NSColor? { labelField.textColor }
    override init(frame: NSRect) {
        super.init(frame: frame)
        restBgLayer.style(radius: 14, keys: ["backgroundColor", "borderColor", "bounds", "position"])
        restBgLayer.borderWidth = 0.6
        layer?.insertSublayer(restBgLayer, below: hoverLayer)
        dotLayer.style(radius: 4, keys: ["backgroundColor", "shadowColor"]); dotLayer.shadowRadius = 3; dotLayer.shadowOpacity = 0.65; dotLayer.shadowOffset = .zero
        layer?.addSublayer(dotLayer)
        labelField.font = Self.font; labelField.lineBreakMode = .byTruncatingTail; labelField.maximumNumberOfLines = 1
        labelField.cell?.truncatesLastVisibleLine = true; labelField.isSelectable = false; addSubview(labelField)
        chevronView.image = NSImage(systemSymbolName: "chevron.up.chevron.down", accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 9, weight: .semibold))
        chevronView.imageScaling = .scaleProportionallyDown; addSubview(chevronView)
        setAccessibilityElement(true); setAccessibilityRole(.popUpButton); setAccessibilityIdentifier("workspace-switcher")
    }
    func update(name: String, color: StageColor, isDark: Bool) -> CGFloat {
        self.isDark = isDark; if labelField.stringValue != name { labelField.stringValue = name; labelWidth = min(Self.measure(name, font: Self.font, tag: "sw"), Self.maxLabelWidth) }
        let c = color.nsColor
        restBgLayer.backgroundColor = c.withAlphaComponent(isDark ? 0.14 : 0.09).cgColor
        restBgLayer.borderColor = c.withAlphaComponent(isDark ? 0.28 : 0.22).cgColor
        dotLayer.backgroundColor = c.cgColor; dotLayer.shadowColor = c.cgColor; labelField.textColor = isDark ? .white : .black
        chevronView.contentTintColor = NSColor.mono(isDark, 0.62, 0.55); updateHoverColor()
        setAccessibilityLabel(name); setAccessibilityValue(tr("Switch workspace", "切换工作区"))
        toolTip = tr("Switch workspace · Right-click for Overview", "切换工作区 · 右键打开总览") + " · " + name; return 44 + labelWidth
    }
    override func layout() {
        super.layout(); CATransaction.begin(); CATransaction.setDisableActions(true); let h = bounds.height
        restBgLayer.frame = bounds
        dotLayer.frame = CGRect(x: 10, y: (h - 8) / 2, width: 8, height: 8); labelField.frame = CGRect(x: 21, y: (h - 16) / 2 + 0.5, width: max(12, bounds.width - 41), height: 16)
        chevronView.frame = CGRect(x: bounds.width - 18, y: (h - 11) / 2, width: 10, height: 11); CATransaction.commit()
    }
}

private final class LayoutPickerButton: HoverPillControl {
    private let iconView = NSImageView(); private var currentMode: LayoutMode?
    override init(frame: NSRect) {
        super.init(frame: frame); iconView.imageScaling = .scaleProportionallyDown; addSubview(iconView)
        setAccessibilityElement(true); setAccessibilityRole(.popUpButton); setAccessibilityIdentifier("workspace-layout"); setAccessibilityLabel(tr("Workspace layout", "工作区布局"))
    }
    func update(layout mode: LayoutMode, isDark: Bool) {
        self.isDark = isDark
        if currentMode != mode {
            currentMode = mode; iconView.image = NSImage(systemSymbolName: mode.symbolName, accessibilityDescription: mode.title)?.withSymbolConfiguration(.init(pointSize: 12, weight: .medium))
            setAccessibilityValue(mode.title); toolTip = tr("Workspace layout", "工作区布局") + " · " + mode.title
        }
        iconView.contentTintColor = NSColor.mono(isDark, 0.88, 0.86); updateHoverColor()
    }
    override func layout() { super.layout(); iconView.frame = CGRect(x: (bounds.width - 16) / 2, y: (bounds.height - 16) / 2, width: 16, height: 16) }
}

private final class ZoomToggleButton: HoverPillControl {
    private static let labelFont = NSFont.systemFont(ofSize: 11.5, weight: .semibold)
    private let restBgLayer = CALayer(), iconView = NSImageView(), labelField = NSTextField(labelWithString: "")
    private var showingZoomed = false
    override init(frame: NSRect) {
        super.init(frame: frame)
        restBgLayer.style(radius: 14, keys: ["backgroundColor", "borderColor", "bounds", "position"])
        restBgLayer.isHidden = true
        layer?.insertSublayer(restBgLayer, below: hoverLayer)
        iconView.imageScaling = .scaleProportionallyDown; addSubview(iconView)
        labelField.font = Self.labelFont; labelField.lineBreakMode = .byTruncatingTail; labelField.maximumNumberOfLines = 1
        labelField.isSelectable = false; labelField.isHidden = true; addSubview(labelField)
        setAccessibilityElement(true); setAccessibilityRole(.button); setAccessibilityIdentifier("workspace-zoom")
    }
    func update(isZoomed: Bool, tuckedCount: Int, color: StageColor, hotkey: String?, isDark: Bool, increaseContrast: Bool) -> CGFloat {
        self.isDark = isDark; showingZoomed = isZoomed; updateHoverColor()
        let suffix = hotkey.flatMap { $0.isEmpty ? nil : " (\($0))" } ?? ""
        if !isZoomed {
            restBgLayer.isHidden = true; labelField.isHidden = true
            iconView.image = NSImage(systemSymbolName: "arrow.up.left.and.arrow.down.right", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 11.5, weight: .medium))
            iconView.contentTintColor = NSColor.mono(isDark, 0.86, 0.82)
            toolTip = tr("Zoom focused window", "全屏放大当前窗口") + suffix
            setAccessibilityLabel(tr("Zoom window", "全屏放大窗口"))
            setAccessibilityValue(tr("Off", "未放大"))
            return 28
        }
        let c = color.nsColor
        restBgLayer.isHidden = false
        restBgLayer.backgroundColor = c.withAlphaComponent(isDark ? 0.28 : 0.20).cgColor
        restBgLayer.borderColor = c.withAlphaComponent(increaseContrast ? 0.92 : (isDark ? 0.65 : 0.55)).cgColor
        restBgLayer.borderWidth = increaseContrast ? 1.4 : 0.9
        let fg = isDark ? NSColor.white : (c.blended(withFraction: 0.35, of: .black) ?? .black)
        iconView.image = NSImage(systemSymbolName: "arrow.down.right.and.arrow.up.left", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 10.5, weight: .bold))
        iconView.contentTintColor = fg
        let text = tr("Restore · +\(tuckedCount)", "还原 · +\(tuckedCount)")
        labelField.stringValue = text; labelField.textColor = fg; labelField.isHidden = false
        toolTip = tr("Restore tiled layout (\(tuckedCount) tucked)", "恢复平铺布局（已暂存 \(tuckedCount) 个窗口）") + suffix
        setAccessibilityLabel(tr("Restore tiled layout", "恢复平铺布局"))
        setAccessibilityValue(tr("Zoomed · \(tuckedCount) tucked", "已放大 · 暂存 \(tuckedCount) 个窗口"))
        return 34 + Self.measure(text, font: Self.labelFont, tag: "zr")
    }
    override func layout() {
        super.layout(); CATransaction.begin(); CATransaction.setDisableActions(true)
        restBgLayer.frame = bounds
        let h = bounds.height
        if showingZoomed {
            iconView.frame = CGRect(x: 8, y: (h - 14) / 2, width: 14, height: 14)
            labelField.frame = CGRect(x: 24, y: (h - 15) / 2 + 0.5, width: max(12, bounds.width - 32), height: 15)
        } else {
            iconView.frame = CGRect(x: (bounds.width - 16) / 2, y: (h - 16) / 2, width: 16, height: 16)
        }
        CATransaction.commit()
    }
}

private final class TaskScrollView: NSScrollView {
    var onScrollOffsetChange: () -> Void = {}
    override func scrollWheel(with event: NSEvent) {
        guard let doc = documentView, doc.frame.width > contentView.bounds.width + 1 else { super.scrollWheel(with: event); return }
        let delta = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) ? -event.scrollingDeltaX : -event.scrollingDeltaY
        contentView.setBoundsOrigin(NSPoint(x: min(max(0, contentView.bounds.origin.x + delta), max(0, doc.frame.width - contentView.bounds.width)), y: 0))
        reflectScrolledClipView(contentView); onScrollOffsetChange()
    }
}

@MainActor
final class WorkspaceTaskbarView: NSView {
    static let capsuleHeight: CGFloat = 38, capsuleCornerRadius: CGFloat = 19, panelMargin: CGFloat = 12
    private static let pillHeight: CGFloat = 28, pillSpacing: CGFloat = 4, innerPadX: CGFloat = 8
    private let model: WorkspaceSurfaceModel, stageAppearance: StageAppearance
    private let chrome = NSView(), opaqueView = NSView(), glassView = NSGlassEffectView(), innerContent = NSView()
    private let switcherButton = WorkspaceSwitcherButton(), layoutButton = LayoutPickerButton(), zoomButton = ZoomToggleButton(), dividerLayer = CALayer()
    private let scrollContainer = NSView(), scrollMaskLayer = CAGradientLayer(), scrollView = TaskScrollView(), documentView = NSView()
    private let focusIndicator = CALayer(), focusPip = CALayer(), emptyLabel = NSTextField(labelWithString: tr("No open apps", "没有打开的程序"))
    private var pillPool: [TaskPillView] = [], pillFrames: [pid_t: CGRect] = [:], content: WorkspaceSurfaceModel.Content?, lastWorkspace: WorkspaceID?
    private var cachedCapsuleWidth: CGFloat = 240, leftClusterWidth: CGFloat = 110, zoomButtonWidth: CGFloat = 0, stripContentWidth: CGFloat = 100
    private var lastGlassTintKey: (StageColor, Bool)?, lastTaskMenuItems: [(window: ManagedWindow, item: NSMenuItem)] = []; private weak var lastTaskMenu: NSMenu?

    var presentMenu: (NSMenu, NSView) -> Void = { $0.popUp(positioning: nil, at: NSPoint(x: 0, y: $1.bounds.height + 6), in: $1) }
    var scrollFadeMask: CAGradientLayer? { scrollContainer.layer?.mask as? CAGradientLayer }
    var taskStripScrollX: CGFloat { scrollView.contentView.bounds.origin.x }
    func scrollTaskStrip(to x: CGFloat) {
        let maxX = max(0, (scrollView.documentView?.frame.width ?? 0) - scrollView.contentView.bounds.width)
        scrollView.contentView.setBoundsOrigin(NSPoint(x: min(max(0, x), maxX), y: 0)); scrollView.reflectScrolledClipView(scrollView.contentView); updateScrollFadeMask()
    }
    var currentContent: WorkspaceSurfaceModel.Content? { content }
    var focusIndicatorFrame: CGRect { focusIndicator.frame }
    var switcherLabelColor: NSColor? { switcherButton.labelColor }
    func pillFrame(for pid: pid_t) -> CGRect? { pillFrames[pid] }
    func performTaskSelect(for pid: pid_t) { if let t = content?.tasks.first(where: { $0.id == pid }) { handleTaskSelect(t) } }
    func contextMenu(for pid: pid_t) -> NSMenu? { content?.tasks.first(where: { $0.id == pid }).map(makeTaskMenu(for:)) }
    var isZoomButtonVisible: Bool { !zoomButton.isHidden }
    var zoomButtonAccessibilityLabel: String? { zoomButton.accessibilityLabel() }
    var zoomButtonAccessibilityValue: String? { zoomButton.accessibilityValue() as? String }
    func performZoomToggle() { model.toggleZoom() }
    func pillIconOpacity(for pid: pid_t) -> Float? { guard let i = content?.tasks.firstIndex(where: { $0.id == pid }), i < pillPool.count else { return nil }; return pillPool[i].iconOpacity }
    func pillTitleColor(for pid: pid_t) -> NSColor? { guard let i = content?.tasks.firstIndex(where: { $0.id == pid }), i < pillPool.count else { return nil }; return pillPool[i].titleColor }

    init(model: WorkspaceSurfaceModel, appearance: StageAppearance) {
        self.model = model; self.stageAppearance = appearance; super.init(frame: .zero); wantsLayer = true; setUpViews(); applyMaterialAndAppearance()
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    private func setUpViews() {
        chrome.wantsLayer = true; chrome.layer?.style(radius: Self.capsuleCornerRadius, keys: []); addSubview(chrome)
        opaqueView.wantsLayer = true; opaqueView.layer?.style(radius: Self.capsuleCornerRadius, keys: [])
        glassView.wantsLayer = true; glassView.style = .regular; glassView.cornerRadius = Self.capsuleCornerRadius
        switcherButton.onPopUpMenu = { [weak self] in self?.showWorkspaceMenu(from: $0) }
        switcherButton.onSecondaryAction = { [weak self] _ in self?.model.openOverview() }
        layoutButton.onPopUpMenu = { [weak self] in self?.showLayoutMenu(from: $0) }
        zoomButton.onPopUpMenu = { [weak self] _ in self?.model.toggleZoom() }
        zoomButton.isHidden = true
        dividerLayer.style(radius: 0.5, keys: ["backgroundColor"])
        scrollContainer.wantsLayer = true; scrollMaskLayer.startPoint = CGPoint(x: 0, y: 0.5); scrollMaskLayer.endPoint = CGPoint(x: 1, y: 0.5)
        scrollMaskLayer.style(keys: ["colors", "locations", "bounds", "position"])
        scrollView.drawsBackground = false; scrollView.hasHorizontalScroller = false; scrollView.hasVerticalScroller = false; scrollView.borderType = .noBorder
        scrollView.contentView.postsBoundsChangedNotifications = true; scrollView.onScrollOffsetChange = { [weak self] in self?.updateScrollFadeMask() }
        documentView.wantsLayer = true; focusIndicator.style(radius: 14, continuous: false, keys: ["backgroundColor", "borderColor", "opacity"])
        focusIndicator.borderWidth = 1; focusIndicator.opacity = 0
        focusPip.style(radius: 1.25, continuous: true, keys: ["backgroundColor", "bounds", "position"])
        focusIndicator.addSublayer(focusPip)
        let ind = SpringAction(duration: 0.34, bounce: 0.12); focusIndicator.actions?["position"] = ind; focusIndicator.actions?["bounds"] = ind
        documentView.layer?.addSublayer(focusIndicator)
        emptyLabel.font = .systemFont(ofSize: 12); emptyLabel.isSelectable = false; emptyLabel.isHidden = true; documentView.addSubview(emptyLabel)
        scrollView.documentView = documentView; scrollContainer.addSubview(scrollView)
        innerContent.layer = CALayer(); innerContent.wantsLayer = true
        innerContent.addSubview(switcherButton); innerContent.addSubview(layoutButton); innerContent.addSubview(zoomButton); innerContent.layer?.addSublayer(dividerLayer); innerContent.addSubview(scrollContainer)
    }

    func fittingCapsuleWidth(maxWidth: CGFloat) -> CGFloat { min(maxWidth, max(210, cachedCapsuleWidth)) }

    func update(_ content: WorkspaceSurfaceModel.Content, force: Bool = false) {
        if !force, let prev = self.content, prev.workspace == content.workspace, prev.name == content.name, prev.color == content.color, prev.layout == content.layout, prev.tasks == content.tasks,
           prev.zoomedWindow == content.zoomedWindow, prev.tuckedWindows == content.tuckedWindows, prev.canZoom == content.canZoom, prev.zoomHotkey == content.zoomHotkey {
            if prev.focusedPID != content.focusedPID || prev.focusedWindow != content.focusedWindow { updateFocusOnly(to: content, from: prev.focusedPID) }
            else if prev.workspaces != content.workspaces { self.content = content }
            return
        }
        let workspaceChanged = lastWorkspace != nil && lastWorkspace != content.workspace, firstLoad = lastWorkspace == nil
        self.content = content; lastWorkspace = content.workspace; let isDark = stageAppearance.effectiveIsDark, hc = stageAppearance.increaseContrast
        let showZoom = content.isZoomed || content.canZoom
        zoomButton.isHidden = !showZoom
        zoomButtonWidth = showZoom ? zoomButton.update(isZoomed: content.isZoomed, tuckedCount: content.tuckedWindows.count, color: content.color, hotkey: content.zoomHotkey, isDark: isDark, increaseContrast: hc) : 0
        leftClusterWidth = Self.innerPadX + switcherButton.update(name: content.name, color: content.color, isDark: isDark) + 45 + (showZoom ? zoomButtonWidth + 4 : 0)
        layoutButton.update(layout: content.layout, isDark: isDark)
        var x: CGFloat = 0; pillFrames.removeAll(keepingCapacity: true)
        if content.tasks.isEmpty {
            pillPool.forEach { $0.isHidden = true }; emptyLabel.isHidden = false; emptyLabel.textColor = NSColor.mono(isDark, 0.58, 0.55)
            emptyLabel.sizeToFit(); let ew = ceil(emptyLabel.frame.width) + 12
            emptyLabel.frame = CGRect(x: 6, y: (Self.capsuleHeight - 16) / 2 + 0.5, width: ew, height: 16); stripContentWidth = ew
        } else {
            emptyLabel.isHidden = true
            while pillPool.count < content.tasks.count {
                let p = TaskPillView(frame: .zero)
                p.onSelect = { [weak self] in self?.handleTaskSelect($0) }; p.onHoverStart = { [weak self] in self?.model.prepareTitles($0.windows.map(\.id)) }
                p.onMakeContextMenu = { [weak self] in self?.makeTaskMenu(for: $0) ?? NSMenu() }; p.onShowMenu = { [weak self] a, m in self?.presentMenu(m, a) }
                documentView.addSubview(p); pillPool.append(p)
            }
            for (i, pill) in pillPool.enumerated() {
                if i < content.tasks.count {
                    let task = content.tasks[i], w = pill.update(task: task, selected: task.id == content.focusedPID, icon: model.icon(task.id), accent: content.color, isDark: isDark, increaseContrast: hc)
                    let rect = CGRect(x: x, y: (Self.capsuleHeight - Self.pillHeight) / 2, width: w, height: Self.pillHeight)
                    if pill.frame != rect { pill.frame = rect }; pill.isHidden = false; pillFrames[task.id] = rect; x += w + Self.pillSpacing
                } else { pill.isHidden = true }
            }
            stripContentWidth = max(40, x - Self.pillSpacing)
        }
        cachedCapsuleWidth = leftClusterWidth + stripContentWidth + Self.innerPadX; layout()
        updateFocusIndicator(animated: !firstLoad && !workspaceChanged && !Motion.reduceMotion)
        updateGlassTint(content.color, isDark: isDark); scrollFocusedPillVisible(content.focusedPID)
    }

    func updateFocusOnly(to updated: WorkspaceSurfaceModel.Content, from oldPID: pid_t?) {
        self.content = updated; let isDark = stageAppearance.effectiveIsDark, hc = stageAppearance.increaseContrast, newPID = updated.focusedPID
        for (i, task) in updated.tasks.enumerated() where task.id == oldPID || task.id == newPID {
            _ = pillPool[i].update(task: task, selected: task.id == newPID, icon: model.icon(task.id), accent: updated.color, isDark: isDark, increaseContrast: hc)
        }
        if oldPID != newPID { updateFocusIndicator(animated: !Motion.reduceMotion) }; scrollFocusedPillVisible(newPID)
    }

    private func scrollFocusedPillVisible(_ pid: pid_t?) {
        guard let pid, let rect = pillFrames[pid], stripContentWidth > scrollContainer.bounds.width + 1 else { return }
        scrollView.contentView.scrollToVisible(rect.insetBy(dx: -12, dy: 0)); updateScrollFadeMask()
    }

    func updateAppearance() { applyMaterialAndAppearance(); if let content { update(content, force: true) } }

    private func applyMaterialAndAppearance() {
        let isDark = stageAppearance.effectiveIsDark, rt = stageAppearance.reduceTransparency, hc = stageAppearance.increaseContrast
        self.appearance = stageAppearance.nsAppearance; let mat: NSView = rt ? opaqueView : glassView
        if mat.superview !== chrome {
            glassView.contentView = nil; chrome.subviews = [mat]
            if mat === glassView { glassView.contentView = innerContent } else { mat.addSubview(innerContent) }
        }
        if rt {
            opaqueView.layer?.backgroundColor = NSColor.dyn(isDark, NSColor(white: 0.13, alpha: 0.98), NSColor(white: 0.96, alpha: 0.98)).cgColor
            opaqueView.layer?.borderWidth = hc ? 1.5 : 1; opaqueView.layer?.borderColor = NSColor.mono(isDark, hc ? 0.36 : 0.24, hc ? 0.30 : 0.20).cgColor
        } else {
            glassView.layer?.borderWidth = hc ? 1 : 0; glassView.layer?.borderColor = NSColor.mono(isDark, 0.32, 0.24).cgColor
        }
        if let l = chrome.layer {
            l.shadowColor = NSColor.black.cgColor; l.shadowRadius = 10; l.shadowOffset = CGSize(width: 0, height: -2)
            l.shadowOpacity = rt ? (isDark ? 0.42 : 0.18) : 0
        }
        dividerLayer.backgroundColor = NSColor.mono(isDark, 0.16, 0.14).cgColor; lastGlassTintKey = nil; if let content { updateGlassTint(content.color, isDark: isDark) }
    }

    private func updateGlassTint(_ color: StageColor, isDark: Bool) {
        guard !stageAppearance.reduceTransparency else { return }
        if let k = lastGlassTintKey, k.0 == color, k.1 == isDark { return }
        lastGlassTintKey = (color, isDark); glassView.tintColor = color.nsColor.withAlphaComponent(isDark ? 0.12 : 0.08)
    }

    private func updateFocusIndicator(animated: Bool) {
        let isDark = stageAppearance.effectiveIsDark, hc = stageAppearance.increaseContrast, accent = content?.color.nsColor ?? .controlAccentColor
        CATransaction.begin(); CATransaction.setDisableActions(!animated)
        if let pid = content?.focusedPID, let rect = pillFrames[pid] {
            focusIndicator.opacity = 1; focusIndicator.bounds = CGRect(origin: .zero, size: rect.size); focusIndicator.position = CGPoint(x: rect.midX, y: rect.midY)
            focusIndicator.backgroundColor = accent.withAlphaComponent(isDark ? 0.24 : 0.16).cgColor
            focusIndicator.borderColor = accent.withAlphaComponent(hc ? 0.78 : (isDark ? 0.56 : 0.46)).cgColor; focusIndicator.borderWidth = hc ? 1.25 : 1
            let pipW = min(16, max(10, rect.width * 0.22))
            focusPip.bounds = CGRect(x: 0, y: 0, width: pipW, height: 2.5)
            focusPip.position = CGPoint(x: rect.width / 2, y: 3.25)
            focusPip.backgroundColor = accent.cgColor
        } else { focusIndicator.opacity = 0 }
        CATransaction.commit()
    }

    private func handleTaskSelect(_ task: WorkspaceTask) {
        if task.id == content?.focusedPID, task.eligibleWindows.count > 1, let next = task.nextWindow(after: content?.focusedWindow) { model.select(next) }
        else if let target = task.preferredWindow { model.select(target) }
    }

    private func taskMenuLabel(for w: ManagedWindow) -> String {
        let base = model.title(w.id).flatMap { $0.isEmpty ? nil : $0 } ?? tr("Window \(w.id)", "窗口 \(w.id)")
        return base + (w.isFullscreen ? tr(" (Full screen)", "（全屏）") : w.isMinimized ? tr(" (Minimized)", "（已最小化）") : w.isAppHidden ? tr(" (Hidden)", "（已隐藏）") : "")
    }

    private func makeTaskMenu(for task: WorkspaceTask) -> NSMenu {
        model.prepareTitles(task.windows.map(\.id)); let menu = NSMenu(); var tracked: [(ManagedWindow, NSMenuItem)] = []
        for w in task.windows.sorted(by: { $0.id < $1.id }) {
            let item = ClosureMenuItem(title: taskMenuLabel(for: w)) { [weak self] in self?.model.select(w.id) }
            item.isEnabled = !w.isFullscreen; if w.id == content?.focusedWindow { item.state = .on }; menu.addItem(item); tracked.append((w, item))
        }
        if let content, content.layout == .bsp, content.canZoom || content.isZoomed,
           let tiledWin: ManagedWindow = {
               if let z = content.zoomedWindow, let zoomed = task.windows.first(where: { $0.id == z && !$0.isSuspended && !$0.isFloating }) {
                   return zoomed
               }
               if let focused = content.focusedWindow, let match = task.windows.first(where: { $0.id == focused && !$0.isSuspended && !$0.isFloating }) {
                   return match
               }
               return task.windows.first(where: { !$0.isSuspended && !$0.isFloating })
           }() {
            menu.addItem(.separator())
            let isZoomedThis = content.zoomedWindow == tiledWin.id || task.isZoomedApp
            let item = ClosureMenuItem(title: isZoomedThis ? tr("Restore Tiled Layout", "恢复平铺布局") : tr("Zoom Window", "全屏放大此窗口")) { [weak self] in
                if isZoomedThis { self?.model.toggleZoom() } else { self?.model.zoomWindow(tiledWin.id) }
            }
            item.image = NSImage(systemSymbolName: isZoomedThis ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right", accessibilityDescription: nil)
            menu.addItem(item)
        }
        if let content, let targetWindow = task.preferredWindow {
            let others = content.workspaces.filter { !$0.isActive }
            if !others.isEmpty {
                menu.addItem(.separator())
                let moveEntry = NSMenuItem(title: tr("Move to Workspace", "移至工作区"), action: nil, keyEquivalent: "")
                let sub = NSMenu()
                for ws in others {
                    let item = ClosureMenuItem(title: ws.name) { [weak self] in self?.model.moveWindow(targetWindow, ws.id) }
                    item.image = Self.swatchImage(color: ws.color.nsColor)
                    sub.addItem(item)
                }
                moveEntry.submenu = sub
                menu.addItem(moveEntry)
            }
        }
        lastTaskMenu = menu; lastTaskMenuItems = tracked; return menu
    }

    func refreshOpenTaskMenuTitles() {
        guard lastTaskMenu != nil else { lastTaskMenuItems.removeAll(); return }
        for (w, item) in lastTaskMenuItems { let u = taskMenuLabel(for: w); if item.title != u { item.title = u } }
    }

    private func showWorkspaceMenu(from anchor: NSView) {
        guard let content else { return }; let menu = NSMenu()
        if content.workspaces.isEmpty { let item = NSMenuItem(title: content.name, action: nil, keyEquivalent: ""); item.state = .on; menu.addItem(item) } else {
            for ws in content.workspaces {
                var title = ws.name + (ws.windowCount > 0 ? "  (\(ws.windowCount))" : ""); if let h = ws.hotkey, !h.isEmpty { title += "  \(h)" }
                let item = ClosureMenuItem(title: title) { [weak self] in self?.model.switchWorkspace(ws.id) }
                item.state = ws.isActive ? .on : .off; item.image = Self.swatchImage(color: ws.color.nsColor); menu.addItem(item)
            }
            menu.addItem(.separator()); menu.addItem(ClosureMenuItem(title: tr("Show All Workspaces (Hold ⌥)", "显示所有工作区（长按 ⌥）")) { [weak self] in self?.model.openOverview() })
        }
        presentMenu(menu, anchor)
    }

    private func showLayoutMenu(from anchor: NSView) {
        guard let content else { return }; let menu = NSMenu()
        for mode in LayoutMode.allCases {
            let item = ClosureMenuItem(title: mode.title) { [weak self] in self?.model.setLayout(mode) }
            item.state = mode == content.layout ? .on : .off; item.image = NSImage(systemSymbolName: mode.symbolName, accessibilityDescription: mode.title); menu.addItem(item)
        }
        presentMenu(menu, anchor)
    }

    private static var swatchCache: [StageColor: NSImage] = [:]
    private static func swatchImage(color: NSColor) -> NSImage {
        let key = StageColor(red: Double(color.redComponent), green: Double(color.greenComponent), blue: Double(color.blueComponent))
        if let c = swatchCache[key] { return c }
        let img = NSImage(size: NSSize(width: 10, height: 10), flipped: false) { r in color.setFill(); NSBezierPath(ovalIn: r.insetBy(dx: 1, dy: 1)).fill(); return true }
        swatchCache[key] = img; return img
    }

    private func updateScrollFadeMask() {
        let vw = scrollContainer.bounds.width; guard vw > 4, stripContentWidth > vw + 2 else { scrollContainer.layer?.mask = nil; return }
        let ox = scrollView.contentView.bounds.origin.x, start = ox > 2, end = ox + vw < stripContentWidth - 2; guard start || end else { scrollContainer.layer?.mask = nil; return }
        let edge = min(0.14, 18.0 / vw), clear = NSColor.clear.cgColor, opaque = NSColor.black.cgColor
        scrollMaskLayer.frame = scrollContainer.bounds
        switch (start, end) {
        case (true, true): scrollMaskLayer.colors = [clear, opaque, opaque, clear]; scrollMaskLayer.locations = [0, NSNumber(value: edge), NSNumber(value: 1 - edge), 1]
        case (true, false): scrollMaskLayer.colors = [clear, opaque, opaque]; scrollMaskLayer.locations = [0, NSNumber(value: edge), 1]
        case (false, true): scrollMaskLayer.colors = [opaque, opaque, clear]; scrollMaskLayer.locations = [0, NSNumber(value: 1 - edge), 1]
        case (false, false): scrollContainer.layer?.mask = nil; return
        }
        scrollContainer.layer?.mask = scrollMaskLayer
    }

    override func layout() {
        super.layout()
        let cw = fittingCapsuleWidth(maxWidth: max(120, bounds.width - 2 * Self.panelMargin))
        let cr = CGRect(x: ((bounds.width - cw) / 2).rounded(), y: ((bounds.height - Self.capsuleHeight) / 2).rounded(), width: cw, height: Self.capsuleHeight)
        chrome.frame = cr; let lb = CGRect(origin: .zero, size: cr.size); opaqueView.frame = lb; glassView.frame = lb; innerContent.frame = lb
        CATransaction.begin(); CATransaction.setDisableActions(true)
        chrome.layer?.shadowPath = CGPath(roundedRect: lb, cornerWidth: Self.capsuleCornerRadius, cornerHeight: Self.capsuleCornerRadius, transform: nil)
        var x = Self.innerPadX; let showZoom = !zoomButton.isHidden, zoomExtra = showZoom ? zoomButtonWidth + 4 : 0
        let swW = max(60, leftClusterWidth - Self.innerPadX - 45 - zoomExtra)
        switcherButton.frame = CGRect(x: x, y: (Self.capsuleHeight - 28) / 2, width: swW, height: 28); x += swW + 4
        layoutButton.frame = CGRect(x: x, y: (Self.capsuleHeight - 28) / 2, width: 28, height: 28); x += 28
        if showZoom {
            x += 4
            zoomButton.frame = CGRect(x: x, y: (Self.capsuleHeight - 28) / 2, width: zoomButtonWidth, height: 28)
            x += zoomButtonWidth
        }
        x += 6
        dividerLayer.frame = CGRect(x: x, y: (Self.capsuleHeight - 16) / 2, width: 1, height: 16); x += 7
        let stripW = max(1, cw - x - Self.innerPadX); scrollContainer.frame = CGRect(x: x, y: 0, width: stripW, height: Self.capsuleHeight); scrollView.frame = scrollContainer.bounds
        documentView.frame = CGRect(x: 0, y: 0, width: max(stripW, stripContentWidth), height: Self.capsuleHeight); CATransaction.commit(); updateScrollFadeMask()
    }
}

private final class WorkspaceBackdropView: NSView {
    let glass: WorkspaceGlassView, focusContainer: TileFocusContainerView; private static let glowHeight: CGFloat = 20
    private let gradient = CAGradientLayer(), hairline = CALayer(); private var currentColor: StageColor?, lastDark: Bool?, lastReduced: Bool?, lastHidden: Bool?
    init(appearance: StageAppearance) {
        glass = WorkspaceGlassView(appearance: appearance); focusContainer = TileFocusContainerView(appearance: appearance)
        super.init(frame: .zero); wantsLayer = true; addSubview(glass); addSubview(focusContainer)
        gradient.startPoint = CGPoint(x: 0.5, y: 0); gradient.endPoint = CGPoint(x: 0.5, y: 1); gradient.style(keys: ["colors", "bounds", "position"]); layer?.addSublayer(gradient)
        hairline.style(); layer?.addSublayer(hairline)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    func update(color: StageColor, isDark: Bool, reduceTransparency: Bool, hidden: Bool, animated: Bool) {
        guard currentColor != color || lastDark != isDark || lastReduced != reduceTransparency || lastHidden != hidden else { return }
        currentColor = color; lastDark = isDark; lastReduced = reduceTransparency; lastHidden = hidden; CATransaction.begin()
        if animated && !Motion.reduceMotion { CATransaction.setAnimationDuration(0.24) } else { CATransaction.setDisableActions(true) }
        if hidden {
            gradient.isHidden = true; hairline.isHidden = true
        } else if reduceTransparency {
            gradient.isHidden = true; hairline.isHidden = false; hairline.backgroundColor = color.nsColor.withAlphaComponent(0.55).cgColor
        } else {
            hairline.isHidden = true; gradient.isHidden = false; let a: CGFloat = isDark ? 0.16 : 0.10
            gradient.colors = [color.nsColor.withAlphaComponent(a).cgColor, color.nsColor.withAlphaComponent(a * 0.35).cgColor, color.nsColor.withAlphaComponent(0).cgColor]; gradient.locations = [0, 0.45, 1]
        }
        CATransaction.commit()
    }
    override func layout() {
        super.layout(); CATransaction.begin(); CATransaction.setDisableActions(true)
        gradient.frame = CGRect(x: 0, y: 0, width: bounds.width, height: min(Self.glowHeight, bounds.height)); hairline.frame = CGRect(x: 0, y: 0, width: bounds.width, height: 2); CATransaction.commit()
    }
}

@MainActor
final class WorkspaceSurfaceController {
    let model = WorkspaceSurfaceModel(); private let appearance: StageAppearance
    private let backdrop = OverlayPanel(level: .init(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) + 1), interactive: false)
    private let backdropView: WorkspaceBackdropView, taskbar = OverlayPanel(level: .normal); let taskbarView: WorkspaceTaskbarView
    private var lastContent: WorkspaceSurfaceModel.Content?, lastFocusFrameAX: CGRect?, isDemo = false, isShown = false, lastPanelRectAX = CGRect.zero, cover: UInt32?
    private var hideTaskbarWork: DispatchWorkItem?
    private var lastVisibleFrameAX = CGRect.zero
    private var isTaskbarRevealed = false
    private var pointerPollingTimer: Timer?
    var windowsOnScreen: () -> [ScreenWindow] = { ScreenWindows.onScreen() }
    var taskbarFrame: CGRect { taskbar.frame }
    var taskbarLevel: NSWindow.Level { taskbar.level }
    var taskbarWindowNumber: Int { taskbar.windowNumber }
    var taskbarCover: UInt32? { cover }
    var focusContainerFrame: CGRect? { backdropView.focusContainer.isHidden ? nil : backdropView.focusContainer.targetFrame }
    var isFocusContainerVisible: Bool { backdrop.isVisible && !backdropView.focusContainer.isHidden }
    func refreshOpenMenuTitles() { taskbarView.refreshOpenTaskMenuTitles() }

    init(appearance: StageAppearance? = nil) {
        let r = appearance ?? .shared; self.appearance = r; taskbarView = WorkspaceTaskbarView(model: model, appearance: r); backdropView = WorkspaceBackdropView(appearance: r)
        backdrop.title = tr("Workspace backdrop", "工作区背景"); backdrop.contentView = backdropView
        taskbar.title = tr("Workspace taskbar", "工作区任务栏"); taskbar.contentView = taskbarView
    }

    func fastUpdateFocus(workspace: WorkspaceID, focusedPID: pid_t?, focusedWindow: WindowID?, expectedMemberCount: Int,
                         expectedZoomedWindow: WindowID? = nil, expectedCanZoom: Bool? = nil) -> Bool {
        guard let cur = lastContent, cur.workspace == workspace, cur.tasks.reduce(0, { $0 + $1.windows.count }) == expectedMemberCount,
              cur.zoomedWindow == expectedZoomedWindow, expectedCanZoom.map({ cur.canZoom == $0 }) ?? true else { return false }
        if cur.focusedPID != focusedPID || cur.focusedWindow != focusedWindow {
            let upd = WorkspaceSurfaceModel.Content(copying: cur, focusedPID: focusedPID, focusedWindow: focusedWindow)
            lastContent = upd; model.content = upd; taskbarView.updateFocusOnly(to: upd, from: cur.focusedPID)
        }
        if !isDemo && (focusedPID == nil || cover != nil) { updateCover() }; return true
    }

    func show(_ content: WorkspaceSurfaceModel.Content, visibleFrame: CGRect, settings: StageSettings = .init(), demo: Bool, focusFrame: CGRect? = nil, animatedFocus: Bool = false) {
        isShown = true; isDemo = demo; let level: NSWindow.Level = demo ? NSWindow.Level(rawValue: StageLevel.demoDesktop.rawValue + 1) : .normal
        if taskbar.level != level { taskbar.level = level }
        let workspaceChanged = lastContent != nil && lastContent?.workspace != content.workspace, changed = lastContent != content
        if changed { lastContent = content; model.content = content; taskbarView.update(content) }
        if !demo {
            let transparent = appearance.container.isTransparent
            backdrop.place(visibleFrame); let gf = StageGeometry.workspaceGlassFrame(visibleFrame: visibleFrame, settings: settings)
            backdropView.glass.update(frame: CGRect(x: gf.minX - visibleFrame.minX, y: visibleFrame.maxY - gf.maxY, width: gf.width, height: gf.height), color: content.color)
            backdropView.update(color: content.color, isDark: appearance.effectiveIsDark, reduceTransparency: appearance.reduceTransparency, hidden: transparent, animated: changed)
            applyFocusFrame(focusFrame, color: content.color, visibleFrame: visibleFrame, animated: animatedFocus && !workspaceChanged && lastFocusFrameAX != nil)
            syncBackdropVisibility()
        } else {
            lastFocusFrameAX = nil
            backdropView.focusContainer.update(frame: nil, color: content.color, animated: false)
            if backdrop.isVisible { backdrop.orderOut(nil) }
        }
        let band = StageGeometry.taskbarFrame(visibleFrame: visibleFrame)
        let m = WorkspaceTaskbarView.panelMargin
        let pw = taskbarView.fittingCapsuleWidth(maxWidth: max(210, band.width - 2 * m)) + 2 * m
        let ph = WorkspaceTaskbarView.capsuleHeight + 2 * m
        let rect = CGRect(
            x: band.midX - pw / 2,
            y: band.minY + (band.height - WorkspaceTaskbarView.capsuleHeight) / 2 - m,
            width: pw,
            height: ph
        )

        lastVisibleFrameAX = visibleFrame
        lastPanelRectAX = rect
        taskbar.place(rect)

        if demo {
            revealTaskbar()
        } else {
            if !isTaskbarRevealed {
                taskbar.ignoresMouseEvents = true
                taskbar.orderOut(nil)
            }
            startTaskbarPointerMonitor()
        }

        if demo {
            cover = nil
        } else {
            updateCover()
        }
    }

    private func startTaskbarPointerMonitor() {
        guard pointerPollingTimer == nil else { return }
        print("Taskbar polling started")

        pointerPollingTimer = Timer.scheduledTimer(
            withTimeInterval: 0.05,
            repeats: true
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleTaskbarPointerMove()
            }
        }

        handleTaskbarPointerMove()
    }

    private func handleTaskbarPointerMove() {
        guard isShown, !isDemo else { return }

        let point = ScreenSpace.toAX(NSEvent.mouseLocation)
        print("Pointer: \(point), visible: \(lastVisibleFrameAX), taskbar: \(lastPanelRectAX), shown: \(isShown), demo: \(isDemo)")
        let triggerWidth = lastVisibleFrameAX.width * 0.4
        let triggerMinX = lastVisibleFrameAX.midX - triggerWidth / 2
        let triggerMaxX = lastVisibleFrameAX.midX + triggerWidth / 2

        let atTopEdge = point.x >= triggerMinX
            && point.x <= triggerMaxX
            && point.y <= lastVisibleFrameAX.minY + 12
        let overTaskbar = lastPanelRectAX.contains(point)

        if atTopEdge || overTaskbar {
            hideTaskbarWork?.cancel()
            hideTaskbarWork = nil
            revealTaskbar()
        } else if isTaskbarRevealed {
            scheduleTaskbarHide()
        }
    }

    private func revealTaskbar() {
        hideTaskbarWork?.cancel()
        hideTaskbarWork = nil
        isTaskbarRevealed = true
        taskbar.ignoresMouseEvents = false

        if !taskbar.isVisible {
            taskbar.orderFrontRegardless()
        }

        updateCover()
    }

    private func scheduleTaskbarHide() {
        guard hideTaskbarWork == nil else { return }

        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }

            let point = ScreenSpace.toAX(NSEvent.mouseLocation)

            let overTaskbar = self.lastPanelRectAX.contains(point)
            let atTopEdge = point.x >= self.lastVisibleFrameAX.minX
                && point.x <= self.lastVisibleFrameAX.maxX
                && point.y <= self.lastVisibleFrameAX.minY + 12

            guard !overTaskbar, !atTopEdge else {
                self.hideTaskbarWork = nil
                return
            }

            self.isTaskbarRevealed = false
            self.taskbar.ignoresMouseEvents = true
            self.taskbar.orderOut(nil)
            self.taskbar.level = .normal
            self.hideTaskbarWork = nil
        }

        hideTaskbarWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    func updateFocusHighlight(frame: CGRect?, color: StageColor, visibleFrame: CGRect, animated: Bool) {
        guard isShown, !isDemo else { return }
        applyFocusFrame(frame, color: color, visibleFrame: visibleFrame, animated: animated)
        syncBackdropVisibility()
    }

    private func applyFocusFrame(_ frame: CGRect?, color: StageColor, visibleFrame: CGRect, animated: Bool) {
        lastFocusFrameAX = frame
        let local = frame.map { CGRect(x: $0.minX - visibleFrame.minX, y: visibleFrame.maxY - $0.maxY, width: $0.width, height: $0.height) }
        backdropView.focusContainer.update(frame: local, color: color, animated: animated)
    }

    private func syncBackdropVisibility() {
        let needsBackdrop = isShown && !isDemo && (!appearance.container.isTransparent || !backdropView.focusContainer.isHidden)
        if needsBackdrop { if !backdrop.isVisible { backdrop.orderFrontRegardless() } }
        else if backdrop.isVisible { backdrop.orderOut(nil) }
    }

    func updateCover() {
        guard !isDemo, lastPanelRectAX.width > 0, NSEvent.pressedMouseButtons & 1 == 0 else { return }

        if isTaskbarRevealed {
            taskbar.level = .floating
            if !taskbar.isVisible {
                taskbar.orderFrontRegardless()
            }
            return
        }

        let found = StageGeometry.shelfCover(
            glass: lastPanelRectAX.insetBy(
                dx: WorkspaceTaskbarView.panelMargin,
                dy: WorkspaceTaskbarView.panelMargin
            ),
            windows: windowsOnScreen(),
            ignoring: [UInt32(taskbar.windowNumber)]
        )

        guard found != cover else { return }
        cover = found
        taskbar.orderBehindCover(found, defaultLevel: .normal, showWhenUncovered: taskbar.isVisible)
    }

    func updateAppearance() {
        taskbar.appearance = appearance.nsAppearance; taskbarView.updateAppearance()
        updateContainerAppearance()
    }

    func updateContainerAppearance() {
        guard let c = lastContent else { return }
        let transparent = appearance.container.isTransparent
        backdropView.glass.updateAppearance(); backdropView.focusContainer.updateAppearance()
        backdropView.update(color: c.color, isDark: appearance.effectiveIsDark, reduceTransparency: appearance.reduceTransparency, hidden: transparent, animated: false)
        syncBackdropVisibility()
    }

    func close() {
        hideTaskbarWork?.cancel()
        hideTaskbarWork = nil

        pointerPollingTimer?.invalidate()
        pointerPollingTimer = nil

        isTaskbarRevealed = false
        isShown = false
        cover = nil
        lastFocusFrameAX = nil

        backdropView.focusContainer.update(
            frame: nil,
            color: lastContent?.color ?? StageColor.palette[0],
            animated: false
        )

        taskbar.orderOut(nil)
        backdrop.orderOut(nil)
    }
}
