import Foundation
import PebbleProtocol

/// A file that pebble holds for the next message. Unsent, it is gone after an hour.
public struct Attachment: Identifiable, Equatable, Sendable {
    public let id: String
    public let file: Chat.File
    public let size: Int

    /// What pebble takes, in bytes. It looks into the file, the name does not count.
    public static let largestPicture = 4 << 20
    public static let largestText = 512 << 10
    public static let largestSound = 25 << 20
    public static let largestPDF = 32 << 20

    init?(_ data: JSONValue) {
        guard let id = data["attachment_id"]?.string, !id.isEmpty else { return nil }
        self.id = id
        file = Chat.File(data)
        size = data["size_bytes"]?.int ?? 0
    }
}

extension Chat {
    /// A file of a message, as the chat shows it.
    public struct File: Equatable, Sendable {
        /// `image`, `pdf`, `audio`, `video` or `text`.
        public let kind: String
        public let name: String

        init(_ data: JSONValue) {
            kind = data["kind"]?.string ?? ""
            name = data["filename"]?.string ?? ""
        }
    }
}

/// One file in the form that web pages send.
struct FileForm {
    let boundary = "pebble-\(UUID().uuidString)"
    let body: Data

    init(name: String, type: String, data: Data) {
        // Nothing from outside may end the line or the quotes.
        func plain(_ text: String) -> String {
            var result = String.UnicodeScalarView()
            for one in text.unicodeScalars {
                let isBad = one.properties.generalCategory == .control || one == "\"" || one == "\\"
                result.append(isBad ? "_" : one)
            }
            return String(result)
        }
        let head = """
            --\(boundary)\r
            Content-Disposition: form-data; name="file"; filename="\(plain(name))"\r
            Content-Type: \(plain(type))\r
            \r

            """
        body = Data(head.utf8) + data + Data("\r\n--\(boundary)--\r\n".utf8)
    }
}
