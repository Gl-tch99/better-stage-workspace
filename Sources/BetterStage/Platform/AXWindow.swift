import AppKit
@preconcurrency import ApplicationServices
@preconcurrency import CoreFoundation

extension AXUIElement {
    private func copy(_ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(self, attribute as CFString, &value) == .success ? value : nil
    }

    private func copyMany(_ attrs: CFArray) -> [AnyObject]? {
        var raw: CFArray?
        return AXUIElementCopyMultipleAttributeValues(self, attrs, [], &raw) == .success ? raw as? [AnyObject] : nil
    }

    private static func unpack<T: BitwiseCopyable>(_ ref: AnyObject?, type: AXValueType, initial: T) -> T? {
        guard let ref, CFGetTypeID(ref) == AXValueGetTypeID() else { return nil }
        var out = initial
        return AXValueGetValue((ref as! AXValue), type, &out) ? out : nil
    }

    func string(_ attribute: String) -> String? { copy(attribute) as? String }
    func bool(_ attribute: String) -> Bool? { (copy(attribute) as? NSNumber)?.boolValue }
    func element(_ attribute: String) -> AXUIElement? {
        guard let v = copy(attribute), CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return (v as! AXUIElement)
    }
    func elements(_ attribute: String) -> [AXUIElement] {
        (copy(attribute) as? [AnyObject])?.compactMap { CFGetTypeID($0) == AXUIElementGetTypeID() ? ($0 as! AXUIElement) : nil } ?? []
    }

    var role: String? { string(kAXRoleAttribute) }
    var subrole: String? { string(kAXSubroleAttribute) }
    var title: String? { string(kAXTitleAttribute) }
    var url: URL? { copy(kAXURLAttribute) as? URL }
    var isFullScreen: Bool { bool("AXFullScreen") ?? false }
    var isResizable: Bool {
        var settable: DarwinBoolean = false
        return AXUIElementIsAttributeSettable(self, kAXSizeAttribute as CFString, &settable) == .success ? settable.boolValue : true
    }
    var size: CGSize? { Self.unpack(copy(kAXSizeAttribute), type: .cgSize, initial: .zero) }

    struct WindowSnapshot {
        let role: String?, subrole: String?, isFullScreen: Bool, isMinimized: Bool, title: String?, frame: CGRect?
        var isManageableWindow: Bool { role == kAXWindowRole && subrole == kAXStandardWindowSubrole && !isFullScreen }
    }

    nonisolated(unsafe) private static let frameAttrs = [kAXPositionAttribute as CFString, kAXSizeAttribute as CFString] as CFArray
    nonisolated(unsafe) private static let frameFSAttrs = [kAXPositionAttribute as CFString, kAXSizeAttribute as CFString, "AXFullScreen" as CFString] as CFArray
    nonisolated(unsafe) private static let snapAttrs = [kAXRoleAttribute as CFString, kAXSubroleAttribute as CFString, "AXFullScreen" as CFString,
                                                        kAXMinimizedAttribute as CFString, kAXTitleAttribute as CFString,
                                                        kAXPositionAttribute as CFString, kAXSizeAttribute as CFString] as CFArray

    private static func rect(_ posRef: AnyObject?, _ sizeRef: AnyObject?) -> CGRect? {
        guard let pos = unpack(posRef, type: .cgPoint, initial: CGPoint.zero),
              let sz = unpack(sizeRef, type: .cgSize, initial: CGSize.zero) else { return nil }
        return CGRect(origin: pos, size: sz)
    }

    var frame: CGRect? {
        guard let a = copyMany(Self.frameAttrs), a.count == 2 else { return nil }
        return Self.rect(a[0], a[1])
    }

    func frameAndFullScreen() -> (frame: CGRect?, isFullScreen: Bool)? {
        guard let a = copyMany(Self.frameFSAttrs), a.count == 3 else { return nil }
        return (Self.rect(a[0], a[1]), (a[2] as? NSNumber)?.boolValue ?? false)
    }

    func snapshot() -> WindowSnapshot? {
        guard let a = copyMany(Self.snapAttrs), a.count == 7 else { return nil }
        return WindowSnapshot(role: a[0] as? String, subrole: a[1] as? String,
                              isFullScreen: (a[2] as? NSNumber)?.boolValue ?? false,
                              isMinimized: (a[3] as? NSNumber)?.boolValue ?? false,
                              title: a[4] as? String, frame: Self.rect(a[5], a[6]))
    }

    @discardableResult
    func setPosition(_ point: CGPoint) -> AXError {
        var p = point
        guard let v = AXValueCreate(.cgPoint, &p) else { return .failure }
        return AXUIElementSetAttributeValue(self, kAXPositionAttribute as CFString, v)
    }

    @discardableResult
    func setSize(_ size: CGSize) -> AXError {
        var s = size
        guard let v = AXValueCreate(.cgSize, &s) else { return .failure }
        return AXUIElementSetAttributeValue(self, kAXSizeAttribute as CFString, v)
    }

    @discardableResult
    func setBool(_ attribute: String, _ value: Bool) -> Bool {
        AXUIElementSetAttributeValue(self, attribute as CFString, value as CFBoolean) == .success
    }

    func raise() { AXUIElementPerformAction(self, kAXRaiseAction as CFString) }
    var pid: pid_t? { var pid: pid_t = 0; return AXUIElementGetPid(self, &pid) == .success ? pid : nil }
    var isGone: Bool { var v: CFTypeRef?; return AXUIElementCopyAttributeValue(self, kAXRoleAttribute as CFString, &v) == .invalidUIElement }
}

enum WindowIdentity {
    private typealias GetWindow = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError
    private static let privateGetWindow: GetWindow? = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "_AXUIElementGetWindow")
        .map { unsafeBitCast($0, to: GetWindow.self) }

    static func windowID(of element: AXUIElement, pid: pid_t) -> CGWindowID? {
        if let getWindow = privateGetWindow {
            var id: CGWindowID = 0
            if getWindow(element, &id) == .success, id != 0 { return id }
        }
        guard let frame = element.frame else { return nil }
        let info = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let matches = info.filter { e in
            guard (e[kCGWindowOwnerPID as String] as? pid_t) == pid, (e[kCGWindowLayer as String] as? Int) == 0,
                  let b = e[kCGWindowBounds as String] as? NSDictionary, let r = CGRect(dictionaryRepresentation: b) else { return false }
            return abs(r.minX - frame.minX) < 2 && abs(r.minY - frame.minY) < 2
                && abs(r.width - frame.width) < 2 && abs(r.height - frame.height) < 2
        }
        return matches.count == 1 ? matches[0][kCGWindowNumber as String] as? CGWindowID : nil
    }

    static func windowLayer(of id: CGWindowID) -> Int? {
        var ptr = UnsafeRawPointer(bitPattern: UInt(id))
        guard let list = CFArrayCreate(nil, &ptr, 1, nil),
              let info = CGWindowListCreateDescriptionFromArray(list) as? [[String: Any]],
              let first = info.first else { return nil }
        return first[kCGWindowLayer as String] as? Int
    }

    static func isWindowOnScreen(_ id: CGWindowID) -> Bool {
        var ptr = UnsafeRawPointer(bitPattern: UInt(id))
        guard let list = CFArrayCreate(nil, &ptr, 1, nil),
              let info = CGWindowListCreateDescriptionFromArray(list) as? [[String: Any]],
              let first = info.first else { return false }
        return (first[kCGWindowIsOnscreen as String] as? Bool) == true
            && (first[kCGWindowAlpha as String] as? Double ?? 1) > 0
    }
}

struct AXElementKey: Hashable {
    let element: AXUIElement
    static func == (lhs: Self, rhs: Self) -> Bool { CFEqual(lhs.element, rhs.element) }
    func hash(into hasher: inout Hasher) { hasher.combine(CFHash(element)) }
}
