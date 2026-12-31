import Foundation

/// What a stream tells the one who listens.
public enum StreamNews: Equatable, Sendable {
    /// Connected, also again after a loss.
    case connected
    case event(ServerEvent)
    /// Tries again by itself.
    case lost(PebbleError)
    /// Over. `refused(404)`: this chat is not open on pebble.
    case ended(PebbleError)
}

/// Seconds to wait before connecting again: 1, 2, 4 … 30, with some spread.
struct Waits {
    private(set) var next = 1.0

    mutating func delay(spread: Double = .random(in: 0.8...1.2)) -> Duration {
        defer { next = min(next * 2, 30) }
        return .seconds(next * spread)
    }

    mutating func reset() { next = 1 }
}

extension PebbleClient {
    /// Pebble sends something every 5 seconds. After this long the connection is dead.
    static let silence: TimeInterval = 20
    /// A connection that lasted this long was a good one.
    static let good: TimeInterval = 10

    /// Listens until nobody reads any more. After a loss it goes on behind the
    /// last event it got. `after` is the `cursor` of a chat's history; 0 counts too.
    ///
    /// A reader that is slow holds up the connection, not the memory. Pebble then
    /// closes it, and it goes on behind the last event.
    ///
    /// After signing out nothing more comes, but `.ended` can take half a minute.
    /// So a view goes away with the login and does not wait for it.
    public nonisolated func events(
        _ path: [String], query: [String: String] = [:], after: Int? = nil
    ) -> StreamNewsSequence {
        StreamNewsSequence { news in
            await self.listen(path, query: query, after: after) { await news.give($0) }
        }
    }

    private func listen(
        _ path: [String], query: [String: String], after: Int?, tell: @Sendable (StreamNews) async -> Void
    ) async {
        var last = after
        var waits = Waits()
        // The one who began to listen. For somebody else it ends.
        var mine: Int?
        while !Task.isCancelled {
            var connected: Date?
            let problem = await listenOnce(
                path, query: query, last: &last, mine: &mine, connected: &connected, tell: tell)
            if Task.isCancelled { return }
            if problem.isFinal { return await tell(.ended(problem)) }
            await tell(.lost(problem))
            if let connected, now().timeIntervalSince(connected) >= Self.good { waits.reset() }
            guard (try? await sleep(waits.delay())) != nil else { return }
        }
    }

    /// One connection. Returns why it ended.
    private func listenOnce(
        _ path: [String], query: [String: String], last: inout Int?, mine: inout Int?, connected: inout Date?,
        tell: @Sendable (StreamNews) async -> Void
    ) async -> PebbleError {
        do {
            var request = try request("GET", path, query: query)
            request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
            request.timeoutInterval = Self.silence
            if let last { request.setValue(String(last), forHTTPHeaderField: "Last-Event-ID") }
            _ = try currentLogin()
            if mine == nil { mine = person }
            await renewIfOld()
            guard person == mine else { return .signedOut }
            let used = try currentLogin()
            request.setLogin(used)
            let (chunks, response) = try await transport.open(request)
            guard response.statusCode == 200 else {
                if response.statusCode == 401 {
                    refused(used)
                    // Another login came in meanwhile: try with that one.
                    return login == nil ? .signedOut : .unreachable(.networkConnectionLost)
                }
                _ = try checked(Data(), response)
                return .notPebble
            }
            guard response.mimeType == "text/event-stream" else { return .notPebble }
            var parser = EventParser()
            for try await chunk in chunks {
                // Nothing for somebody who has logged out.
                guard person == mine else { return .signedOut }
                // A stream can be open longer than a login lasts.
                startRenewal()
                for byte in chunk {
                    let event = try parser.take(byte)
                    // The console answers 200 also when the chat's node refused.
                    if let event, event.name == "error" { return Self.refusal(event) }
                    if parser.isAlive, connected == nil {
                        connected = now()
                        await tell(.connected)
                    }
                    guard let event else { continue }
                    await tell(.event(event))
                    if let id = event.id { last = id }
                    // It can have waited long.
                    guard person == mine else { return .signedOut }
                }
            }
            return .unreachable(.networkConnectionLost)
        } catch let problem as PebbleError {
            return problem
        } catch is EventParser.TooLong {
            return .notPebble
        } catch {
            return PebbleError(network: error)
        }
    }

    /// "Upstream returned status 404"
    private static func refusal(_ event: ServerEvent) -> PebbleError {
        let text = String(decoding: event.data, as: UTF8.self)
        guard let status = text.split(separator: " ").last.flatMap({ Int($0) }) else { return .notPebble }
        return .refused(status: status, message: "")
    }
}

extension PebbleError {
    /// Trying again by itself would change nothing.
    var isFinal: Bool {
        switch self {
        case .unreachable, .tooManyTries, .cancelled, .loginLocked: false
        case .refused(let status, _): status < 500 && status != 429 && status != 408
        default: true
        }
    }
}
