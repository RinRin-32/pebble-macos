import Foundation
import Security

/// The login in the Keychain, never in iCloud.
///
/// On an iPhone it can be read only while the phone is unlocked, and it does not
/// move to another one. **Not so on a Mac:** there it is in the login keychain,
/// which ignores `kSecAttrAccessible`. It can move to another Mac with a backup
/// or the Migration Assistant, and it is open as long as that keychain is, also
/// behind a locked screen. Later: the data protection keychain, which needs an
/// app signed by a team.
public struct KeychainLogins: LoginStore {
    public struct Failed: Error, Equatable { public let status: OSStatus }
    let service: String
    let group: String?

    /// `service` names the app's entries, for example its bundle id. `group` is
    /// the Keychain group, if an extension of the app shares them.
    public init(service: String, group: String? = nil) {
        self.service = service
        self.group = group
    }

    public func login(for address: PebbleAddress) throws -> Login? {
        var query = entry(address)
        query[kSecReturnData] = true
        var found: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &found)
        if status == errSecItemNotFound { return nil }
        if status == errSecInteractionNotAllowed { throw LoginLocked() }
        guard status == errSecSuccess else { throw Failed(status: status) }
        // What cannot be read is no login.
        return (found as? Data).flatMap { try? JSONDecoder().decode(Login.self, from: $0) }
    }

    public func save(_ login: Login, for address: PebbleAddress) throws {
        if try update(login, for: address) { return }
        let status = SecItemAdd(entry(address).merging(try values(login)) { $1 } as CFDictionary, nil)
        guard status == errSecSuccess else { throw Failed(status: status) }
    }

    public func update(_ login: Login, for address: PebbleAddress) throws -> Bool {
        let status = SecItemUpdate(entry(address) as CFDictionary, try values(login) as CFDictionary)
        if status == errSecItemNotFound { return false }
        guard status == errSecSuccess else { throw Failed(status: status) }
        return true
    }

    public func removeAll() throws {
        var all = entries
        #if os(macOS)
            // Otherwise macOS removes only the first one.
            all[kSecMatchLimit] = kSecMatchLimitAll
        #endif
        let status = SecItemDelete(all as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Failed(status: status) }
    }

    public func removeAll(except address: PebbleAddress) throws {
        var query = entries
        query[kSecMatchLimit] = kSecMatchLimitAll
        query[kSecReturnAttributes] = true
        var found: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &found)
        if status == errSecItemNotFound { return }
        guard status == errSecSuccess, let all = found as? [[CFString: Any]] else { throw Failed(status: status) }
        for case let account as String in all.map({ $0[kSecAttrAccount] }) where account != address.originText {
            let status = SecItemDelete(entry(account) as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw Failed(status: status) }
        }
    }

    var entries: [CFString: Any] {
        var entries: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrSynchronizable: false,
        ]
        entries[kSecAttrAccessGroup] = group
        return entries
    }

    func entry(_ address: PebbleAddress) -> [CFString: Any] { entry(address.originText) }

    private func entry(_ account: String) -> [CFString: Any] {
        entries.merging([kSecAttrAccount: account]) { $1 }
    }

    func values(_ login: Login) throws -> [CFString: Any] {
        [
            kSecValueData: try JSONEncoder().encode(login),
            kSecAttrAccessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        ]
    }
}
