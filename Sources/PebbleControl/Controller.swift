import Foundation
import PebbleProtocol

/// Carries out pebble's requests on this Mac, as far as the rules allow.
public final class Controller<D: Desktop>: DeviceControl {
    private let desktop: D
    private let ask: AskAccess
    private let rules = Locked(Rules())
    private let looks = Looks<D.Target>()
    /// How long an app gets to show the effect of an action.
    private let settle: Duration

    public init(desktop: D, settle: Duration = .milliseconds(300), ask: @escaping AskAccess) {
        self.desktop = desktop
        self.settle = settle
        self.ask = ask
    }

    /// Events are sent while the same lock is held, so this waits for one
    /// that is under way, and none follows it.
    public func update(_ settings: ControlSettings) {
        rules.with { $0.update(settings) }
    }

    public func handle(_ request: DeviceRequest) async -> Result<JSONValue, DeviceError> {
        do {
            return .success(try await run(request))
        } catch let error as DeviceError {
            return .failure(error)
        } catch is CancellationError {
            return .failure(Self.cancelled)
        } catch {
            return .failure(DeviceError(.failed, "Something went wrong on the Mac."))
        }
    }

    private func run(_ request: DeviceRequest) async throws -> JSONValue {
        let command = try Command(request.action, request.params)
        let chat = request.session
        if command == .end {
            rules.with { $0.end(chat: chat.id) }
            await looks.forget(chat: chat.id)
            return .object([:])
        }
        try await looks.begin()
        do {
            let result = try await run(command, request)
            await looks.finish()
            return result
        } catch {
            await looks.finish()
            throw error
        }
    }

    private func run(_ command: Command, _ request: DeviceRequest) async throws -> JSONValue {
        try check(request)
        switch command {
        case .end: return .object([:])
        case .listApps: return try await listApps(request)
        case .observe(let app, let screenshot):
            try await askIfNeeded(app, request)
            return try await look(app, screenshot: screenshot, request)
        case .act(let act, let capture, let screenshot):
            // Used up from here on, also when the action fails.
            guard let last = await looks.take(capture, chat: request.session.id) else {
                throw DeviceError(.stale, "This capture_id was used or is not the latest. Look again.")
            }
            return try await perform(act, last, screenshot: screenshot ?? last.screenshot, request)
        }
    }

    private func listApps(_ request: DeviceRequest) async throws -> JSONValue {
        let apps = await desktop.apps()
        try check(request)
        let rules = rules.with { $0 }
        return .object([
            "apps": .array(
                apps.map { app in
                    .object([
                        "bundle_id": .string(app.info.bundleID), "name": .string(app.info.name),
                        "running": .bool(app.running),
                        "access": .string(rules.access(app.info.bundleID, chat: request.session.id).rawValue),
                    ])
                })
        ])
    }

    private func askIfNeeded(_ app: String, _ request: DeviceRequest) async throws {
        let chat = request.session
        guard rules.with({ $0.shouldAsk(chat: chat.id, app: app) }) else { return }
        try rules.with { try $0.check(permissions: desktop.permissions, screenshot: false) }
        // Only apps that exist: the question must not carry a name pebble made up.
        guard let info = await desktop.apps().first(where: { $0.info.bundleID.lowercased() == app.lowercased() })?.info
        else { throw DeviceError(.failed, "There is no such app on this Mac.") }
        let answer = await ask(info, chat)
        // Stop, a timeout or a locked screen while asking beat the answer.
        try check(request)
        rules.with { $0.record(answer, chat: chat.id, app: app) }
    }

    private func look(_ app: String, screenshot: Bool, _ request: DeviceRequest) async throws -> JSONValue {
        try check(request, app: app, screenshot: screenshot)
        let pebble = rules.with { $0.settings.pebbleOrigin }
        let (view, target) = try await desktop.look(at: app, screenshot: screenshot, pebble: pebble)
        // Nothing seen leaves the Mac if it was stopped meanwhile.
        try check(request, app: app, screenshot: screenshot)
        let id = UUID().uuidString.lowercased()
        await looks.keep(.init(id: id, app: app, screenshot: screenshot, target: target), chat: request.session.id)
        return try view.json(captureID: id, app: app)
    }

    private func perform(
        _ act: Act, _ last: Look<D.Target>, screenshot: Bool, _ request: DeviceRequest
    ) async throws -> JSONValue {
        try check(request, app: last.app, screenshot: screenshot)
        let steps = try await desktop.plan(act, on: last.target)
        for (sent, step) in steps.enumerated() {
            do {
                try await desktop.send(step, to: last.target) { event in
                    try self.rules.with { rules in
                        try self.check(rules, request, app: last.app, screenshot: false)
                        try event()
                    }
                }
            } catch let error as DeviceError where sent > 0 {
                throw DeviceError(error.code, "\(error.message) Part of the action was already done.")
            }
        }
        do {
            try await Task.sleep(for: settle)
            return try await look(last.app, screenshot: screenshot, request)
        } catch let error as DeviceError {
            throw DeviceError(error.code, "The action was done, but looking again failed: \(error.message)")
        }
    }

    private func check(_ request: DeviceRequest, app: String? = nil, screenshot: Bool = false) throws {
        try rules.with { try check($0, request, app: app, screenshot: screenshot) }
    }

    /// The order of docs/PROTOCOL.md: the person's switches, the Mac, the app.
    private func check(_ rules: Rules, _ request: DeviceRequest, app: String?, screenshot: Bool) throws {
        try rules.check(chat: request.session.id, locked: desktop.isLocked)
        if Task.isCancelled { throw Self.cancelled }
        if ContinuousClock.now >= request.deadline { throw DeviceError(.timeout, "This took too long.") }
        guard let app else { return }
        try rules.check(permissions: desktop.permissions, screenshot: screenshot)
        try rules.check(chat: request.session.id, app: app)
    }

    private static var cancelled: DeviceError { DeviceError(.failed, "Cancelled.") }
}

struct Look<Target: Sendable>: Sendable {
    let id: String
    let app: String
    let screenshot: Bool
    let target: Target
}

/// The latest look of each chat, and the turn of the one request that runs.
private actor Looks<Target: Sendable> {
    private var latest: [String: Look<Target>] = [:]
    private var busy = false

    /// The app sends one request at a time. A second one is a mistake, and is refused.
    func begin() throws {
        if busy { throw DeviceError(.failed, "The Mac is still busy with another request.") }
        busy = true
    }

    func finish() { busy = false }
    func keep(_ look: Look<Target>, chat: String) { latest[chat] = look }
    func forget(chat: String) { latest[chat] = nil }

    func take(_ id: String, chat: String) -> Look<Target>? {
        guard latest[chat]?.id == id else { return nil }
        return latest.removeValue(forKey: chat)
    }
}

private final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value
    init(_ value: Value) { self.value = value }
    func with<T>(_ body: (inout Value) throws -> T) rethrows -> T {
        try lock.withLock { try body(&value) }
    }
}

extension View {
    func json(captureID: String, app: String) throws -> JSONValue {
        var data: [String: JSONValue] = [
            "capture_id": .string(captureID), "app": .string(app), "window": .string(window),
            "width": .int(width), "height": .int(height),
            "elements": try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(elements)),
        ]
        if let jpeg { data["screenshot"] = .string(jpeg.base64EncodedString()) }
        return .object(data)
    }
}
