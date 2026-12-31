import PebbleProtocol

extension JSONValue: ExpressibleByUnicodeScalarLiteral {}
extension JSONValue: ExpressibleByExtendedGraphemeClusterLiteral {}
extension JSONValue: ExpressibleByStringLiteral {
    public init(stringLiteral value: String) { self = .string(value) }
}
extension JSONValue: ExpressibleByDictionaryLiteral {
    public init(dictionaryLiteral elements: (String, JSONValue)...) {
        self = .object(Dictionary(elements) { $1 })
    }
}

/// Reads params strictly: a field of the wrong type is an error, not a missing one.
struct Params {
    let json: JSONValue
    init(_ json: JSONValue) { self.json = json }

    var names: Set<String> {
        if case .object(let fields) = json { Set(fields.keys) } else { [] }
    }

    func value<T>(_ key: String, _ read: (JSONValue) -> T?) throws -> T? {
        guard let value = json[key], value != .null else { return nil }
        guard let result = read(value) else { throw bad("\(key) is not valid.") }
        return result
    }

    func number(_ key: String) throws -> Double? {
        try value(key) {
            switch $0 {
            case .int(let v): Double(v)
            case .double(let v): v
            default: nil
            }
        }
    }
    func string(_ key: String) throws -> String? { try value(key, \.string) }
    func bool(_ key: String) throws -> Bool? { try value(key, \.bool) }
    func int(_ key: String) throws -> Int? { try value(key, \.int) }
    func when(_ key: String) throws -> When? { try value(key) { $0.string.flatMap { When($0) } } }

    func need(_ key: String) throws -> String {
        guard let text = try string(key), !text.isEmpty else { throw bad("\(key) is missing.") }
        return text
    }

    func needWhen(_ key: String) throws -> When {
        guard let when = try when(key) else { throw bad("\(key) is missing.") }
        return when
    }
}

/// For params that make no sense. The message is for the model.
func bad(_ message: String) -> DeviceError { DeviceError(.failed, message) }
