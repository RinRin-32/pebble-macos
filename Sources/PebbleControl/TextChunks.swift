/// Long text goes out in small pieces, so Stop works in the middle of it.
enum TextChunks {
    enum Piece: Equatable {
        case text(String)
        case returnKey, tabKey
    }

    /// The most UTF-16 units one keyboard event can carry.
    static let limit = 20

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
    /// one of an event. Line breaks and tabs are keys of their own.
    static func keystrokes(_ text: String) -> [Piece] {
        text.flatMap { character -> [Piece] in
            switch character {
            case "\n", "\r", "\r\n": [.returnKey]
            case "\t": [.tabKey]
            default: split(String(character)).map(Piece.text)
            }
        }
    }
}
