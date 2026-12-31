import Foundation
import Security

/// Who signed an app, as text to compare: `apple` for apps of macOS, `team:…`
/// for a developer, `hash:…` for exactly this build of an app signed ad hoc.
/// Nil when it is not signed or the signature does not hold.
public enum AppSigner {
    public static func of(_ app: URL) -> String? {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code else { return nil }
        if holds(code, "anchor apple") { return "apple" }

        var information: CFDictionary?
        let flags = SecCSFlags(rawValue: kSecCSSigningInformation)
        guard holds(code, nil), SecCodeCopySigningInformation(code, flags, &information) == errSecSuccess,
            let information = information as? [String: Any]
        else { return nil }
        if let team = information[kSecCodeInfoTeamIdentifier as String] as? String {
            // The certificate has to say the same: anyone can write a team into a signature.
            let isPlain = team.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
            guard isPlain,
                holds(code, "anchor apple generic and certificate leaf[subject.OU] = \"\(team)\"")
            else { return nil }
            return "team:\(team)"
        }
        guard let hash = information[kSecCodeInfoUnique as String] as? Data else { return nil }
        return "hash:" + hash.map { String(format: "%02x", $0) }.joined()
    }

    private static func holds(_ code: SecStaticCode, _ requirement: String?) -> Bool {
        var parsed: SecRequirement?
        if let requirement {
            guard SecRequirementCreateWithString(requirement as CFString, [], &parsed) == errSecSuccess else {
                return false
            }
        }
        // Not every file of the app: that takes many seconds for a large one,
        // and macOS checks them itself when the app starts.
        let flags = SecCSFlags(rawValue: kSecCSDoNotValidateResources | kSecCSDoNotValidateExecutable)
        return SecStaticCodeCheckValidity(code, flags, parsed) == errSecSuccess
    }
}
