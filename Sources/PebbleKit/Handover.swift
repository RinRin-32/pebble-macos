import Foundation

/// Hands things from one task to another and makes the giver wait while the
/// taker is behind. So a slow reader does not fill the memory.
final class Handover<Element: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private let room: Int
    private var waiting: [Element] = []
    private var isOver = false
    private var taker: CheckedContinuation<Element?, Never>?
    private var giver: CheckedContinuation<Void, Never>?

    init(room: Int) { self.room = room }

    /// Returns when there is room again, or when it is over.
    func give(_ element: Element) async {
        await withCheckedContinuation { (go: CheckedContinuation<Void, Never>) in
            lock.lock()
            if isOver {
                lock.unlock()
                return go.resume()
            }
            if let taker {
                self.taker = nil
                lock.unlock()
                taker.resume(returning: element)
                return go.resume()
            }
            waiting.append(element)
            if waiting.count < room {
                lock.unlock()
                return go.resume()
            }
            giver = go
            lock.unlock()
        }
    }

    /// The next one. Nil when it is over and nothing is left.
    func take() async -> Element? {
        await withCheckedContinuation { (go: CheckedContinuation<Element?, Never>) in
            lock.lock()
            guard !waiting.isEmpty else {
                if !isOver { taker = go }
                let isOver = isOver
                lock.unlock()
                if isOver { go.resume(returning: nil) }
                return
            }
            let next = waiting.removeFirst()
            let giver = giver
            self.giver = nil
            lock.unlock()
            giver?.resume()
            go.resume(returning: next)
        }
    }

    /// `dropping`: the taker has gone, so nothing that waits is wanted any more.
    func end(dropping: Bool = false) {
        lock.lock()
        isOver = true
        if dropping { waiting = [] }
        let (taker, giver) = (taker, giver)
        (self.taker, self.giver) = (nil, nil)
        lock.unlock()
        taker?.resume(returning: nil)
        giver?.resume()
    }
}

/// What a stream tells, one after the other. For one reader. When the reader
/// stops, the connection is closed.
public struct StreamNewsSequence: AsyncSequence, Sendable {
    public typealias Element = StreamNews
    fileprivate let reading: Reading

    /// `listen` runs until it returns or nobody reads any more.
    init(_ listen: @escaping @Sendable (Handover<StreamNews>) async -> Void) { reading = Reading(listen) }

    public func makeAsyncIterator() -> Iterator { Iterator(reading: reading) }

    public struct Iterator: AsyncIteratorProtocol {
        fileprivate let reading: Reading
        public mutating func next() async -> StreamNews? {
            await withTaskCancellationHandler {
                await reading.news.take()
            } onCancel: { [reading] in
                reading.stop()
            }
        }
    }

    /// Ends the listening when the last one who could read is gone.
    fileprivate final class Reading: Sendable {
        /// Enough for a burst of words, small enough to stay out of the way.
        let news = Handover<StreamNews>(room: 64)
        private let listening: Task<Void, Never>

        init(_ listen: @escaping @Sendable (Handover<StreamNews>) async -> Void) {
            listening = Task { [news] in
                await listen(news)
                news.end()
            }
        }
        func stop() {
            listening.cancel()
            news.end(dropping: true)
        }
        deinit { stop() }
    }
}
