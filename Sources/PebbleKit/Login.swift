import Foundation

/// Who is logged in, and the token that proves it. The password is never kept.
public struct Login: Equatable, Codable, Sendable {
    let token: String
    public let userID: String
    /// What this person may do. Only for showing and hiding: pebble checks again.
    public let permissions: Set<String>
    let issued: Date
    public let expires: Date

    /// Nil if the token does not say when it ends.
    init?(token: String, userID: String, permissions: String?) {
        struct Times: Decodable { let iat, exp: Double }
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, !userID.isEmpty else { return nil }
        var text = String(parts[1]).replacing("-", with: "+").replacing("_", with: "/")
        text += String(repeating: "=", count: (4 - text.count % 4) % 4)
        guard let data = Data(base64Encoded: text), let times = try? JSONDecoder().decode(Times.self, from: data),
            times.exp > times.iat
        else { return nil }
        self.token = token
        self.userID = userID
        self.permissions = Set((permissions ?? "").split(separator: ",").map(String.init))
        issued = Date(timeIntervalSince1970: times.iat)
        expires = Date(timeIntervalSince1970: times.exp)
    }
}

/// The token must not end up in a log by accident.
extension Login: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String { "Login(\(userID))" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: ["userID": userID, "expires": expires]) }
}

/// Where the login is kept. Each address has its own.
public protocol LoginStore: Sendable {
    /// Throws `LoginLocked` if it is only unreadable for now.
    func login(for address: PebbleAddress) throws -> Login?
    func save(_ login: Login, for address: PebbleAddress) throws
    func removeAll() throws
    func removeAll(except address: PebbleAddress) throws
}

/// There may be a login, but the device is locked.
public struct LoginLocked: Error {
    public init() {}
}
