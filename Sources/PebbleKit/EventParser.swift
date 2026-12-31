import Foundation

/// One event of a stream, as pebble sent it.
public struct ServerEvent: Equatable, Sendable {
    /// Counts up. Only events that can be asked for again have one.
    public let id: Int?
    /// Empty for pebble's own events, which say in `data` what they are.
    let name: String
    public let data: Data
}

/// Turns the bytes of an event stream (`text/event-stream`) into events.
struct EventParser {
    struct TooLong: Error {}
    /// The largest thing in a stream is a tool's result with its output.
    let limit: Int

    init(limit: Int = 32 << 20) { self.limit = limit }

    private var line: [UInt8] = []
    private var afterReturn = false
    private var id: Int?
    private var name = ""
    private var data: [UInt8] = []
    private var hasData = false
    /// Something complete has come, if only a sign of life.
    private(set) var isAlive = false

    /// An event, if this byte completes one.
    mutating func take(_ byte: UInt8) throws -> ServerEvent? {
        defer { afterReturn = byte == 13 }
        switch byte {
        // The second half of "\r\n".
        case 10 where afterReturn: return nil
        case 10, 13:
            defer { line.removeAll(keepingCapacity: true) }
            return line.isEmpty ? finish() : read()
        default:
            line.append(byte)
            if line.count + data.count > limit { throw TooLong() }
            return nil
        }
    }

    private mutating func read() -> ServerEvent? {
        let colon = line.firstIndex(of: 58) ?? line.endIndex
        var value = line[colon...].dropFirst()
        if value.first == 32 { value = value.dropFirst() }
        switch String(decoding: line[..<colon], as: UTF8.self) {
        case "data":
            if hasData { data.append(10) }
            data += value
            hasData = true
        case "event": name = String(decoding: value, as: UTF8.self)
        case "id": id = Int(String(decoding: value, as: UTF8.self))
        // Comments keep the connection alive. `retry` is not used: we have our own times.
        default: break
        }
        return nil
    }

    private mutating func finish() -> ServerEvent? {
        isAlive = true
        defer { (id, name, data, hasData) = (nil, "", [], false) }
        return hasData ? ServerEvent(id: id, name: name, data: Data(data)) : nil
    }
}
