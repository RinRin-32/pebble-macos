import AppKit
import PebbleProtocol

/// What the menu bar shows (docs/SAFETY.md, rules 4 and 5).
struct MenuBarLook: Equatable {
    let symbol: String
    let label: String
    /// One click on it stops.
    let hasStopButton: Bool

    init(isActive: Bool) {
        symbol = isActive ? "cursorarrow.rays" : "oval.fill"
        label = isActive ? "pebble is using this Mac" : "pebble"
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
    private let stopKey: StopKey
    private let openPebble: () -> Void
    private let openSettings: () -> Void

    init(
        preferences: Preferences, computer: ComputerUse, stopKey: StopKey,
        openPebble: @escaping () -> Void, openSettings: @escaping () -> Void
    ) {
        self.preferences = preferences
        self.computer = computer
        self.stopKey = stopKey
        self.openPebble = openPebble
        self.openSettings = openSettings
        super.init()
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        keepUpdated { [weak self] in self?.updateIcons() }
    }

    private func updateIcons() {
        let look = MenuBarLook(isActive: !computer.active.isEmpty)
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
        if computer.active.isEmpty {
            menu.addItem(withTitle: "No chat is using this Mac", action: nil, keyEquivalent: "")
        }
        for chat in computer.active {
            let app = chat.app.map { ": " + AppLookup.name($0) } ?? ""
            menu.addItem(withTitle: chat.session.shownTitle + app, action: nil, keyEquivalent: "")
            if let app = chat.app {
                let own = add(menu, "Routine Things on Its Own", #selector(toggleOnItsOwn))
                own.indentationLevel = 1
                own.state = computer.onItsOwn.contains(OnItsOwn(chat: chat.id, app: app)) ? .on : .off
                own.representedObject = chat.id
            }
        }
        if !computer.active.isEmpty {
            let stop = add(menu, "Stop", #selector(stop))
            if stopKey.isRegistered {
                stop.keyEquivalent = "."
                stop.keyEquivalentModifierMask = [.control, .option, .command]
            }
        }
        if !preferences.stoppedChats.isEmpty {
            menu.addItem(.separator())
            menu.addItem(.sectionHeader(title: "Stopped"))
            for chat in preferences.stoppedChats {
                add(menu, "Allow “\(chat.shownTitle)” Again", #selector(allowAgain)).representedObject = chat.id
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
            let id = chat.app
        else { return }
        let on = sender.state == .off
        Task { await computer.setOnItsOwn(on, AppInfo(bundleID: id, name: AppLookup.name(id)), chat.session) }
    }
    @objc private func allowAgain(_ sender: NSMenuItem) {
        guard let chat = preferences.stoppedChats.first(where: { $0.id == sender.representedObject as? String })
        else { return }
        computer.allowAgain(chat)
    }
}
