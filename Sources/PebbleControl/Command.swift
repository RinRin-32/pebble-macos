import Foundation
import PebbleProtocol

public enum MouseButton: String, Sendable { case left, right }
public enum Direction: String, Sendable { case up, down, left, right }

/// Where to click: an element, or a pixel of the screenshot.
public enum Place: Equatable, Sendable {
    case ref(String)
    case point(x: Double, y: Double)
}

/// An action that touches the app.
public enum Act: Equatable, Sendable {
    case click(Place, button: MouseButton, count: Int)
    case type(String, ref: String?)
    case key(KeyCombo)
    case scroll(ref: String?, Direction, amount: Int)
}

/// What pebble thinks of an action. The stricter side wins.
struct Opinion: Equatable {
    var level = Level.routine
    var reason: String?
    /// The action runs without a yes only because `check` called it `auto`.
    var needsAuto = false

    init(level: Level = .routine, reason: String? = nil) {
        self.level = level
        self.reason = reason
    }

    /// From the params of an action. Without a level it says nothing.
    init(_ params: JSONValue) throws {
        reason = params["reason"]?.string
        switch params["auto"] {
        case nil, .null?: break
        case .bool(let auto)?: needsAuto = auto
        default: throw DeviceError(.failed, "auto is true or false.")
        }
        guard let given = params["level"], given != .null else { return }
        guard let level = given.string.flatMap(Level.init(rawValue:)) else {
            throw DeviceError(.failed, "level is routine or sensitive.")
        }
        self.level = level
    }
}

indirect enum Command: Equatable {
    case listApps
    case open(app: String, screenshot: Bool)
    case observe(app: String, screenshot: Bool)
    /// `screenshot`: whether to answer with a picture; nil is as in the last look.
    case act(Act, capture: String, screenshot: Bool?)
    /// Asks how an action would be judged, and does nothing. `level` and
    /// `reason` are what pebble thinks of it.
    case check(Command, level: Level, reason: String?)
    case end

    init(_ action: Action, _ json: JSONValue) throws {
        let params: Params
        do {
            params = try JSONDecoder().decode(Params.self, from: JSONEncoder().encode(json))
        } catch {
            throw DeviceError(.failed, "The parameters of \(action.rawValue) are not valid.")
        }
        switch action {
        case .listApps: self = .listApps
        case .end: self = .end
        case .check:
            guard let action = json["action"]?.string.flatMap(Action.init(rawValue:)), action.acts,
                let level = json["level"]?.string.flatMap(Level.init(rawValue:))
            else { throw DeviceError(.failed, "check needs an action that acts, and a level.") }
            self = .check(
                try Command(action, json["params"] ?? .object([:])), level: level, reason: json["reason"]?.string)
        case .open: self = .open(app: try need(params.app, "app"), screenshot: params.screenshot ?? false)
        case .observe:
            self = .observe(app: try need(params.app, "app"), screenshot: params.screenshot ?? false)
        case .click:
            let place: Place
            switch (params.ref, params.x, params.y) {
            case (let ref?, nil, nil): place = .ref(ref)
            case (nil, let x?, let y?): place = .point(x: x, y: y)
            default: throw DeviceError(.failed, "Give either ref, or x and y.")
            }
            guard let button = MouseButton(rawValue: params.button ?? "left") else {
                throw DeviceError(.failed, "button is left or right.")
            }
            let count = params.count ?? 1
            guard (1...3).contains(count) else { throw DeviceError(.failed, "count is 1 to 3.") }
            self = .act(
                .click(place, button: button, count: count),
                capture: try need(params.captureID, "capture_id"),
                screenshot: params.screenshot)
        case .type:
            let text = try need(params.text, "text")
            guard !TextChunks.holdsKeys(text) else {
                throw DeviceError(.failed, "The text holds control characters. Use key for keys.")
            }
            self = .act(
                .type(text, ref: params.ref),
                capture: try need(params.captureID, "capture_id"),
                screenshot: params.screenshot)
        case .key:
            self = .act(
                .key(try KeyCombo(try need(params.keys, "keys"))),
                capture: try need(params.captureID, "capture_id"),
                screenshot: params.screenshot)
        case .scroll:
            guard let direction = Direction(rawValue: try need(params.direction, "direction")) else {
                throw DeviceError(.failed, "direction is up, down, left or right.")
            }
            let amount = params.amount ?? 3
            guard (1...50).contains(amount) else { throw DeviceError(.failed, "amount is 1 to 50.") }
            self = .act(
                .scroll(ref: params.ref, direction, amount: amount),
                capture: try need(params.captureID, "capture_id"),
                screenshot: params.screenshot)
        default: throw DeviceError(.unsupported, "A Mac does not do \(action.rawValue).")
        }
    }
}

private struct Params: Decodable {
    var app, captureID, ref, button, text, keys, direction: String?
    var screenshot: Bool?
    var x, y: Double?
    var count, amount: Int?

    enum CodingKeys: String, CodingKey {
        case app, ref, button, text, keys, direction, screenshot, x, y, count, amount
        case captureID = "capture_id"
    }
}

private func need(_ value: String?, _ name: String) throws -> String {
    guard let value, !value.isEmpty else { throw DeviceError(.failed, "\(name) is missing.") }
    return value
}
