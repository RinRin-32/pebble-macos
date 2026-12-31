import Foundation

/// Sends a request. The tests have one without a network.
public protocol Transport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
    /// The body comes in pieces, as pebble sends them. The next one is only read
    /// when it is asked for.
    func open(_ request: URLRequest) async throws -> (AsyncThrowingStream<Data, any Error>, HTTPURLResponse)
}

/// The real one. It goes to the address of the request or nowhere: a redirect is
/// an answer like any other. It keeps no cookies, no cache and no passwords.
public final class WebTransport: NSObject, Transport, URLSessionTaskDelegate {
    /// A line that is longer comes in several pieces, so whoever reads can stop
    /// one that never ends.
    static let longestPiece = 64 << 10
    private let session: URLSession

    public override init() {
        let settings = URLSessionConfiguration.ephemeral
        settings.httpCookieStorage = nil
        settings.httpShouldSetCookies = false
        settings.httpCookieAcceptPolicy = .never
        settings.urlCache = nil
        settings.urlCredentialStorage = nil
        settings.timeoutIntervalForRequest = 30
        session = URLSession(configuration: settings)
    }

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request, delegate: self)
        guard let response = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, response)
    }

    public func open(_ request: URLRequest) async throws -> (AsyncThrowingStream<Data, any Error>, HTTPURLResponse) {
        let (bytes, response) = try await session.bytes(for: request, delegate: self)
        guard let response = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        let body = Body(bytes)
        let pieces = AsyncThrowingStream<Data, any Error>(unfolding: { try await body.next() })
        return (pieces, response)
    }

    public func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? { nil }
}

/// Reads an answer for one reader. The connection closes when this is let go.
private final class Body: @unchecked Sendable {
    // Only one asks at a time, so nothing else guards it.
    private var iterator: URLSession.AsyncBytes.Iterator

    init(_ bytes: URLSession.AsyncBytes) { iterator = bytes.makeAsyncIterator() }

    func next() async throws -> Data? {
        var piece = Data()
        while let byte = try await iterator.next() {
            piece.append(byte)
            if byte == 10 || byte == 13 || piece.count == WebTransport.longestPiece { return piece }
        }
        return piece.isEmpty ? nil : piece
    }
}
