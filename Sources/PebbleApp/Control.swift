import PebbleControl
import PebbleProtocol

/// The one place that picks the `DeviceControl`.
enum Control {
    /// Whether the control asks through `authorize` before a sensitive action.
    /// Pebble leaves those to the Mac when it hears `approves`, so it must not
    /// hear it earlier. `true` together with `authorize:` below.
    static var asksBeforeSensitive: Bool {
        #if DEBUG
            DemoControl.isWanted
        #else
            false
        #endif
    }

    static func make(_ ask: @escaping AskAccess, _ authorize: @escaping Authorize) -> any DeviceControl {
        #if DEBUG
            if DemoControl.isWanted { return DemoControl(ask: ask, authorize: authorize) }
        #endif
        // `authorize` goes in here once `Controller` takes it.
        return Controller(desktop: MacDesktop(), ask: ask)
    }
}

#if DEBUG
    import Foundation

    /// Asks and answers, but touches nothing: to try the app with
    /// `scripts/fake_pebble.py`. Set PEBBLE_DEMO_CONTROL=1. Not in release builds.
    private struct DemoControl: DeviceControl {
        static let isWanted = ProcessInfo.processInfo.environment["PEBBLE_DEMO_CONTROL"] == "1"
        let ask: AskAccess
        let authorize: Authorize

        func update(_ settings: ControlSettings) {}
        func handle(_ request: DeviceRequest) async -> Result<JSONValue, DeviceError> {
            if request.action == .observe, let id = request.params["app"]?.string {
                let answer = await ask(AppInfo(bundleID: id, name: id), request.session)
                if answer == .no { return .failure(DeviceError(.denied, "The person said no.")) }
            }
            if request.action == .click {
                let action = SensitiveAction(
                    app: AppInfo(bundleID: "com.apple.calculator", name: "Calculator"), window: "Demo",
                    summary: "Click “Send”", pebbleReason: request.params["reason"]?.string)
                guard await authorize(action, request.session) else {
                    return .failure(DeviceError(.denied, "The person said no."))
                }
            }
            return .success(.object(["demo": .bool(true)]))
        }
    }
#endif
