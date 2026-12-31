import Foundation
import PebbleProtocol

/// For what pebble may send with more, fewer or other fields than we know: a
/// field that is missing or different is nil, and the rest counts.
extension JSONValue {
    init?(_ data: Data) {
        guard let value = try? JSONDecoder().decode(JSONValue.self, from: data) else { return nil }
        self = value
    }

    var double: Double? {
        switch self {
        case .double(let number): number
        case .int(let number): Double(number)
        default: nil
        }
    }
    var array: [JSONValue]? { if case .array(let list) = self { list } else { nil } }

    /// The text of a message, which can also be a list of parts.
    var words: String? {
        string ?? array.map { $0.compactMap { $0["text"]?.string }.joined(separator: "\n") }
    }
}
