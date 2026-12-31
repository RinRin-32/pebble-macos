/// Long text goes out in small pieces, so Stop works in the middle of it.
enum TextChunks {
    enum Piece: Equatable {
        case text(String)
        case returnKey
    }

    /// The most UTF-16 units one keyboard event can carry.
    static let limit = 20

    /// Characters that apps take as a key, not as text: return, delete and
    /// escape have one, and so have arrows and function keys (U+F700 on).
    /// Line breaks and tab are handled as what they are.
    static func holdsKeys(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            if ["\n", "\r", "\t"].contains(scalar) { return false }
            let kinds: Set<Unicode.GeneralCategory> = [.control, .lineSeparator, .paragraphSeparator]
            return kinds.contains(scalar.properties.generalCategory) || (0xF700...0xF8FF).contains(scalar.value)
        }
    }

    static func split(_ text: String) -> [String] {
        var chunks: [String] = []
        var chunk = ""
        for character in text {
            // One character longer than an event (some emoji) is cut between its scalars.
            let parts = character.utf16.count > limit ? character.unicodeScalars.map(String.init) : [String(character)]
            for part in parts {
                if chunk.utf16.count + part.utf16.count > limit, !chunk.isEmpty {
                    chunks.append(chunk)
                    chunk = ""
                }
                chunk += part
            }
        }
        if !chunk.isEmpty { chunks.append(chunk) }
        return chunks
    }

    /// As keystrokes: one character each, since some apps read only the first
    /// one of an event. A line break is a key of its own.
    static func keystrokes(_ text: String) -> [Piece] {
        text.flatMap { character -> [Piece] in
            switch character {
            case "\n", "\r", "\r\n": [.returnKey]
            default: split(String(character)).map(Piece.text)
            }
        }
    }
}
