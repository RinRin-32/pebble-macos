import AppKit
import PebbleProtocol

/// What the menu bar shows (docs/SAFETY.md, rules 4 and 5).
struct MenuBarLook: Equatable {
    let symbol: String
    let label: String
    /// One click on it stops.
    let hasStopButton: Bool

    /// The entry in the menu that leads to Settings.
    let warning: String?

    /// `missing`: what `SystemPermissions` says. It only matters when on.
    init(isActive: Bool, isOn: Bool = true, missing: String? = nil) {
        warning = isOn ? missing : nil
        symbol = isActive ? "cursorarrow.rays" : warning != nil ? "exclamationmark.triangle" : "oval.fill"
        label = isActive ? "pebble is using this Mac" : warning.map { "pebble: \($0)" } ?? "pebble"
        hasStopButton = isActive
    }
}

/// The menu bar item, and a second one that is only there while a chat uses
/// the Mac: one click on it stops.
@MainActor
final class StatusMenu: NSObject, NSMenuDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private var stopItem: NSStatusItem?
    private let preferences: Preferences
    private let computer: ComputerUse
    private let permissions: SystemPermissions
    private let stopKey: StopKey
    private let openPebble: () -> Void
    private let openSettings: () -> Void

    init(
        preferences: Preferences, computer: ComputerUse, permissions: SystemPermissions, stopKey: StopKey,
        openPebble: @escaping () -> Void, openSettings: @escaping () -> Void
    ) {
        self.preferences = preferences
        self.computer = computer
        self.permissions = permissions
        self.stopKey = stopKey
        self.openPebble = openPebble
        self.openSettings = openSettings
        super.init()
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        keepUpdated { [weak self] in self?.updateIcons() }
    }

    private var look: MenuBarLook {
        MenuBarLook(isActive: !computer.active.isEmpty, isOn: computer.isOn, missing: permissions.warning)
    }

    private func updateIcons() {
        let look = look
        item.button?.image = NSImage(systemSymbolName: look.symbol, accessibilityDescription: look.label)
        item.button?.toolTip = look.label
        if !look.hasStopButton, let stopItem {
            NSStatusBar.system.removeStatusItem(stopItem)
            self.stopItem = nil
        } else if look.hasStopButton, stopItem == nil {
            let stopItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            stopItem.button?.attributedTitle = NSAttributedString(
                string: "Stop", attributes: [.foregroundColor: NSColor.systemRed, .font: NSFont.menuBarFont(ofSize: 0)])
            stopItem.button?.toolTip = "Stop pebble from using this Mac"
            stopItem.button?.target = self
            stopItem.button?.action = #selector(stop)
            self.stopItem = stopItem
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        add(menu, "Open pebble", #selector(open))
        menu.addItem(.separator())
        add(menu, "Computer use", #selector(toggle)).state = computer.isOn ? .on : .off
        if let warning = look.warning { add(menu, "\(warning)…", #selector(settings)) }
        if computer.active.isEmpty {
            menu.addItem(withTitle: "No chat is using this Mac", action: nil, keyEquivalent: "")
        }
        for chat in computer.active {
            let app = chat.app.map { ": " + $0.name } ?? ""
            menu.addItem(withTitle: chat.session.shownTitle + app, action: nil, keyEquivalent: "")
            if let app = chat.app {
                let own = add(menu, "Routine Things on Its Own", #selector(toggleOnItsOwn))
                own.indentationLevel = 1
                own.state = computer.isOnItsOwn(app, chat.session) ? .on : .off
                own.representedObject = chat.id
            }
        }
        if preferences.isStopped {
            menu.addItem(withTitle: "Stopped, until you switch it on again", action: nil, keyEquivalent: "")
        }
        if computer.isOn {
            let stop = add(menu, "Stop", #selector(stop))
            if stopKey.isRegistered {
                stop.keyEquivalent = "."
                stop.keyEquivalentModifierMask = [.control, .option, .command]
            }
        }
        menu.addItem(.separator())
        add(menu, "Settings…", #selector(settings))
        menu.addItem(withTitle: "Quit pebble", action: #selector(NSApplication.terminate), keyEquivalent: "")
    }

    @discardableResult
    private func add(_ menu: NSMenu, _ title: String, _ action: Selector) -> NSMenuItem {
        let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    @objc private func open() { openPebble() }
    @objc private func settings() { openSettings() }
    @objc private func toggle() { computer.setOn(!computer.isOn) }
    @objc private func stop() { computer.stop() }
    @objc private func toggleOnItsOwn(_ sender: NSMenuItem) {
        guard let chat = computer.active.first(where: { $0.id == sender.representedObject as? String }),
            let app = chat.app
        else { return }
        let on = sender.state == .off
        Task { await computer.setOnItsOwn(on, app, chat.session) }
    }
}
