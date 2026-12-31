import Foundation
import PebbleProtocol
import Testing

@testable import PebbleApp

@MainActor
struct DeviceConnectionTests {
    let preferences = freshPreferences()
    let control = FakeControl()

    func make(pingEvery: Duration = .seconds(30)) -> (ComputerUse, DeviceConnection) {
        let computer = ComputerUse(preferences: preferences, authenticator: FakeTouch(), signer: { _ in nil })
        computer.start { [control] _, _ in control }
        computer.setOn(true)
        let connection = DeviceConnection(
            computer: computer, deviceID: "d", name: "Test Mac", appVersion: "0",
            status: status(true), pingEvery: pingEvery)
        return (computer, connection)
    }

    func status(_ on: Bool) -> DeviceStatus {
        DeviceStatus(
            enabled: on, capabilities: on ? ["computer"] : [], permissions: ["screen": false, "accessibility": false])
    }

    @Test func helloRequestAndStatus() async throws {
        let pebble = try await FakePebble()
        let (computer, connection) = make()
        connection.update(address: pebble.address, cookie: "secret")
        #expect(await eventually { connection.state == .connected })
        let headers = pebble.state.withLock { $0.headers.first ?? [:] }
        #expect(headers["cookie"] == "turnstone_auth_console=secret")
        #expect(headers["origin"] == nil)
        #expect(pebble.received.first?["type"] == .string("hello"))

        pebble.send(#"{"type":"request","id":"r","session":{"id":"c","title":"T"},"action":"list_apps"}"#)
        pebble.send(#"{"type":"request","id":"x","session":{"id":"c","title":"T"},"action":"explode"}"#)
        #expect(await eventually { pebble.received("result").count == 2 })
        let results = pebble.received("result")
        #expect(results.first { $0["id"] == .string("r") }?["ok"] == .bool(true))
        #expect(results.first { $0["id"] == .string("x") }?["error"]?["code"] == .string("unsupported"))

        computer.stop()
        connection.update(status: status(false))
        connection.update(status: status(false))
        #expect(await eventually { pebble.received("status").count == 1 })
        #expect(pebble.received("stopped") == [.object(["type": .string("stopped"), "session": .string("c")])])
        connection.update(address: nil, cookie: nil)
    }

    @Test func comesBackAfterALostConnection() async throws {
        let pebble = try await FakePebble()
        let (_, connection) = make()
        connection.update(address: pebble.address, cookie: "secret")
        #expect(await eventually { connection.state == .connected })
        pebble.drop()
        #expect(await eventually { pebble.connections == 2 && connection.state == .connected })
        connection.update(address: nil, cookie: nil)
        #expect(connection.state == .signedOut)
    }

    @Test func keepsTheConnectionWhenTheSameLoginIsRenewed() async throws {
        func token(_ user: String, _ n: Int) -> String {
            "h.\(Data(#"{"sub":"\#(user)","exp":\#(n)}"#.utf8).base64EncodedString().replacingOccurrences(of: "=", with: "")).s"
        }
        let pebble = try await FakePebble()
        let (_, connection) = make()
        connection.update(address: pebble.address, cookie: token("a", 1))
        #expect(await eventually { connection.state == .connected })
        connection.update(address: pebble.address, cookie: token("a", 2))
        #expect(connection.state == .connected)
        connection.update(address: pebble.address, cookie: token("b", 3))
        #expect(connection.state == .connecting)
        #expect(await eventually { pebble.connections == 2 && connection.state == .connected })
        connection.update(address: pebble.address, cookie: nil)
        #expect(connection.state == .signedOut)
    }

    @Test func anotherProtocolVersionIsLeftAlone() async throws {
        let pebble = try await FakePebble(welcome: #"{"type":"welcome","protocol":2}"#)
        let (_, connection) = make()
        connection.update(address: pebble.address, cookie: "secret")
        #expect(await eventually { connection.state.waitsForPerson })
    }

    @Test(arguments: [
        ("403 Forbidden", "Pebble did not accept the login."),
        ("404 Not Found", "This pebble does not support devices yet."),
    ])
    func saysWhyPebbleRefused(_ status: String, _ reason: String) async throws {
        let server = try await FixedAnswer(status)
        let (_, connection) = make()
        connection.update(address: server.address, cookie: "secret")
        #expect(await eventually { connection.state == .waiting(reason) })
        connection.update(address: nil, cookie: nil)
    }

    @Test func neverFollowsARedirectWithTheCookie() async throws {
        let other = try await FakePebble()
        let server = try await FixedAnswer(
            "307 Temporary Redirect", headers: "Location: \(other.address.deviceSocket.absoluteString)\r\n")
        let (_, connection) = make()
        connection.update(address: server.address, cookie: "secret")
        #expect(await eventually { if case .waiting = connection.state { true } else { false } })
        #expect(other.connections == 0)
        connection.update(address: nil, cookie: nil)
    }

    @Test func pingsKeepAGoodConnection() async throws {
        let pebble = try await FakePebble()
        let (_, connection) = make(pingEvery: .milliseconds(200))
        connection.update(address: pebble.address, cookie: "secret")
        #expect(await eventually { pebble.pings >= 4 })
        #expect(connection.state == .connected && pebble.connections == 1)
        connection.update(address: nil, cookie: nil)
    }

    @Test func aSilentConnectionIsReplaced() async throws {
        let pebble = try await FakePebble(answersPings: false)
        let (_, connection) = make(pingEvery: .milliseconds(200))
        connection.update(address: pebble.address, cookie: "secret")
        #expect(await eventually { pebble.connections >= 2 })
        connection.update(address: nil, cookie: nil)
    }

    @Test(arguments: [CloseCode.replaced, .disconnected, .tooManyDevices])
    func staysClosedUntilThePersonConnects(_ code: CloseCode) async throws {
        let pebble = try await FakePebble()
        let (_, connection) = make()
        connection.update(address: pebble.address, cookie: "secret")
        #expect(await eventually { connection.state == .connected })
        pebble.close(code)
        #expect(await eventually { connection.state.waitsForPerson })
        connection.wake()
        #expect(connection.state.waitsForPerson)
        connection.reconnect()
        #expect(await eventually { connection.state == .connected && pebble.connections == 2 })
        connection.update(address: nil, cookie: nil)
    }

    @Test func readsTheLoginAgainWhenItEnded() async throws {
        let pebble = try await FakePebble()
        let (_, connection) = make()
        connection.loginEnded = { connection.update(address: pebble.address, cookie: "fresh") }
        connection.update(address: pebble.address, cookie: "secret")
        #expect(await eventually { connection.state == .connected })
        pebble.close(.loginEnded)
        #expect(await eventually { pebble.connections == 2 && connection.state == .connected })
        #expect(pebble.state.withLock { $0.headers.last?["cookie"] } == "turnstone_auth_console=fresh")
        connection.update(address: nil, cookie: nil)
    }

    @Test func aTooLargeAnswerIsNotSent() async throws {
        let pebble = try await FakePebble()
        let (computer, connection) = make()
        connection.update(address: pebble.address, cookie: "secret")
        #expect(await eventually { connection.state == .connected })
        computer.send(.result(id: "r", .success(.string(String(repeating: "x", count: maxFrameBytes)))))
        #expect(await eventually { pebble.received("result").first?["error"]?["code"] == .string("failed") })
        connection.update(address: nil, cookie: nil)
    }
}
