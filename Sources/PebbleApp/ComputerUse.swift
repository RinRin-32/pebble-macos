import Observation
import PebbleProtocol

/// What the person chose, before Touch ID confirms it.
struct AccessChoice: Equatable {
    var answer: AccessAnswer
    var onItsOwn = false
    init(_ answer: AccessAnswer, onItsOwn: Bool = false) {
        self.answer = answer
        self.onItsOwn = onItsOwn
    }
}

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
    @ObservationIgnored var askPerson: (AppInfo, ChatSession) async -> AccessChoice = { _, _ in .init(.no) }
    /// Shows a sensitive action. True when the person wants to go on to Touch ID.
    @ObservationIgnored var showAction: (SensitiveAction, ChatSession) async -> Bool = { _, _ in false }

    /// Chats that may do routine things in an app without asking. Not stored.
    private(set) var onItsOwn: Set<OnItsOwn> = []

    @ObservationIgnored private let preferences: Preferences
    @ObservationIgnored private let authenticator: any Authenticator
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

    init(preferences: Preferences, authenticator: any Authenticator) {
        self.preferences = preferences
        self.authenticator = authenticator
    }

    /// `makeControl` gets the closures that ask the person.
    func start(_ makeControl: (@escaping AskAccess, @escaping Authorize) -> any DeviceControl) {
        let control = makeControl(
            { [weak self] app, chat in await self?.ask(app, chat) ?? .no },
            { [weak self] action, chat in await self?.authorize(action, chat) ?? false })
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
        if !on { onItsOwn = [] }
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
        onItsOwn = []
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
        onItsOwn = onItsOwn.filter { $0.app != app.bundleID }
        push()
    }

    func block(_ app: AppInfo) {
        preferences.allowedApps.removeAll { $0.bundleID == app.bundleID }
        if !preferences.blockedApps.contains(where: { $0.bundleID == app.bundleID }) {
            preferences.blockedApps.append(app)
        }
        onItsOwn = onItsOwn.filter { $0.app != app.bundleID }
        push()
    }

    func unblock(_ app: AppInfo) {
        preferences.blockedApps.removeAll { $0.bundleID == app.bundleID }
        push()
    }

    /// Turning it on takes Touch ID, turning it off does not.
    func setOnItsOwn(_ on: Bool, _ app: AppInfo, _ chat: ChatSession) async {
        let grant = OnItsOwn(chat: chat.id, app: app.bundleID)
        guard on else {
            onItsOwn.remove(grant)
            push()
            return
        }
        let reason = "let “\(chat.shownTitle)” do routine things in \(app.name) on its own"
        guard await authenticator.confirm(reason), mayUse(app, chat),
            active.contains(where: { $0.id == chat.id })
        else { return }
        onItsOwn.insert(grant)
        push()
    }

    private func ask(_ app: AppInfo, _ chat: ChatSession) async -> AccessAnswer {
        guard mayUse(app, chat) else { return .no }
        let choice = await askPerson(app, chat)
        guard choice.answer != .no, mayUse(app, chat) else { return .no }
        let often = choice.answer == .always ? "every chat always use" : "“\(chat.shownTitle)” use"
        let own = choice.onItsOwn ? ", and do routine things there on its own" : ""
        // Stop, the switch or the block list may have changed meanwhile.
        guard await authenticator.confirm("let \(often) \(app.name)\(own)"), mayUse(app, chat) else { return .no }
        if choice.answer == .always, !preferences.allowedApps.contains(where: { $0.bundleID == app.bundleID }) {
            preferences.allowedApps.append(app)
        }
        if choice.onItsOwn { onItsOwn.insert(OnItsOwn(chat: chat.id, app: app.bundleID)) }
        push()
        return choice.answer
    }

    private func authorize(_ action: SensitiveAction, _ chat: ChatSession) async -> Bool {
        guard mayUse(action.app, chat), await showAction(action, chat), mayUse(action.app, chat) else { return false }
        let what = String(action.summary.prefix(100))
        return await authenticator.confirm("do this in \(action.app.name): \(what)") && mayUse(action.app, chat)
    }

    private func mayUse(_ app: AppInfo, _ chat: ChatSession) -> Bool {
        !Task.isCancelled && mayRun(chat) == nil && !preferences.controlSettings.blocked.contains(app.bundleID)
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
        onItsOwn = []
        push()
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
            onItsOwn = onItsOwn.filter { $0.chat != job.request.session.id }
            push()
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

    private func push() {
        var settings = preferences.controlSettings
        settings.onItsOwn = onItsOwn
        control?.update(settings)
    }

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
