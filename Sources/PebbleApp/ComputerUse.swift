import Foundation
import Observation
import PebbleControl
import PebbleKit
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

/// What was saved with a touch before, to be confirmed with one touch again.
struct SavedApps: Equatable {
    struct Item: Equatable, Identifiable {
        /// Name and id of the installed app, not from the file.
        var app: AppInfo
        var isOnItsOwn: Bool
        /// When it was not allowed for this address.
        var note: String?
        var id: String { app.bundleID }
    }
    var address: String
    /// Empty when only computer use itself has to be confirmed.
    var items: [Item]

    var title: String {
        switch items.count {
        case 0: "Let pebble use apps on this Mac?"
        case 1: "Let pebble use this app again?"
        default: "Let pebble use these \(items.count) apps again?"
        }
    }
}

/// Runs pebble's requests, and holds the switch, Stop and the app lists of
/// computer use. One request at a time, and beside it one for calendar and
/// reminders. `PebbleControl` checks the same rules again before each event.
@MainActor @Observable
final class ComputerUse {
    struct ActiveChat: Equatable, Identifiable {
        var session: ChatSession
        /// The app it last asked for, if that is installed. Name and id are the
        /// app's own, never the text pebble sent.
        var app: AppInfo?
        var id: String { session.id }
    }

    /// Chats that used the Mac and have not finished with it.
    private(set) var active: [ActiveChat] = [] {
        didSet { if let live, !isActive(live.chat) { self.live = nil } }
    }

    /// For the small panel. Nil while no chat uses an app.
    private(set) var live: LiveView?

    @ObservationIgnored var send: (AppFrame) -> Void = { _ in }
    /// Answers calendar and reminder requests, with rules of its own.
    @ObservationIgnored var handleEntry: @Sendable (DeviceRequest) async -> Result<JSONValue, DeviceError> = { _ in
        .failure(DeviceError(.unsupported, "This Mac does not offer that."))
    }
    /// Shows the question, with "Always" only when the last value is true.
    /// Answers `no` when its task is cancelled.
    @ObservationIgnored var askPerson: (AppInfo, ChatSession, Bool) async -> AccessChoice = { _, _, _ in .init(.no) }
    /// Shows the saved apps. True when the person wants to go on to Touch ID.
    @ObservationIgnored var showSaved: (SavedApps) async -> Bool = { _ in false }
    /// Shows a sensitive action. True when the person wants to go on to Touch ID.
    @ObservationIgnored var showAction: (SensitiveAction, ChatSession) async -> Bool = { _, _ in false }

    /// Chats that may do routine things in an app without asking. Not stored.
    private(set) var onItsOwn: Set<OnItsOwn> = []

    /// The access that counts, by bundle id in small letters: a touch confirmed
    /// it since the start. Another program can write into the file we load, so
    /// what stands there does not count by itself.
    private(set) var confirmed: [String: ConfirmedAccess] = [:]
    /// Saved apps that could not be offered in the window, by bundle id in
    /// small letters, and why. The Mac asks about them.
    private(set) var leftOut: [String: String] = [:]
    /// Apps in the list that wait for the touch for more access, in small letters.
    private(set) var pending: Set<String> = []
    /// What the person changed, to notice it when a touch comes later: how often
    /// everything was taken back, and how often each app was set.
    @ObservationIgnored private var resets = 0
    @ObservationIgnored private var changes: [String: Int] = [:]
    private func mark(_ app: AppInfo) -> [Int] { [resets, changes[app.bundleID.lowercased(), default: 0]] }

    /// "On" from the file takes a touch. Switched on here, the person did it.
    private(set) var isOnConfirmed = false
    @ObservationIgnored private var hasShownSaved = false

    @ObservationIgnored private let preferences: Preferences
    @ObservationIgnored private let authenticator: any Authenticator
    /// Who signed the installed app with this bundle id.
    @ObservationIgnored private let signer: @MainActor (String) -> String?
    /// The installed app with this bundle id, in any case.
    @ObservationIgnored private let installed: @MainActor (String) -> AppInfo?
    @ObservationIgnored private let isBrowser: @MainActor (String) -> Bool
    @ObservationIgnored private var control: (any DeviceControl)?
    @ObservationIgnored private var waiting: [Job] = []
    @ObservationIgnored private var running: Job?
    @ObservationIgnored private var runningEntry: Job?
    private var jobs: [Job] { [running, runningEntry].compactMap { $0 } + waiting }

    private final class Job {
        let request: DeviceRequest
        /// Made here when the connection is gone, to end a chat's access.
        let isOwnEnd: Bool
        var answered = false
        var task: Task<Void, Never>?
        var timer: Task<Void, Never>?
        /// Why a change in the calendar was ended. It may be saved already, so
        /// the answer waits until that is known.
        var ended: DeviceError?
        /// Chats to call stopped once that is known.
        var stopsChat = false
        var isEntry: Bool { request.action.entryKind != nil }
        init(_ request: DeviceRequest, isOwnEnd: Bool = false) {
            self.request = request
            self.isOwnEnd = isOwnEnd
        }
    }

    init(
        preferences: Preferences, authenticator: any Authenticator,
        installed: @escaping @MainActor (String) -> AppInfo? = AppLookup.installed,
        signer: @escaping @MainActor (String) -> String? = AppLookup.signer,
        isBrowser: @escaping @MainActor (String) -> Bool = AppLookup.isBrowser
    ) {
        self.isBrowser = isBrowser
        self.installed = installed
        self.signer = signer
        self.preferences = preferences
        self.authenticator = authenticator
    }

    /// `makeControl` gets the closures that ask the person.
    func start(_ makeControl: (@escaping AskAccess, @escaping Authorize) -> any DeviceControl) {
        let control = makeControl(
            { [weak self] app, chat in await self?.ask(app, chat) ?? .no },
            { [weak self] action, chat in await self?.authorize(action, chat) ?? false })
        control.update(preferences.controlSettings(confirmed: confirmed))
        self.control = control
    }

    // MARK: The person

    /// Changing the pebble address goes through here, so the rules know it.
    func setAddress(_ address: PebbleAddress) {
        preferences.address = address
        forgetConfirmed()
        push()
    }

    var isOn: Bool { preferences.computerUse && !preferences.isStopped }

    private func forgetConfirmed() {
        resets += 1
        confirmed = [:]
        leftOut = [:]
        hasShownSaved = false
    }

    /// Switching on is also what undoes Stop. It gives nothing back by itself:
    /// the saved apps take a touch at the next request.
    func setOn(_ on: Bool) {
        if on != isOn {
            forgetConfirmed()
            isOnConfirmed = on
        }
        preferences.computerUse = on
        preferences.isStopped = false
        if on { preferences.acceptLists() } else { onItsOwn = [] }
        push()
        guard !on else { return }
        active = []
        if let running, running.request.action.acts {
            let error = DeviceError(.failed, "Computer use was switched off; the action may have been done.")
            answer(running, .failure(error))
        }
        answerComputer(DeviceError(.off, "Computer use is switched off on the Mac."))
    }

    /// Ends what is running and refuses every chat, also new ones, until the
    /// person switches computer use on again. Works with nothing listed too.
    func stop() {
        resets += 1
        for job in waiting where job.isEntry { answer(job, .failure(Self.stopped)) }
        endEntry(Self.stopped)
        guard isOn else { return }
        preferences.isStopped = true
        onItsOwn = []
        push()
        let waitingChats = jobs.filter { !$0.answered && !$0.isOwnEnd && !$0.isEntry }.map(\.request.session.id)
        let chats = Set(active.map(\.id) + waitingChats).sorted()
        active = []
        answerComputer(Self.stopped)
        for chat in chats {
            // Pebble would take it as the answer to the change.
            if let runningEntry, runningEntry.ended != nil, runningEntry.request.session.id == chat {
                runningEntry.stopsChat = true
            } else {
                send(.stopped(chat: chat))
            }
        }
    }

    /// Ends the calendar or reminder request that is running, if there is one.
    func endEntry(_ error: DeviceError) {
        guard let runningEntry, !runningEntry.answered else { return }
        if runningEntry.request.action.acts {
            runningEntry.ended = error
            runningEntry.task?.cancel()
        } else {
            answer(runningEntry, .failure(error))
            runNext()
        }
    }

    /// Why no one can allow this app.
    func refusal(_ app: AppInfo) -> String? {
        if app.bundleID.lowercased() == Preferences.ownBundleID { return "Pebble itself is never used" }
        if BlockedApps.contains(app.bundleID) { return "Never used, for your safety" }
        return isBrowser(app.bundleID) ? "Browsers are never used: pebble has its own" : nil
    }

    /// Changes the list; nil means the Mac asks. More access for any of the
    /// apps takes one Touch ID for all, less takes none and holds at once.
    /// False when the person did not confirm it. What was chosen for an app
    /// while the touch was pending is newer, and stays.
    @discardableResult
    func setAccess(_ access: AppAccess?, _ apps: [AppInfo]) async -> Bool {
        // What can never be used can still be taken off the list.
        let apps = apps.filter { access == nil || refusal($0) == nil }
        guard !apps.isEmpty else { return true }
        let isMore = apps.contains(where: { AppAccess.rank(access) > AppAccess.rank(preferences.access($0.bundleID)) })
        // From before the touch: an app put there meanwhile was not confirmed.
        let signers = isMore ? apps.map { signer($0.bundleID) } : []
        let marks = apps.map(mark)
        if isMore {
            let ids = Set(apps.map { $0.bundleID.lowercased() })
            guard pending.isDisjoint(with: ids) else { return false }
            pending.formUnion(ids)
            defer { pending.subtract(ids) }
            let names = apps.count > 3 ? "\(apps.count) apps" : apps.map(\.name).formatted(.list(type: .and))
            let what =
                switch access {
                case .onItsOwn: "let every chat use \(names) and do routine things there on its own"
                case .allowed: "let every chat use \(names)"
                case nil, .never: "let chats ask to use \(names)"
                }
            guard await authenticator.confirm(what), zip(apps, marks).contains(where: { mark($0) == $1 }) else {
                return false
            }
            // The person is at the Mac and sees in Settings that it is on.
            if isOn { isOnConfirmed = true }
        }
        for (i, app) in apps.enumerated() where mark(app) == marks[i] {
            if isMore { set(access, app, confirmed: signers[i]) } else { set(access, app) }
        }
        push()
        return true
    }

    /// Saved as allowed, but nobody confirmed it since the start. An app without
    /// a signer is asked about anyway.
    var unconfirmed: [AppEntry] {
        preferences.apps.filter {
            $0.access != .never && $0.signer != nil && confirmed[$0.id.lowercased()] == nil
                && leftOut[$0.id.lowercased()] == nil && refusal($0.app) == nil
        }
    }

    var needsConfirmation: Bool { !isOnConfirmed || !unconfirmed.isEmpty }

    /// One window with the saved apps, one touch for all. After a no they stay
    /// in the list, and the Mac asks about each.
    func confirmSaved() async {
        hasShownSaved = true
        let address = preferences.address
        for entry in unconfirmed {
            if installed(entry.id) == nil {
                leftOut[entry.id.lowercased()] = "Not installed"
            } else if signer(entry.id) != entry.signer {
                leftOut[entry.id.lowercased()] =
                    "Signed by someone else than before, so the Mac asks. To allow it, remove it and add it again."
            }
        }
        let entries = unconfirmed
        let items = entries.compactMap { entry in
            installed(entry.id).map {
                SavedApps.Item(
                    app: $0, isOnItsOwn: entry.access == .onItsOwn,
                    note: entry.address == address?.originText
                        ? nil : entry.address.map { "Was allowed for \($0)" } ?? "Not known for which address")
            }
        }
        guard let address, !items.isEmpty || !isOnConfirmed else { return }
        func isStillRight() -> Bool { !Task.isCancelled && mayRun() == nil && preferences.address == address }
        guard isStillRight(), await showSaved(SavedApps(address: address.originText, items: items)), isStillRight(),
            await authenticator.confirm(
                "let \(address.originText) use \(items.isEmpty ? "apps on this Mac" : "the apps in this list again")"),
            isStillRight()
        else { return }
        isOnConfirmed = true
        let shown = Set(items.map { $0.id.lowercased() })
        for old in entries where shown.contains(old.id.lowercased()) {
            // Only as it was shown: it may have been changed meanwhile.
            guard let i = preferences.apps.firstIndex(where: { $0.app.isSame(as: old.app) }),
                preferences.apps[i].access == old.access, preferences.apps[i].signer == old.signer,
                let signer = old.signer
            else { continue }
            preferences.apps[i].address = address.originText
            confirmed[old.id.lowercased()] = ConfirmedAccess(access: old.access, signer: signer)
        }
        push()
    }

    private func entry(_ app: AppInfo) -> AppEntry? { preferences.apps.first { $0.app.isSame(as: app) } }

    /// `confirmed`: the signer the person allowed with a touch. Without it the
    /// known one stays, so that another app under the same id is still noticed.
    private func set(_ access: AppAccess?, _ app: AppInfo, confirmed signer: String?? = nil) {
        var entry = entry(app) ?? AppEntry(app: app, access: .never)
        preferences.apps.removeAll { $0.app.isSame(as: app) }
        if AppAccess.rank(access) < AppAccess.rank(.onItsOwn) {
            onItsOwn = onItsOwn.filter { $0.app != app.bundleID.lowercased() }
        }
        let id = app.bundleID.lowercased()
        changes[id, default: 0] += 1
        if access == nil || access == .never { confirmed[id] = nil }
        guard let access else { return }
        entry.access = access
        if let signer {
            entry.signer = signer
            entry.address = preferences.address?.originText
            leftOut[id] = nil
            confirmed[id] = access == .never ? nil : signer.map { ConfirmedAccess(access: access, signer: $0) }
        }
        preferences.apps.append(entry)
        preferences.apps.sort { $0.app.name.localizedStandardCompare($1.app.name) == .orderedAscending }
    }

    private func grant(_ app: AppInfo, _ chat: ChatSession) -> OnItsOwn {
        OnItsOwn(chat: chat.id, app: app.bundleID.lowercased())
    }

    func isOnItsOwn(_ app: AppInfo, _ chat: ChatSession) -> Bool { onItsOwn.contains(grant(app, chat)) }

    private func isActive(_ chat: ChatSession) -> Bool { isActive(chat.id) }
    private func isActive(_ chat: String) -> Bool { active.contains { $0.id == chat } }

    /// Turning it on takes Touch ID, turning it off does not.
    func setOnItsOwn(_ on: Bool, _ app: AppInfo, _ chat: ChatSession) async {
        let grant = grant(app, chat)
        guard on else {
            changes[grant.app, default: 0] += 1
            onItsOwn.remove(grant)
            push()
            return
        }
        let reason = "let one chat do routine things in \(app.name) on its own"
        let before = mark(app)
        guard await authenticator.confirm(reason), mark(app) == before, mayUse(app, chat), isActive(chat) else {
            return
        }
        onItsOwn.insert(grant)
        push()
    }

    private func ask(_ app: AppInfo, _ chat: ChatSession) async -> AccessAnswer {
        guard mayUse(app, chat) else { return .no }
        // Without a signer another app could take its place unnoticed.
        let signer = signer(app.bundleID)
        let before = mark(app)
        let choice = await askPerson(app, chat, signer != nil)
        guard choice.answer != .no, choice.answer != .always || signer != nil, mayUse(app, chat) else { return .no }
        let often = choice.answer == .always ? "every chat always use" : "one chat use"
        let own = choice.onItsOwn ? ", and do routine things there on its own" : ""
        // Stop, the switch or the list may have changed meanwhile.
        guard await authenticator.confirm("let \(often) \(app.name)\(own)"), mark(app) == before, mayUse(app, chat)
        else { return .no }
        isOnConfirmed = true
        if choice.answer == .always {
            // Also when the list says "on its own": that was not the question.
            set(.allowed, app, confirmed: signer)
        }
        if choice.onItsOwn, isActive(chat) { onItsOwn.insert(grant(app, chat)) }
        push()
        return choice.answer
    }

    private func authorize(_ action: SensitiveAction, _ chat: ChatSession) async -> Bool {
        guard mayUse(action.app, chat), await showAction(action, chat), mayUse(action.app, chat) else { return false }
        let what = ChatSession.plainTitle(action.summary)
        return await authenticator.confirm("do this in \(action.app.name): \(what)") && mayUse(action.app, chat)
    }

    private func mayUse(_ app: AppInfo, _ chat: ChatSession) -> Bool {
        !Task.isCancelled && mayRun() == nil && refusal(app) == nil && preferences.access(app.bundleID) != .never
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
            self?.runNext()
        }
        runNext()
    }

    /// A cancelled request gets no answer.
    func cancel(_ id: String) {
        for job in jobs where job.request.id == id && !job.isOwnEnd { close(job) }
        runNext()
    }

    /// Nobody is listening any more: drop everything and end the chats.
    func disconnected() {
        for job in jobs where !job.isOwnEnd { close(job) }
        waiting =
            active.map { chat in
                Job(
                    DeviceRequest(id: "own end", session: chat.session, action: .end, deadline: .now + .seconds(10)),
                    isOwnEnd: true)
            } + waiting.filter(\.isOwnEnd)
        active = []
        onItsOwn = []
        push()
        runNext()
    }

    // MARK: One at a time

    private func runNext() {
        waiting.removeAll(where: \.answered)
        if runningEntry == nil, let i = waiting.firstIndex(where: \.isEntry) {
            let job = waiting.remove(at: i)
            runningEntry = job
            job.task = Task { [weak self, handleEntry] in
                let result = await handleEntry(job.request)
                self?.finished(job, result)
            }
        }
        guard running == nil, let control else { return }
        if let i = waiting.firstIndex(where: { !$0.isEntry }) {
            let job = waiting.remove(at: i)
            running = job
            if !job.isOwnEnd { note(job.request) }
            job.task = Task { [weak self] in
                if let self, !hasShownSaved, needsConfirmation, job.request.action != .end { await confirmSaved() }
                // Answered meanwhile, by Stop or a timeout.
                guard !Task.isCancelled || job.isOwnEnd else {
                    self?.finished(job, .failure(Self.stopped))
                    return
                }
                // Other requests take a touch themselves, for the app.
                if let self, !isOnConfirmed, job.request.action == .listApps {
                    finished(job, .failure(DeviceError(.denied, "The person did not confirm computer use on the Mac.")))
                    return
                }
                let result = await control.handle(job.request)
                self?.finished(job, result)
            }
        }
    }

    private func finished(_ job: Job, _ result: Result<JSONValue, DeviceError>) {
        if !job.answered, job.request.action == .end {
            active.removeAll { $0.id == job.request.session.id }
            onItsOwn = onItsOwn.filter { $0.chat != job.request.session.id }
            push()
        }
        if !job.answered, !job.isEntry, case .success(let data) = result {
            noteUse(job.request)
            noteLive(job.request, data)
        }
        if let ended = job.ended, case .failure(let error) = result, error.code != .timeout {
            answer(job, .failure(ended))
        } else {
            answer(job, result)
        }
        if job.stopsChat { send(.stopped(chat: job.request.session.id)) }
        if running === job { running = nil }
        if runningEntry === job { runningEntry = nil }
        runNext()
    }

    private func note(_ request: DeviceRequest) {
        guard request.action != .end else { return }
        let app = request.params["app"]?.string.flatMap(installed)
        if let i = active.firstIndex(where: { $0.id == request.session.id }) {
            active[i].session = request.session
            if let app { active[i].app = app }
        } else {
            active.append(ActiveChat(session: request.session, app: app))
        }
    }

    /// What the agent gets now. Only what it was allowed to see comes here.
    private func noteLive(_ request: DeviceRequest, _ data: JSONValue) {
        guard [.open, .observe, .click, .type, .key, .scroll].contains(request.action),
            let chat = active.first(where: { $0.id == request.session.id }),
            // Not the one it asked for last: that may have been refused.
            let app = data["app"]?.string.flatMap(installed) ?? chat.app
        else { return }
        let before = live.flatMap { $0.chat == chat.id && $0.app == app ? $0 : nil }
        live = LiveView(
            chat: chat.id, app: app, action: request.action, step: (before?.step ?? 0) + (request.action.acts ? 1 : 0),
            picture: data["screenshot"]?.string.flatMap { Data(base64Encoded: $0) } ?? before?.picture,
            number: (live?.number ?? 0) + 1)
    }

    /// For "last used" in the list.
    private func noteUse(_ request: DeviceRequest) {
        guard request.action != .listApps, request.action != .end,
            let app = active.first(where: { $0.id == request.session.id })?.app,
            let i = preferences.apps.firstIndex(where: { $0.app.isSame(as: app) })
        else { return }
        // Not a write for every click.
        if (preferences.apps[i].lastUsed ?? .distantPast) < .now - 60 { preferences.apps[i].lastUsed = .now }
    }

    private static let stopped = DeviceError(.stopped, "The person pressed Stop on the Mac.")

    private func refusal(_ request: DeviceRequest) -> DeviceError? {
        switch request.action {
        case .listApps, .check, .open, .observe, .click, .type, .key, .scroll, .end: mayRun()
        case .calendarList, .calendarEvents, .calendarCreate, .calendarUpdate, .calendarDelete, .reminderLists,
            .reminderItems, .reminderCreate, .reminderComplete:
            nil
        // No `default`: a new action has to be sorted in here.
        case .locationGet, .placesSearch, .homeList, .homeSet, .homeScene:
            DeviceError(.unsupported, "This Mac does not offer \(request.action.rawValue).")
        }
    }

    private func mayRun() -> DeviceError? {
        if preferences.isStopped { return Self.stopped }
        if !preferences.computerUse { return DeviceError(.off, "Computer use is switched off on the Mac.") }
        return nil
    }

    private func push() {
        var settings = preferences.controlSettings(confirmed: confirmed)
        settings.onItsOwn = onItsOwn
        control?.update(settings)
    }

    /// Everything of computer use; calendar and reminders go on.
    private func answerComputer(_ error: DeviceError) {
        for job in jobs where !job.isOwnEnd && !job.isEntry { answer(job, .failure(error)) }
        waiting = waiting.filter { $0.isOwnEnd || $0.isEntry }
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
        // A look that never ends must not block the next. A change does: there
        // are never two at once.
        if runningEntry === job, !job.request.action.acts { runningEntry = nil }
    }
}
