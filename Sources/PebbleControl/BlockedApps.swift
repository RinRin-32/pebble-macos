/// Apps no one can allow, whatever pebble or the person asks for: they hold
/// secrets, or can run commands or use other computers. When in doubt it is on
/// the list. See docs/SAFETY.md.
public enum BlockedApps {
    /// This app: an agent could approve its own requests in it.
    static let pebble = "io.github.rinrin32.pebble"

    static let exact: Set<String> = [
        pebble,
        // Passwords and money
        "com.apple.keychainaccess", "com.apple.passwords", "com.apple.wallet", "com.bitwarden.desktop",
        "org.keepassxc.keepassxc",
        // The Mac itself
        "com.apple.systempreferences", "com.apple.activitymonitor", "com.apple.securityagent",
        "com.apple.coreauthui", "com.apple.localauthenticationremoteservice", "com.apple.loginwindow",
        // Terminals
        "com.apple.terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty", "net.kovidgoyal.kitty",
        "org.alacritty", "com.github.wez.wezterm", "co.zeit.hyper", "org.tabby",
        "com.raphaelamorim.rio", "dev.commandline.waveterm",
        // Automation and launchers
        "com.apple.scripteditor2", "com.apple.automator", "com.apple.shortcuts", "com.apple.spotlight",
        "com.raycast.macos", "at.obdev.launchbar", "com.blacktree.quicksilver",
        "org.hammerspoon.hammerspoon", "com.apple.accessibilityinspector",
        // Editors and tools that run commands
        "com.vscodium", "com.visualstudio.code.oss", "com.todesktop.230313mzl4w4u92", "com.exafunction.windsurf",
        "com.panic.nova", "org.gnu.emacs", "org.vim.macvim", "com.neovide.neovide", "com.macromates.textmate",
        "com.barebones.bbedit", "com.coteditor.coteditor", "com.docker.docker", "com.anthropic.claudefordesktop",
        // Other computers and phones
        "com.apple.screensharing", "com.apple.remotedesktop", "com.apple.screencontinuity",
        // The Simulator, now Device Hub (`com.apple.dt.`): pebble can run in it.
        "com.apple.iphonesimulator",
        "com.philandro.anydesk", "com.carriez.rustdesk", "tv.parsec.www", "dev.kdrag0n.macvirt",
    ]
    static let prefixes = [
        "com.1password.", "com.agilebits.", "me.proton.pass", "com.dashlane.", "com.lastpass.",
        "in.sinew.enpass",
        "dev.warp.", "com.runningwithcrayons.", "com.hegenberg.bettertouchtool", "com.stairways.keyboardmaestro",
        "com.microsoft.vscode", "dev.zed.", "com.apple.dt.", "com.jetbrains.", "com.google.android.studio",
        "com.sublimetext.", "org.eclipse.",
        "com.microsoft.rdc", "com.teamviewer.", "com.realvnc.", "com.p5sys.jump", "com.parallels.", "com.vmware.",
        "com.utmapp.", "org.virtualbox.",
    ]

    public static func contains(_ bundleID: String) -> Bool {
        let id = bundleID.lowercased()
        return exact.contains(id) || prefixes.contains { id.hasPrefix($0) }
    }
}
