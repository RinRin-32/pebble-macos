import LocalAuthentication

/// Proof that the owner is at the Mac. A fake stands in for it in tests.
@MainActor
protocol Authenticator {
    var isAvailable: Bool { get }
    /// `reason` completes the sentence "pebble is trying to …". False when
    /// refused, failed, or when the task is cancelled.
    func confirm(_ reason: String) async -> Bool
}

/// Touch ID. macOS itself offers Apple Watch or the login password where there
/// is no sensor.
struct TouchID: Authenticator {
    var isAvailable: Bool { LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) }

    func confirm(_ reason: String) async -> Bool {
        // A new context each time: one touch approves one thing.
        let context = LAContext()
        return await withTaskCancellationHandler {
            guard !Task.isCancelled else { return false }
            return (try? await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)) ?? false
        } onCancel: {
            context.invalidate()
        }
    }
}
