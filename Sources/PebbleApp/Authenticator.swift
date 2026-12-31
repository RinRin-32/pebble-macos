import LocalAuthentication

/// Proof that the owner is at the Mac. A fake stands in for it in tests.
@MainActor
protocol Authenticator {
    var isAvailable: Bool { get }
    /// `reason` completes the sentence "pebble is trying to …". False when
    /// refused, failed, or when the task is cancelled.
    func confirm(_ reason: String) async -> Bool
}

/// The part of `LAContext` used here, so that tests need no sensor.
protocol OwnerCheck: Sendable {
    func evaluatePolicy(_ policy: LAPolicy, localizedReason: String) async throws -> Bool
    func invalidate()
}

extension LAContext: OwnerCheck {}

/// Touch ID. macOS itself offers Apple Watch or the login password where there
/// is no sensor.
struct TouchID: Authenticator {
    /// A new one each time: one touch approves one thing.
    var makeCheck: @MainActor () -> any OwnerCheck = { LAContext() }

    var isAvailable: Bool { LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) }

    func confirm(_ reason: String) async -> Bool {
        let check = makeCheck()
        return await withTaskCancellationHandler {
            guard !Task.isCancelled else { return false }
            let isOwner = try? await check.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
            return isOwner == true && !Task.isCancelled
        } onCancel: {
            check.invalidate()
        }
    }
}
