/// Seconds to wait before connecting again: 1, 2, 4 … 60, with some spread.
struct Backoff {
    private(set) var next = 1.0

    mutating func delay(spread: Double = .random(in: 0.8...1.2)) -> Duration {
        defer { next = min(next * 2, 60) }
        return .seconds(next * spread)
    }

    mutating func reset() { next = 1 }
}
