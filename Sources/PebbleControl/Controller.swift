import Foundation
import PebbleProtocol

/// Carries out pebble's requests on this Mac, as far as the rules allow.
public final class Controller<D: Desktop>: DeviceControl {
    private let desktop: D
    private let ask: AskAccess
    private let authorize: Authorize
    /// How long a touch counts.
    private let touch: Duration
    private let rules = Locked(Rules())
    private let looks = Looks<D.Target>()
    /// How long an app gets to show the effect of an action.
    private let settle: Duration
    /// How long an app that was opened gets to show its window.
    private let start: Duration

    public init(
        desktop: D, settle: Duration = .milliseconds(300), start: Duration = .seconds(10),
        touch: Duration = .seconds(60), authorize: @escaping Authorize = { _, _ in false }, ask: @escaping AskAccess
    ) {
        self.authorize = authorize
        self.touch = touch
        self.start = start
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
        // What the chat may do is tied to this moment, before any waiting.
        let turn = Turn(request: request, generation: rules.with { $0.generation(chat: chat.id) })
        if command == .end {
            rules.with { $0.end(chat: chat.id) }
            await looks.forget(chat: chat.id)
            return .object([:])
        }
        try await looks.begin()
        do {
            let result = try await run(command, turn)
            await looks.finish()
            return result
        } catch {
            await looks.finish()
            throw error
        }
    }

    private func run(_ command: Command, _ turn: Turn) async throws -> JSONValue {
        try check(turn)
        switch command {
        case .end: return .object([:])
        case .listApps: return try await listApps(turn)
        case .open(let app, let screenshot):
            let opinion = try Opinion(turn.request.params)
            // Before the question about the app: this was to run unasked.
            if opinion.needsAuto, !desktop.isBrowser(app), !rules.with({ $0.isBlocked(app) }) {
                let signer = await desktop.signer(of: app)
                guard opensInAuto(app, signer, opinion.level) else { throw Self.notAuto }
            }
            try await askIfNeeded(app, turn)
            return try await open(app, screenshot: screenshot, opinion, turn)
        case .observe(let app, let screenshot):
            try await askIfNeeded(app, turn)
            return try await look(app, screenshot: screenshot, turn)
        case .check(let command, let level, let reason):
            return try await judge(command, level, reason, turn)
        case .act(let act, let capture, let screenshot):
            let opinion = try Opinion(turn.request.params)
            // Used up from here on, also when the action fails.
            guard var last = await looks.take(capture, chat: turn.chat.id),
                last.generation == turn.generation
            else {
                throw DeviceError(
                    .stale, "This capture_id was used, is not the latest, or is from before a Stop. Look again.")
            }
            if opinion.level == .sensitive { last.opinion = opinion }
            return try await perform(
                act, last, needsAuto: opinion.needsAuto, screenshot: screenshot ?? last.screenshot, turn)
        }
    }

    private func listApps(_ turn: Turn) async throws -> JSONValue {
        let apps = await desktop.apps()
        try check(turn)
        // Not what the person chose for each: that is not pebble's business.
        let rules = rules.with { $0 }
        let usable = apps.map(\.info).filter { !desktop.isBrowser($0.bundleID) && !rules.isBlocked($0.bundleID) }
        return .object([
            "apps": .array(
                usable.map { .object(["bundle_id": .string($0.bundleID), "name": .string($0.name)]) })
        ])
    }

    private func askIfNeeded(_ app: String, _ turn: Turn) async throws {
        if desktop.isBrowser(app) {
            throw DeviceError(.blocked, "Browsers on the Mac are never used. Use pebble's own browser.")
        }
        if await desktop.isPebble(app) { throw DeviceError.pebbleItself }
        let chat = turn.chat
        let signer = await desktop.signer(of: app)
        guard rules.with({ $0.shouldAsk(chat: chat.id, app: app, signer: signer) }) else { return }
        try rules.with { try $0.check(permissions: desktop.permissions, screenshot: false) }
        // Only apps that exist: the question must not carry a name pebble made up.
        guard let info = await desktop.apps().first(where: { $0.info.bundleID.lowercased() == app.lowercased() })?.info
        else { throw DeviceError(.failed, "There is no such app on this Mac.") }
        let answer = await ask(info, chat)
        // Stop, a timeout or a locked screen while asking beat the answer.
        try rules.with {
            try check($0, turn)
            $0.record(answer, chat: chat.id, app: app, signer: signer)
        }
    }

    /// Opens the app, then looks until it shows a window.
    private func open(
        _ app: String, screenshot: Bool, _ opinion: Opinion, _ turn: Turn
    ) async throws -> JSONValue {
        let pebble = rules.with { $0.settings.pebbleOrigin }
        let until: ContinuousClock.Instant?
        let asked = await desktop.signer(of: app)
        if opinion.level == .sensitive {
            let info = await info(app)
            let action = SensitiveAction(
                app: info, window: "", summary: "Open \(Judge.quoted(info.name))", pebbleReason: opinion.reason)
            until = try await touched(action, turn) {
                try self.check(turn, app: app, signer: asked, pebble: pebble, screenshot: screenshot)
            }
        } else {
            until = nil
        }
        // The app may have been replaced while the person was asked.
        let signer = await desktop.signer(of: app)
        try await desktop.open(app) { event in
            try self.rules.with { rules in
                try self.check(rules, turn, app: app, signer: signer, pebble: pebble, screenshot: screenshot)
                try Self.check(until)
                try event()
            }
        }
        do {
            return try await waitForWindow(app, screenshot: screenshot, turn) {
                try self.check(turn, app: app, signer: signer, pebble: pebble, screenshot: screenshot)
            }
        } catch {
            // As in `perform`: it was done, whatever happened then.
            let why = (error as? DeviceError ?? Self.cancelled).message
            throw DeviceError(.failed, "The app was opened, but looking at it failed: \(why)")
        }
    }

    private func waitForWindow(
        _ app: String, screenshot: Bool, _ turn: Turn, check: () throws -> Void
    ) async throws -> JSONValue {
        let end = ContinuousClock.now + start
        while true {
            try await Task.sleep(for: settle)
            do {
                return try await look(app, screenshot: screenshot, turn)
            } catch let error as DeviceError where [.failed, .stale].contains(error.code) {
                try check()
                guard ContinuousClock.now < end else {
                    throw DeviceError(.failed, "It shows no window that can be used yet.")
                }
            }
        }
    }

    private func look(_ app: String, screenshot: Bool, _ turn: Turn) async throws -> JSONValue {
        let pebble = rules.with { $0.settings.pebbleOrigin }
        var signer = await desktop.signer(of: app)
        try check(turn, app: app, signer: signer, pebble: pebble, screenshot: screenshot)
        let (view, target) = try await desktop.look(at: app, screenshot: screenshot, pebble: pebble)
        // Nothing seen leaves the Mac if it was stopped meanwhile, or if the
        // window is one of another app with the same id.
        signer = await desktop.signer(of: target)
        try check(turn, app: app, signer: signer, pebble: pebble, screenshot: screenshot)
        let id = UUID().uuidString.lowercased()
        let look = Look(
            id: id, app: app, signer: signer, screenshot: screenshot, pebble: pebble, generation: turn.generation,
            target: target)
        await looks.keep(look, chat: turn.chat.id)
        return try view.json(captureID: id, app: app)
    }

    /// Says how an action would be judged. Does nothing, asks nobody, and
    /// leaves the capture as it is.
    private func judge(_ command: Command, _ level: Level, _ reason: String?, _ turn: Turn) async throws -> JSONValue {
        let app: String
        let signer: String?
        let judgement: Judgement
        var auto = false
        switch command {
        case .open(let id, _):
            guard !desktop.isBrowser(id), !rules.with({ $0.isBlocked(id) })
            else {
                throw DeviceError(.blocked, "This app can never be used.")
            }
            if await desktop.isPebble(id) { throw DeviceError.pebbleItself }
            guard
                let info = await desktop.apps().first(where: { $0.info.bundleID.lowercased() == id.lowercased() })?.info
            else { throw DeviceError(.failed, "There is no such app on this Mac.") }
            app = id
            signer = await desktop.signer(of: id)
            judgement = Judgement(level: .routine, summary: "Open \(Judge.quoted(info.name))")
            auto = opensInAuto(id, signer, level)
        case .act(let act, let capture, _):
            guard let last = await looks.peek(capture, chat: turn.chat.id), last.generation == turn.generation else {
                throw DeviceError(.stale, "This capture_id is not the latest. Look again.")
            }
            try check(turn, app: last.app, signer: last.signer, pebble: last.pebble)
            let plan = try await desktop.plan(act, on: last.target)
            app = last.app
            signer = last.signer
            judgement = Judge.judge(act, plan.facts, app: app)
            auto = judgement.auto && max(level, last.opinion.level) == .routine
            if level == .sensitive {
                await looks.raise(capture, chat: turn.chat.id, Opinion(level: level, reason: reason))
            }
        default: throw DeviceError(.failed, "check needs an action that acts.")
        }
        let onItsOwn = rules.with { $0.isOnItsOwn(app, chat: turn.chat.id, signer: signer) }
        try check(turn)
        return .object([
            "level": .string(max(level, judgement.level).rawValue), "label": .string(judgement.summary),
            "on_its_own": .bool(onItsOwn), "auto": .bool(auto),
        ])
    }

    private func opensInAuto(_ app: String, _ signer: String?, _ level: Level) -> Bool {
        level == .routine && rules.with { $0.isAllowedForGood(app, signer: signer) }
    }

    private static var notAuto: DeviceError {
        DeviceError(.stale, "This may not run by itself any more. Nothing was done. Check it again.")
    }

    /// Asks the person if the act is sensitive. Afterwards everything is
    /// planned and judged again: it has to be the same act on the same thing.
    private func approved(
        _ act: Act, _ last: Look<D.Target>, needsAuto: Bool, _ turn: Turn
    ) async throws -> (plan: Plan<D.Step>, until: ContinuousClock.Instant?) {
        let plan = try await desktop.plan(act, on: last.target)
        let judgement = Judge.judge(act, plan.facts, app: last.app)
        if needsAuto, !judgement.auto || last.opinion.level == .sensitive {
            // Nothing was done, so pebble can check the same thing again.
            await looks.keep(last, chat: turn.chat.id)
            throw Self.notAuto
        }
        guard max(judgement.level, last.opinion.level) == .sensitive else { return (plan, nil) }
        let action = SensitiveAction(
            app: await info(last.app), window: plan.facts.window,
            summary: judgement.summary, text: judgement.text, pebbleReason: last.opinion.reason)
        let until = try await touched(action, turn) {
            try self.check(turn, app: last.app, signer: last.signer, pebble: last.pebble)
        }
        let again = try await desktop.plan(act, on: last.target)
        guard again.facts == plan.facts else {
            throw DeviceError(.stale, "The window changed while the person was asked. Look again.")
        }
        return (again, until)
    }

    /// Asks for a touch, unless the person just said no. Returns how long it
    /// counts. `check` runs before the question and after the answer.
    private func touched(
        _ action: SensitiveAction, _ turn: Turn, check: () throws -> Void
    ) async throws -> ContinuousClock.Instant {
        let app = action.app.bundleID
        try check()
        guard rules.with({ $0.mayAskForTouch(app: app) }) else {
            throw DeviceError(.denied, "The person just refused something in this app. Do not ask again for 2 minutes.")
        }
        let yes = await authorize(action, turn.chat)
        let until = ContinuousClock.now + touch
        // Before the check: no answer often ends in a timeout.
        if !yes { rules.with { $0.touchRefused(app: app) } }
        try check()
        guard yes else { throw DeviceError(.denied, "The person did not approve this action.") }
        return until
    }

    private static func check(_ until: ContinuousClock.Instant?) throws {
        if let until, ContinuousClock.now >= until { throw DeviceError(.denied, "The approval ran out.") }
    }

    private func info(_ app: String) async -> AppInfo {
        await desktop.apps().first { $0.info.bundleID.lowercased() == app.lowercased() }?.info
            ?? AppInfo(bundleID: app, name: app)
    }

    private func perform(
        _ act: Act, _ last: Look<D.Target>, needsAuto: Bool, screenshot: Bool, _ turn: Turn
    ) async throws -> JSONValue {
        try check(turn, app: last.app, signer: last.signer, pebble: last.pebble, screenshot: screenshot)
        let (plan, until) = try await approved(act, last, needsAuto: needsAuto, turn)
        for (sent, step) in plan.steps.enumerated() {
            do {
                try await desktop.send(step, to: last.target) { event in
                    try self.rules.with { rules in
                        try self.check(rules, turn, app: last.app, signer: last.signer, pebble: last.pebble)
                        try Self.check(until)
                        try event()
                    }
                }
            } catch let error where sent > 0 {
                // Not the code of what ended it: `denied` would read as "not done".
                let why = (error as? DeviceError ?? Self.cancelled).message
                throw DeviceError(.failed, "\(why) Part of the action was already done.")
            }
        }
        do {
            try await Task.sleep(for: settle)
            let next = try await look(last.app, screenshot: screenshot, turn)
            guard let note = plan.note, case .object(var data) = next else { return next }
            data["note"] = .string(note)
            return .object(data)
        } catch {
            // Never the code of the look: `denied` would read as "not done".
            let why = (error as? DeviceError ?? Self.cancelled).message
            throw DeviceError(.failed, "The action was done, but looking again failed: \(why)")
        }
    }

    private func check(
        _ turn: Turn, app: String? = nil, signer: String? = nil, pebble: String? = nil, screenshot: Bool = false
    ) throws {
        try rules.with { try check($0, turn, app: app, signer: signer, pebble: pebble, screenshot: screenshot) }
    }

    /// The order of docs/PROTOCOL.md: the person's switches, the Mac, the app.
    /// `pebble` is the address that the window was checked against.
    private func check(
        _ rules: Rules, _ turn: Turn, app: String? = nil, signer: String? = nil, pebble: String? = nil,
        screenshot: Bool = false
    ) throws {
        try rules.check(chat: turn.chat.id, locked: desktop.isLocked)
        if Task.isCancelled { throw Self.cancelled }
        if ContinuousClock.now >= turn.request.deadline { throw DeviceError(.timeout, "This took too long.") }
        guard rules.generation(chat: turn.chat.id) == turn.generation else {
            throw DeviceError(.stale, "This chat was stopped or ended meanwhile. Look again.")
        }
        guard let app else { return }
        try rules.check(permissions: desktop.permissions, screenshot: screenshot)
        try rules.check(chat: turn.chat.id, app: app, signer: signer)
        guard rules.settings.pebbleOrigin == pebble else {
            throw DeviceError(.stale, "The address of pebble changed. Look again.")
        }
    }

    private static var cancelled: DeviceError { DeviceError(.failed, "Cancelled.") }
}

/// A request, and the generation of its chat when it came.
private struct Turn {
    let request: DeviceRequest
    let generation: Int
    var chat: ChatSession { request.session }
}

struct Look<Target: Sendable>: Sendable {
    let id: String
    let app: String
    /// Who signed the process. Every event goes to that process only.
    let signer: String?
    let screenshot: Bool
    /// The address the window was checked against.
    let pebble: String?
    let generation: Int
    let target: Target
    /// What pebble thinks of the next action, if that is stricter.
    var opinion = Opinion()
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

    func peek(_ id: String, chat: String) -> Look<Target>? { latest[chat]?.id == id ? latest[chat] : nil }

    func raise(_ id: String, chat: String, _ opinion: Opinion) {
        guard latest[chat]?.id == id else { return }
        latest[chat]?.opinion = opinion
    }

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
            "more": .bool(more),
        ]
        if let jpeg { data["screenshot"] = .string(jpeg.base64EncodedString()) }
        return .object(data)
    }
}
