import Observation
import PebbleProtocol

/// Runs pebble's requests one at a time, and holds the switch, Stop and the
/// app lists. `PebbleControl` checks the same rules again before each event.
@MainActor @Observable
final class ComputerUse {
    struct ActiveChat: Equatable, Identifiable {
        var session: ChatSession
        /// Bundle id of the app it last looked at.
        var app: String?
        var id: String { session.id }
    }

    /// Chats that used the Mac and have not finished with it.
    private(set) var active: [ActiveChat] = []

    @ObservationIgnored var send: (AppFrame) -> Void = { _ in }
    /// Shows the question. Answers `no` when its task is cancelled.
    @ObservationIgnored var askPerson: (AppInfo, ChatSession) async -> AccessAnswer = { _, _ in .no }

    @ObservationIgnored private let preferences: Preferences
    @ObservationIgnored private var control: (any DeviceControl)?
    @ObservationIgnored private var waiting: [Job] = []
    @ObservationIgnored private var running: Job?

    private final class Job {
        let request: DeviceRequest
        var answered = false
        var task: Task<Void, Never>?
        var timer: Task<Void, Never>?
        init(_ request: DeviceRequest) { self.request = request }
    }

    init(preferences: Preferences) { self.preferences = preferences }

    /// `makeControl` gets the closure that asks the person.
    func start(_ makeControl: (@escaping AskAccess) -> any DeviceControl) {
        let control = makeControl { [weak self] app, chat in await self?.ask(app, chat) ?? .no }
        control.update(preferences.controlSettings)
        self.control = control
    }

    // MARK: The person

    /// Changing the pebble address goes through here, so the rules know it.
    func setAddress(_ address: PebbleAddress) {
        preferences.address = address
        push()
    }

    var isOn: Bool { preferences.computerUse }

    func setOn(_ on: Bool) {
        preferences.computerUse = on
        push()
        guard !on else { return }
        active = []
        answerAll(DeviceError(.off, "Computer use is switched off on the Mac."))
    }

    /// Stops every chat that is using the Mac or waiting to.
    func stop() {
        var chats = active.map(\.session)
        for job in [running].compactMap({ $0 }) + waiting
        where !job.answered && !chats.contains(where: { $0.id == job.request.session.id }) {
            chats.append(job.request.session)
        }
        let known = Set(preferences.stoppedChats.map(\.id))
        preferences.stoppedChats += chats.filter { !known.contains($0.id) }
        push()
        active = []
        answerAll(Self.stopped)
        for chat in chats { send(.stopped(chat: chat.id)) }
    }

    func allowAgain(_ chat: ChatSession) {
        preferences.stoppedChats.removeAll { $0.id == chat.id }
        push()
    }

    func removeAllowed(_ app: AppInfo) {
        preferences.allowedApps.removeAll { $0.bundleID == app.bundleID }
        push()
    }

    func block(_ app: AppInfo) {
        preferences.allowedApps.removeAll { $0.bundleID == app.bundleID }
        if !preferences.blockedApps.contains(where: { $0.bundleID == app.bundleID }) {
            preferences.blockedApps.append(app)
        }
        push()
    }

    func unblock(_ app: AppInfo) {
        preferences.blockedApps.removeAll { $0.bundleID == app.bundleID }
        push()
    }

    private func ask(_ app: AppInfo, _ chat: ChatSession) async -> AccessAnswer {
        guard mayRun(chat) == nil, !preferences.controlSettings.blocked.contains(app.bundleID) else { return .no }
        let answer = await askPerson(app, chat)
        // Stop, the switch or the block list may have changed meanwhile.
        guard !Task.isCancelled, mayRun(chat) == nil,
            !preferences.controlSettings.blocked.contains(app.bundleID)
        else { return .no }
        if answer == .always, !preferences.allowedApps.contains(where: { $0.bundleID == app.bundleID }) {
            preferences.allowedApps.append(app)
            push()
        }
        return answer
    }

    // MARK: Pebble

    func receive(_ request: DeviceRequest) {
        let job = Job(request)
        if let error = refusal(request) {
            answer(job, .failure(error))
            return
        }
        waiting.append(job)
        job.timer = Task { [weak self] in
            try? await Task.sleep(until: request.deadline, clock: .continuous)
            guard !Task.isCancelled else { return }
            self?.answer(job, .failure(DeviceError(.timeout, "Not finished in time.")))
        }
        runNext()
    }

    /// A cancelled request gets no answer.
    func cancel(_ id: String) {
        for job in [running].compactMap({ $0 }) + waiting where job.request.id == id {
            close(job)
        }
    }

    /// Nobody is listening any more: drop everything and end the chats.
    func disconnected() {
        for job in [running].compactMap({ $0 }) + waiting { close(job) }
        waiting = active.map { chat in
            let job = Job(
                DeviceRequest(id: "", session: chat.session, action: .end, deadline: .now + .seconds(10)))
            job.answered = true
            return job
        }
        active = []
        runNext()
    }

    // MARK: One at a time

    private func runNext() {
        guard running == nil, let control else { return }
        while !waiting.isEmpty {
            let job = waiting.removeFirst()
            let isOwnEnd = job.request.id.isEmpty
            if job.answered && !isOwnEnd { continue }
            running = job
            if !isOwnEnd { note(job.request) }
            job.task = Task { [weak self] in
                let result = await control.handle(job.request)
                self?.finished(job, result)
            }
            return
        }
    }

    private func finished(_ job: Job, _ result: Result<JSONValue, DeviceError>) {
        if !job.answered, job.request.action == .end {
            active.removeAll { $0.id == job.request.session.id }
        }
        answer(job, result)
        running = nil
        runNext()
    }

    private func note(_ request: DeviceRequest) {
        guard request.action != .end else { return }
        let app = request.params["app"]?.string
        if let i = active.firstIndex(where: { $0.id == request.session.id }) {
            active[i].session = request.session
            if let app { active[i].app = app }
        } else {
            active.append(ActiveChat(session: request.session, app: app))
        }
    }

    private static let stopped = DeviceError(.stopped, "The person pressed Stop on the Mac.")

    private func refusal(_ request: DeviceRequest) -> DeviceError? {
        switch request.action {
        case .listApps, .observe, .click, .type, .key, .scroll, .end: mayRun(request.session)
        // No `default`: a new action has to be sorted in here.
        case .calendarList, .calendarEvents, .calendarCreate, .calendarUpdate, .calendarDelete, .reminderLists,
            .reminderItems, .reminderCreate, .reminderComplete, .locationGet, .placesSearch, .homeList, .homeSet,
            .homeScene:
            DeviceError(.unsupported, "This Mac does not offer \(request.action.rawValue).")
        }
    }

    private func mayRun(_ chat: ChatSession) -> DeviceError? {
        if !preferences.computerUse { return DeviceError(.off, "Computer use is switched off on the Mac.") }
        if preferences.stoppedChats.contains(where: { $0.id == chat.id }) { return Self.stopped }
        return nil
    }

    private func push() { control?.update(preferences.controlSettings) }

    private func answerAll(_ error: DeviceError) {
        for job in [running].compactMap({ $0 }) + waiting { answer(job, .failure(error)) }
        waiting = []
    }

    /// Sends one answer per request, the first one.
    private func answer(_ job: Job, _ result: Result<JSONValue, DeviceError>) {
        guard !job.answered else { return }
        close(job)
        send(.result(id: job.request.id, result))
    }

    private func close(_ job: Job) {
        job.answered = true
        job.timer?.cancel()
        job.task?.cancel()
    }
}
