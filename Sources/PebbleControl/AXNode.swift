import ApplicationServices

/// An accessibility element of another app. Calls block until that app answers,
/// at most `timeout`.
struct AXNode: @unchecked Sendable, Equatable {
    static let timeout: Float = 1
    let raw: AXUIElement

    init(_ raw: AXUIElement) {
        self.raw = raw
        AXUIElementSetMessagingTimeout(raw, Self.timeout)
    }

    init(pid: pid_t) { self.init(AXUIElementCreateApplication(pid)) }

    static func == (a: AXNode, b: AXNode) -> Bool { CFEqual(a.raw, b.raw) }

    func value(_ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(raw, name as CFString, &value) == .success ? value : nil
    }

    /// Several attributes in one call; missing ones are left out. Nil if the app did not answer.
    func values(_ names: [String]) -> [String: CFTypeRef]? {
        var array: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(raw, names as CFArray, [], &array) == .success,
            let values = array as? [CFTypeRef], values.count == names.count
        else { return nil }
        var found: [String: CFTypeRef] = [:]
        for (name, value) in zip(names, values) where !Self.isMissing(value) { found[name] = value }
        return found
    }

    func string(_ name: String) -> String? { value(name) as? String }
    func bool(_ name: String) -> Bool? { value(name) as? Bool }
    func node(_ name: String) -> AXNode? { value(name).flatMap(Self.node) }
    func nodes(_ name: String) -> [AXNode] { Self.nodes(value(name)) }
    var role: String { string(kAXRoleAttribute) ?? "" }

    var frame: CGRect? {
        guard let found = values([kAXPositionAttribute, kAXSizeAttribute]) else { return nil }
        return Self.frame(found)
    }

    var actions: [String] {
        var names: CFArray?
        guard AXUIElementCopyActionNames(raw, &names) == .success else { return [] }
        return names as? [String] ?? []
    }

    func canSet(_ name: String) -> Bool {
        var settable = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(raw, name as CFString, &settable) == .success && settable.boolValue
    }

    func set(_ name: String, _ value: CFTypeRef) -> AXError {
        AXUIElementSetAttributeValue(raw, name as CFString, value)
    }

    func perform(_ action: String) -> AXError { AXUIElementPerformAction(raw, action as CFString) }

    static func node(_ value: CFTypeRef) -> AXNode? {
        CFGetTypeID(value) == AXUIElementGetTypeID() ? AXNode(value as! AXUIElement) : nil
    }

    static func nodes(_ value: CFTypeRef?) -> [AXNode] {
        (value as? [CFTypeRef] ?? []).compactMap(node)
    }

    static func frame(_ values: [String: CFTypeRef]) -> CGRect? {
        guard let position = values[kAXPositionAttribute], CFGetTypeID(position) == AXValueGetTypeID(),
            let size = values[kAXSizeAttribute], CFGetTypeID(size) == AXValueGetTypeID()
        else { return nil }
        var frame = CGRect.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &frame.origin),
            AXValueGetValue(size as! AXValue, .cgSize, &frame.size)
        else { return nil }
        return frame
    }

    private static func isMissing(_ value: CFTypeRef) -> Bool {
        if CFGetTypeID(value) == CFNullGetTypeID() { return true }
        return CFGetTypeID(value) == AXValueGetTypeID() && AXValueGetType(value as! AXValue) == .axError
    }
}
