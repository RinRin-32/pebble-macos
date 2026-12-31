import ApplicationServices

/// An accessibility element. Calls block until its app answers, at most `timeout`.
public struct AXNode: UINode, @unchecked Sendable {
    static let timeout: Float = 1
    private let raw: AXUIElement

    init(_ raw: AXUIElement) {
        self.raw = raw
        AXUIElementSetMessagingTimeout(raw, Self.timeout)
    }

    public static func == (a: AXNode, b: AXNode) -> Bool { CFEqual(a.raw, b.raw) }

    public var pid: pid_t? {
        var pid: pid_t = 0
        return AXUIElementGetPid(raw, &pid) == .success ? pid : nil
    }

    public func values(_ names: [String]) -> [String: Any]? {
        var array: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(raw, names as CFArray, [], &array) == .success,
            let values = array as? [CFTypeRef], values.count == names.count
        else { return nil }
        var found: [String: Any] = [:]
        for (name, value) in zip(names, values) { found[name] = Self.convert(value) }
        return found
    }

    public var actions: [String] {
        var names: CFArray?
        guard AXUIElementCopyActionNames(raw, &names) == .success else { return [] }
        return names as? [String] ?? []
    }

    public func canSet(_ name: String) -> Bool {
        var settable = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(raw, name as CFString, &settable) == .success && settable.boolValue
    }

    public func set(_ name: String, _ value: Any) -> AXError {
        AXUIElementSetAttributeValue(raw, name as CFString, value as AnyObject)
    }

    public func perform(_ action: String) -> AXError { AXUIElementPerformAction(raw, action as CFString) }

    static func convert(_ value: CFTypeRef) -> Any? {
        switch CFGetTypeID(value) {
        case CFNullGetTypeID(): return nil
        case AXUIElementGetTypeID(): return AXNode(value as! AXUIElement)
        case CFArrayGetTypeID():
            let list = value as? [CFTypeRef] ?? []
            let nodes = list.compactMap { convert($0) as? AXNode }
            return nodes.count == list.count ? nodes : Unreadable()
        case AXValueGetTypeID():
            let value = value as! AXValue
            switch AXValueGetType(value) {
            case .cgPoint:
                var point = CGPoint.zero
                return AXValueGetValue(value, .cgPoint, &point) ? point : nil
            case .cgSize:
                var size = CGSize.zero
                return AXValueGetValue(value, .cgSize, &size) ? size : nil
            case .cfRange:
                var range = CFRange()
                return AXValueGetValue(value, .cfRange, &range) ? range : nil
            case .axError:
                var error = AXError.failure
                AXValueGetValue(value, .axError, &error)
                return error == .noValue || error == .attributeUnsupported ? nil : Unreadable()
            default: return nil
            }
        default: return value
        }
    }
}
