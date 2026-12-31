import Foundation
import Security

/// Who signed an app, as text to compare: `apple` for apps of macOS, `team:…`
/// for a developer, `hash:…` for exactly this build of an app signed ad hoc.
/// Nil when it is not signed or the signature does not hold.
public enum AppSigner {
    public static func of(_ app: URL) -> String? {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code else { return nil }
        // Not every file of the app: that takes many seconds for a large one,
        // and macOS checks them itself when the app starts.
        let flags = SecCSFlags(rawValue: kSecCSDoNotValidateResources | kSecCSDoNotValidateExecutable)
        return signer(code) { SecStaticCodeCheckValidity(code, flags, $0) == errSecSuccess }
    }

    /// The same for a running app: what it was started from, not what lies at
    /// its place on the disk now. An app signed ad hoc for several kinds of
    /// processor has a hash for each, so this may differ from the file's, and
    /// the app is asked about again.
    static func of(process pid: pid_t) -> String? {
        var code: SecCode?
        let who = [kSecGuestAttributePid: pid] as CFDictionary
        guard SecCodeCopyGuestWithAttributes(nil, who, [], &code) == errSecSuccess, let code else { return nil }
        var file: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &file) == errSecSuccess, let file else { return nil }
        return signer(file) { SecCodeCheckValidity(code, [], $0) == errSecSuccess }
    }

    private static func signer(_ code: SecStaticCode, _ isValid: (SecRequirement?) -> Bool) -> String? {
        func holds(_ requirement: String) -> Bool {
            var parsed: SecRequirement?
            return SecRequirementCreateWithString(requirement as CFString, [], &parsed) == errSecSuccess
                && isValid(parsed)
        }
        if holds("anchor apple") { return "apple" }

        var information: CFDictionary?
        let flags = SecCSFlags(rawValue: kSecCSSigningInformation)
        guard isValid(nil), SecCodeCopySigningInformation(code, flags, &information) == errSecSuccess,
            let information = information as? [String: Any]
        else { return nil }
        if let team = information[kSecCodeInfoTeamIdentifier as String] as? String {
            // The certificate has to say the same: anyone can write a team into a signature.
            let isPlain = team.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
            guard isPlain,
                holds("anchor apple generic and certificate leaf[subject.OU] = \"\(team)\"")
            else { return nil }
            return "team:\(team)"
        }
        guard let hash = information[kSecCodeInfoUnique as String] as? Data else { return nil }
        return "hash:" + hash.map { String(format: "%02x", $0) }.joined()
    }
}
