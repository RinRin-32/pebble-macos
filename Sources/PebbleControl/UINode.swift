import ApplicationServices

/// An element of another app's window. `AXNode` is the real one; tests build a tree.
public protocol UINode: Equatable, Sendable {
    /// The process it belongs to; nil if that cannot be told.
    var pid: pid_t? { get }
    /// Several attributes at once; missing ones are left out. Elements come as
    /// `Self`, places as `CGPoint` and `CGSize`, and
    /// what is there but could not be read as `Unreadable`. Nil if the app did
    /// not answer.
    func values(_ names: [String]) -> [String: Any]?
    var actions: [String] { get }
    func canSet(_ name: String) -> Bool
    func set(_ name: String, _ value: Any) -> AXError
    func perform(_ action: String) -> AXError
}

/// Not the same as missing: a password field that does not say so must not
/// pass as an ordinary one.
struct Unreadable: Sendable {}

extension UINode {
    func value(_ name: String) -> Any? { values([name])?[name] }
    func string(_ name: String) -> String? { value(name) as? String }
    func bool(_ name: String) -> Bool? { value(name) as? Bool }
    func node(_ name: String) -> Self? { value(name) as? Self }
    func nodes(_ name: String) -> [Self] { value(name) as? [Self] ?? [] }
    var role: String { string(kAXRoleAttribute) ?? "" }
    var frame: CGRect? { values([kAXPositionAttribute, kAXSizeAttribute]).flatMap(Self.frame) }

    static func frame(_ values: [String: Any]) -> CGRect? {
        guard let origin = values[kAXPositionAttribute] as? CGPoint, let size = values[kAXSizeAttribute] as? CGSize
        else { return nil }
        return CGRect(origin: origin, size: size)
    }
}
