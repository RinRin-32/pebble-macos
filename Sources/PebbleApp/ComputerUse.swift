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
        /// Made here when the connection is gone, to end a chat's access.
        let isOwnEnd: Bool
        var answered = false
        var task: Task<Void, Never>?
        var timer: Task<Void, Never>?
        init(_ request: DeviceRequest, isOwnEnd: Bool = false) {
            self.request = request
            self.isOwnEnd = isOwnEnd
        }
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

    var isOn: Bool { preferences.computerUse && !preferences.isStopped }

    /// Switching on is also what undoes Stop.
    func setOn(_ on: Bool) {
        preferences.computerUse = on
        preferences.isStopped = false
        if on { preferences.acceptLists() }
        push()
        guard !on else { return }
        active = []
        answerAll(DeviceError(.off, "Computer use is switched off on the Mac."))
    }

    /// Ends what is running and refuses every chat, also new ones, until the
    /// person switches computer use on again. Works with nothing listed too.
    func stop() {
        guard isOn else { return }
        preferences.isStopped = true
        push()
        let jobs = [running].compactMap { $0 } + waiting
        let waitingChats = jobs.filter { !$0.answered && !$0.isOwnEnd }.map(\.request.session.id)
        let chats = Set(active.map(\.id) + waitingChats).sorted()
        active = []
        answerAll(Self.stopped)
        for chat in chats { send(.stopped(chat: chat)) }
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
        guard mayRun() == nil, !preferences.controlSettings.blocked.contains(app.bundleID) else { return .no }
        let answer = await askPerson(app, chat)
        // Stop, the switch or the block list may have changed meanwhile.
        guard !Task.isCancelled, mayRun() == nil,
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
        for job in [running].compactMap({ $0 }) + waiting where job.request.id == id && !job.isOwnEnd {
            close(job)
        }
    }

    /// Nobody is listening any more: drop everything and end the chats.
    func disconnected() {
        for job in [running].compactMap({ $0 }) + waiting where !job.isOwnEnd { close(job) }
        waiting =
            active.map { chat in
                Job(
                    DeviceRequest(id: "own end", session: chat.session, action: .end, deadline: .now + .seconds(10)),
                    isOwnEnd: true)
            } + waiting.filter(\.isOwnEnd)
        active = []
        runNext()
    }

    // MARK: One at a time

    private func runNext() {
        guard running == nil, let control else { return }
        while !waiting.isEmpty {
            let job = waiting.removeFirst()
            if job.answered { continue }
            running = job
            if !job.isOwnEnd { note(job.request) }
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
        case .listApps, .check, .open, .observe, .click, .type, .key, .scroll, .end: mayRun()
        // No `default`: a new action has to be sorted in here.
        case .calendarList, .calendarEvents, .calendarCreate, .calendarUpdate, .calendarDelete, .reminderLists,
            .reminderItems, .reminderCreate, .reminderComplete, .locationGet, .placesSearch, .homeList, .homeSet,
            .homeScene:
            DeviceError(.unsupported, "This Mac does not offer \(request.action.rawValue).")
        }
    }

    private func mayRun() -> DeviceError? {
        if preferences.isStopped { return Self.stopped }
        if !preferences.computerUse { return DeviceError(.off, "Computer use is switched off on the Mac.") }
        return nil
    }

    private func push() { control?.update(preferences.controlSettings) }

    private func answerAll(_ error: DeviceError) {
        for job in [running].compactMap({ $0 }) + waiting where !job.isOwnEnd { answer(job, .failure(error)) }
        waiting = waiting.filter(\.isOwnEnd)
    }

    /// Sends one answer per request, the first one.
    private func answer(_ job: Job, _ result: Result<JSONValue, DeviceError>) {
        guard !job.answered else { return }
        close(job)
        guard !job.isOwnEnd else { return }
        send(.result(id: job.request.id, result))
    }

    private func close(_ job: Job) {
        job.answered = true
        job.timer?.cancel()
        job.task?.cancel()
    }
}
