import AppKit

/// The menus at the top of the screen. Copy, paste and the like go to the page.
@MainActor
func makeMainMenu() -> NSMenu {
    func item(
        _ title: String, _ action: Selector, _ key: String = "", _ modifiers: NSEvent.ModifierFlags = .command
    ) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        return item
    }
    let line = NSMenuItem.separator
    let menus: [(String, [NSMenuItem])] = [
        (
            "pebble",
            [
                item("About pebble", #selector(NSApplication.orderFrontStandardAboutPanel(_:))), line(),
                item("Settings…", #selector(AppDelegate.openSettings), ","), line(),
                item("Hide pebble", #selector(NSApplication.hide), "h"),
                item("Hide Others", #selector(NSApplication.hideOtherApplications), "h", [.command, .option]),
                line(), item("Quit pebble", #selector(NSApplication.terminate), "q"),
            ]
        ),
        (
            "File",
            [
                item("New Chat", #selector(AppDelegate.newChat), "n"), line(),
                item("Close", #selector(NSWindow.performClose), "w"),
            ]
        ),
        (
            "Edit",
            [
                item("Undo", Selector(("undo:")), "z"), item("Redo", Selector(("redo:")), "z", [.command, .shift]),
                line(), item("Cut", #selector(NSText.cut), "x"), item("Copy", #selector(NSText.copy(_:)), "c"),
                item("Paste", #selector(NSText.paste), "v"),
                item(
                    "Paste and Match Style", #selector(NSTextView.pasteAsPlainText), "v", [.command, .option, .shift]),
                item("Select All", #selector(NSText.selectAll), "a"),
            ]
        ),
        (
            "View",
            [
                item("Reload", #selector(AppDelegate.reloadPage), "r"),
                item("Back", #selector(WKWebViewActions.goBack(_:)), "["),
                item("Forward", #selector(WKWebViewActions.goForward(_:)), "]"), line(),
                item("Actual Size", #selector(AppDelegate.actualSize), "0"),
                item("Zoom In", #selector(AppDelegate.zoomIn), "+"),
                item("Zoom Out", #selector(AppDelegate.zoomOut), "-"), line(),
                item("Enter Full Screen", #selector(NSWindow.toggleFullScreen), "f", [.command, .control]),
            ]
        ),
        (
            "Window",
            [
                item("Open pebble", #selector(AppDelegate.openPebble), "1"),
                item("Minimize", #selector(NSWindow.performMiniaturize), "m"),
            ]
        ),
    ]
    let main = NSMenu()
    for (title, items) in menus {
        let menu = NSMenu(title: title)
        menu.items = items
        main.addItem(withTitle: title, action: nil, keyEquivalent: "").submenu = menu
    }
    return main
}

/// Names of actions the web view answers itself.
@objc private protocol WKWebViewActions {
    func goBack(_ sender: Any?)
    func goForward(_ sender: Any?)
}
