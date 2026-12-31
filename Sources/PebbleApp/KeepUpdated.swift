import Observation

/// Runs `body` now and after every change of what it read.
@MainActor
func keepUpdated(_ body: @escaping @MainActor () -> Void) {
    withObservationTracking(body) {
        Task { @MainActor in keepUpdated(body) }
    }
}
