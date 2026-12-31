import PebbleProtocol

/// The one place that picks the `DeviceControl`.
enum Control {
    /// Whether this build can use other apps. Without it pebble is told the Mac
    /// has no capabilities, and Settings says so.
    static var isBuiltIn: Bool {
        #if DEBUG
            DemoControl.isWanted
        #else
            false
        #endif
    }

    static func make(_ ask: @escaping AskAccess) -> any DeviceControl {
        #if DEBUG
            if DemoControl.isWanted { return DemoControl(ask: ask) }
        #endif
        return NoControl()
    }
}

/// Until `PebbleControl` is merged.
private struct NoControl: DeviceControl {
    func update(_ settings: ControlSettings) {}
    func handle(_ request: DeviceRequest) async -> Result<JSONValue, DeviceError> {
        .failure(DeviceError(.unsupported, "This version of the app cannot use other apps yet."))
    }
}

#if DEBUG
    import Foundation

    /// Asks and answers, but touches nothing: to try the app with
    /// `scripts/fake_pebble.py`. Set PEBBLE_DEMO_CONTROL=1. Not in release builds.
    private struct DemoControl: DeviceControl {
        static let isWanted = ProcessInfo.processInfo.environment["PEBBLE_DEMO_CONTROL"] == "1"
        let ask: AskAccess

        func update(_ settings: ControlSettings) {}
        func handle(_ request: DeviceRequest) async -> Result<JSONValue, DeviceError> {
            if request.action == .observe, let id = request.params["app"]?.string {
                let answer = await ask(AppInfo(bundleID: id, name: id), request.session)
                if answer == .no { return .failure(DeviceError(.denied, "The person said no.")) }
            }
            return .success(.object(["demo": .bool(true)]))
        }
    }
#endif
