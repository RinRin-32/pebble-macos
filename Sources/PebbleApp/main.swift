import AppKit

useOwnAccent()
let app = PebbleApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
