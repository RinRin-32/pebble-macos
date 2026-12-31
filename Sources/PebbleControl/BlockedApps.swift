/// Apps no one can allow, whatever pebble or the person asks for.
/// See docs/SAFETY.md.
public enum BlockedApps {
    static let exact: Set<String> = [
        "com.apple.keychainaccess", "com.apple.Passwords", "com.apple.systempreferences",
        "com.apple.Terminal", "com.apple.ScriptEditor2", "com.apple.Automator",
        "com.apple.shortcuts", "com.apple.ActivityMonitor", "com.apple.SecurityAgent",
        "com.googlecode.iterm2", "com.mitchellh.ghostty", "net.kovidgoyal.kitty",
        "org.alacritty", "dev.warp.Warp-Stable", "com.github.wez.wezterm",
        "com.bitwarden.desktop", "org.keepassxc.keepassxc", "com.apple.wallet",
        // This app: an agent could approve its own requests in it.
        "io.github.rinrin32.pebble",
    ]
    static let prefixes = ["com.1password.", "com.agilebits.", "me.proton.pass", "com.dashlane.", "com.lastpass."]

    public static func contains(_ bundleID: String) -> Bool {
        let id = bundleID.lowercased()
        return exact.contains { $0.lowercased() == id } || prefixes.contains { id.hasPrefix($0) }
    }
}
