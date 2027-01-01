import PebbleProtocol

/// What a new chat can begin with. A part that pebble does not give, because the
/// person may not see it or it failed, stays as it was before.
public struct StartChoices: Equatable, Sendable {
    public struct Model: Identifiable, Equatable, Sendable {
        /// What `ChatList.make` takes.
        public let id: String
        /// What is behind it, if that says more.
        public let model: String
    }
    public struct Project: Identifiable, Equatable, Sendable {
        public let id: String
        public let name: String
    }
    public var models: [Model] = []
    /// The model without a choice. Nil: not known.
    public var usualModel: String?
    public var usualCoordinatorModel: String?
    public var projects: [Project] = []
    /// How a new chat of this person asks. Nil: not known.
    public var usualMode: ApprovalMode.Kind?
    public var hasJudge = false
    /// A new chat may run everything without asking, whatever `usualMode` says. Only
    /// the chat itself knows for sure. An older pebble does not say it: false.
    public var mayNeverAsk = false

    public init() {}

    init(models: JSONValue?, projects: JSONValue?, approval: JSONValue?, before: StartChoices = StartChoices()) {
        self = before
        func name(_ value: JSONValue?) -> String? { value?.string.flatMap { $0.isEmpty ? nil : $0 } }
        if let rows = models?["models"]?.array {
            self.models = rows.compactMap { row in
                name(row["alias"]).map { Model(id: $0, model: row["model"]?.string ?? "") }
            }
            usualModel = name(models?["default_alias"])
            usualCoordinatorModel = name(models?["coordinator_default_alias"])
        }
        if let rows = projects?["projects"]?.array {
            self.projects = rows.compactMap { row in
                name(row["project_id"]).map { Project(id: $0, name: name(row["name"]) ?? $0) }
            }
        }
        if let mode = approval?["mode"]?.string {
            usualMode = ApprovalMode.Kind(rawValue: mode)
            hasJudge = approval?["judge"]?.bool == true
            mayNeverAsk = approval?["never_asks"]?.bool == true
        }
    }
}

extension PebbleClient {
    /// `before`: what is known already.
    public func startChoices(before: StartChoices = StartChoices()) async -> StartChoices {
        func ask(_ what: String) async -> JSONValue? { try? await json(["v1", "api", what]) }
        async let (models, projects, approval) = (ask("models"), ask("projects"), ask("approval-default"))
        return await StartChoices(models: models, projects: projects, approval: approval, before: before)
    }
}
