import AppKit
import ApplicationServices

/// Thin, typed wrappers around the Accessibility C API.
extension AXUIElement {
    private func copy(_ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(self, attribute as CFString, &value) == .success else { return nil }
        return value
    }

    func string(_ attribute: String) -> String? { copy(attribute) as? String }

    func bool(_ attribute: String) -> Bool? { (copy(attribute) as? NSNumber)?.boolValue }

    func element(_ attribute: String) -> AXUIElement? {
        guard let value = copy(attribute), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    func elements(_ attribute: String) -> [AXUIElement] {
        guard let array = copy(attribute) as? [AnyObject] else { return [] }
        return array.compactMap { CFGetTypeID($0) == AXUIElementGetTypeID() ? ($0 as! AXUIElement) : nil }
    }

    private func axValue(_ attribute: String) -> AXValue? {
        guard let value = copy(attribute), CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        return (value as! AXValue)
    }

    var role: String? { string(kAXRoleAttribute) }
    var subrole: String? { string(kAXSubroleAttribute) }
    var title: String? { string(kAXTitleAttribute) }
    var isMinimized: Bool { bool(kAXMinimizedAttribute) ?? false }
    var isFullScreen: Bool { bool("AXFullScreen") ?? false }
    /// Fixed-size windows report a size attribute that cannot be set.
    var isResizable: Bool {
        var settable: DarwinBoolean = false
        guard AXUIElementIsAttributeSettable(self, kAXSizeAttribute as CFString, &settable) == .success else { return true }
        return settable.boolValue
    }
    var position: CGPoint? {
        var point = CGPoint.zero
        guard let value = axValue(kAXPositionAttribute), AXValueGetValue(value, .cgPoint, &point) else { return nil }
        return point
    }

    var size: CGSize? {
        var size = CGSize.zero
        guard let value = axValue(kAXSizeAttribute), AXValueGetValue(value, .cgSize, &size) else { return nil }
        return size
    }

    var frame: CGRect? {
        guard let position, let size else { return nil }
        return CGRect(origin: position, size: size)
    }

    /// `.cannotComplete` means the app did not answer in time; it may still apply the request later.
    @discardableResult
    func setPosition(_ point: CGPoint) -> AXError {
        var p = point
        guard let value = AXValueCreate(.cgPoint, &p) else { return .failure }
        return AXUIElementSetAttributeValue(self, kAXPositionAttribute as CFString, value)
    }

    @discardableResult
    func setSize(_ size: CGSize) -> AXError {
        var s = size
        guard let value = AXValueCreate(.cgSize, &s) else { return .failure }
        return AXUIElementSetAttributeValue(self, kAXSizeAttribute as CFString, value)
    }

    @discardableResult
    func setBool(_ attribute: String, _ value: Bool) -> Bool {
        AXUIElementSetAttributeValue(self, attribute as CFString, value as CFBoolean) == .success
    }

    func raise() { AXUIElementPerformAction(self, kAXRaiseAction as CFString) }

    var pid: pid_t? {
        var pid: pid_t = 0
        return AXUIElementGetPid(self, &pid) == .success ? pid : nil
    }

    /// Ordinary document windows only: no dialogs, palettes, sheets or native full screen.
    var isManageableWindow: Bool {
        role == kAXWindowRole && subrole == kAXStandardWindowSubrole && !isFullScreen
    }

    /// The element no longer exists (its window was closed). A busy app is not reported as gone.
    var isGone: Bool {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(self, kAXRoleAttribute as CFString, &value) == .invalidUIElement
    }
}

/// Maps AX window elements to CGWindowIDs, which ScreenCaptureKit and CGWindowList use.
///
/// The only unambiguous mapping is the private `_AXUIElementGetWindow`, resolved at runtime and
/// isolated here. Without it we fall back to matching the
/// owning process and frame against the public window list, which can be ambiguous for
/// identical overlapping windows of the same app.
enum WindowIdentity {
    private typealias GetWindow = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError

    private static let privateGetWindow: GetWindow? = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "_AXUIElementGetWindow") else { return nil }
        return unsafeBitCast(symbol, to: GetWindow.self)
    }()

    static var usesPrivateMapping: Bool { privateGetWindow != nil }

    static func windowID(of element: AXUIElement, pid: pid_t) -> CGWindowID? {
        if let getWindow = privateGetWindow {
            var id: CGWindowID = 0
            if getWindow(element, &id) == .success, id != 0 { return id }
        }
        guard let frame = element.frame else { return nil }
        let info = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let candidates = info.filter { entry in
            guard (entry[kCGWindowOwnerPID as String] as? pid_t) == pid,
                  (entry[kCGWindowLayer as String] as? Int) == 0,
                  let bounds = entry[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bounds) else { return false }
            return abs(rect.minX - frame.minX) < 2 && abs(rect.minY - frame.minY) < 2
                && abs(rect.width - frame.width) < 2 && abs(rect.height - frame.height) < 2
        }
        guard candidates.count == 1 else { return nil }
        return candidates[0][kCGWindowNumber as String] as? CGWindowID
    }
}

/// Hashable wrapper so AX elements can key dictionaries (CFEqual / CFHash semantics).
struct AXElementKey: Hashable {
    let element: AXUIElement
    static func == (lhs: Self, rhs: Self) -> Bool { CFEqual(lhs.element, rhs.element) }
    func hash(into hasher: inout Hasher) { hasher.combine(CFHash(element)) }
}
