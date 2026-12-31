import Foundation
import PebbleControl
import PebbleProtocol

// Try PebbleControl from a terminal: swift run pebble-try [bundle id] [pebble address]
// Only for Calculator and test apps; everything goes through the same rules
// as a request from pebble.
let testApps = ["com.apple.calculator", "io.github.rinrin32.pebble.testapp"]
let help = """
    apps | open | look | shot <file.jpg> | click <ref> | click <x> <y> | right <ref> | double <ref>
    type <text> | into <ref> <text> | key <keys> | scroll <direction> [ref] | stop [after ms] | allow
    check <ref> | check key <keys> | quit
    """

let app = CommandLine.arguments.dropFirst().first ?? testApps[0]
guard testApps.contains(app) else {
    print("Only for: \(testApps.joined(separator: ", "))")
    exit(2)
}
let chat = ChatSession(id: "try", title: "Trying it out")
let authorize: Authorize = { action, _ in
    print("TOUCH: \(action.summary) in \(action.app.name), \"\(action.window)\"", action.text ?? "", "[y/N] ")
    return readLine()?.lowercased() == "y"
}
let control = Controller(desktop: MacDesktop(), authorize: authorize) { app, chat in
    print("Allow \"\(chat.title)\" to use \(app.name)? [y/N] ", terminator: "")
    return readLine()?.lowercased() == "y" ? .once : .no
}
let origin = CommandLine.arguments.dropFirst(2).first
control.update(ControlSettings(enabled: true, pebbleOrigin: origin))
let now = MacDesktop().permissions
print("Screen Recording: \(now.screen), Accessibility: \(now.accessibility)\n\(help)")

var capture = ""
var number = 0

@MainActor func send(_ action: Action, _ params: [String: JSONValue] = [:]) async -> JSONValue? {
    var params = params
    if action.acts, action != .open { params["capture_id"] = .string(capture) }
    number += 1
    let start = ContinuousClock.now
    let request = DeviceRequest(
        id: String(number), session: chat, action: action, params: .object(params), deadline: start + .seconds(30))
    let result = await control.handle(request)
    print("(\((ContinuousClock.now - start).formatted(.units(allowed: [.milliseconds]))))")
    switch result {
    case .failure(let error):
        print("\(error.code.rawValue): \(error.message)")
        return nil
    case .success(let data):
        capture = data["capture_id"]?.string ?? capture
        return data
    }
}

func show(_ data: JSONValue?) {
    guard let data, case .array(let elements)? = data["elements"] else { return }
    print("\"\(data["window"]?.string ?? "")\" \(data["width"]?.int ?? 0)×\(data["height"]?.int ?? 0)")
    for element in elements {
        let place = ["x", "y", "w", "h"].map { String(element[$0]?.int ?? 0) }.joined(separator: ",")
        let value = element["value"]?.string.map { " = \($0)" } ?? ""
        print(
            "  \(element["ref"]?.string ?? "") \(element["role"]?.string ?? "") "
                + "\"\(element["name"]?.string ?? "")\"\(value) [\(place)]")
    }
}

while let line = readLine() {
    let words = line.split(separator: " ", maxSplits: 2).map(String.init)
    let rest = line.split(separator: " ", maxSplits: 1).dropFirst().first.map(String.init) ?? ""
    switch words.first {
    case "apps":
        guard case .array(let apps)? = await send(.listApps)?["apps"] else { continue }
        for app in apps { print("  \(app["bundle_id"]?.string ?? "") \(app["name"]?.string ?? "")") }
    case "open": show(await send(.open, ["app": .string(app)]))
    case "look": show(await send(.observe, ["app": .string(app)]))
    case "shot":
        let data = await send(.observe, ["app": .string(app), "screenshot": .bool(true)])
        if let jpeg = data?["screenshot"]?.string.flatMap({ Data(base64Encoded: $0) }) {
            try? jpeg.write(to: URL(fileURLWithPath: rest))
        }
        show(data)
    case "click" where words.count == 3:
        show(await send(.click, ["x": .double(Double(words[1]) ?? -1), "y": .double(Double(words[2]) ?? -1)]))
    case "click": show(await send(.click, ["ref": .string(rest)]))
    case "right": show(await send(.click, ["ref": .string(rest), "button": .string("right")]))
    case "double": show(await send(.click, ["ref": .string(rest), "count": .int(2)]))
    case "type": show(await send(.type, ["text": .string(rest)]))
    case "into" where words.count == 3:
        show(await send(.type, ["ref": .string(words[1]), "text": .string(words[2])]))
    case "key": show(await send(.key, ["keys": .string(rest)]))
    case "scroll" where words.count > 1:
        var params: [String: JSONValue] = ["direction": .string(words[1])]
        if words.count == 3 { params["ref"] = .string(words[2]) }
        show(await send(.scroll, params))
    case "stop":
        // With a time, Stop comes in the middle of the next action.
        let settings = ControlSettings(enabled: true, stoppedChats: [chat.id], pebbleOrigin: origin)
        DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(Int(rest) ?? 0)) { control.update(settings) }
    case "allow": control.update(ControlSettings(enabled: true, pebbleOrigin: origin))
    case "check":
        // The same words as for acting, for clicks and keys.
        let isKey = words.count > 2 && words[1] == "key"
        let params: JSONValue = .object([
            "capture_id": .string(capture), isKey ? "keys" : "ref": .string(words.last ?? ""),
        ])
        let data = await send(
            .check, ["action": .string(isKey ? "key" : "click"), "level": .string("routine"), "params": params])
        print(data?["level"]?.string ?? "", data?["label"]?.string ?? "", data?["auto"] == .bool(true) ? "(auto)" : "")
    case "quit": exit(0)
    default: print(help)
    }
}
