import Foundation
import Testing

@testable import PebbleControl

@Test func appsOfMacOSAreSignedByApple() {
    #expect(AppSigner.of(URL(filePath: "/System/Applications/Calculator.app")) == "apple")
}

@Test func unsignedOrMissingHasNoSigner() throws {
    #expect(AppSigner.of(URL(filePath: "/nowhere/Nothing.app")) == nil)
    let file = FileManager.default.temporaryDirectory.appending(path: "unsigned-\(UUID().uuidString)")
    try Data("#!/bin/sh\n".utf8).write(to: file)
    defer { try? FileManager.default.removeItem(at: file) }
    #expect(AppSigner.of(file) == nil)
}

@Test func aRunningProcess() throws {
    let process = Process()
    process.executableURL = URL(filePath: "/bin/cat")
    process.standardInput = Pipe()
    process.standardOutput = Pipe()
    try process.run()
    defer { process.terminate() }
    #expect(AppSigner.of(process: process.processIdentifier) == "apple")
    #expect(AppSigner.of(process: -1) == nil)
}

/// An app signed on this Mac only is known by its hash, running or not.
@Test func theFileAndTheProcessSayTheSame() throws {
    let copy = FileManager.default.temporaryDirectory.appending(path: "copy-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: copy) }
    // One kind of processor: each has a hash of its own.
    for command in [
        ["/usr/bin/lipo", "/bin/cat", "-thin", "arm64e", "-output", copy.path],
        ["/usr/bin/codesign", "--force", "--sign", "-", copy.path],
    ] {
        let tool = Process()
        tool.executableURL = URL(filePath: command[0])
        tool.arguments = Array(command.dropFirst())
        tool.standardError = Pipe()
        try tool.run()
        tool.waitUntilExit()
        try #require(tool.terminationStatus == 0)
    }
    let signer = try #require(AppSigner.of(copy))
    #expect(signer.hasPrefix("hash:"))
    let process = Process()
    process.executableURL = copy
    process.standardInput = Pipe()
    process.standardOutput = Pipe()
    try process.run()
    defer { process.terminate() }
    #expect(AppSigner.of(process: process.processIdentifier) == signer)
}

@Test func theCertificateHasToConfirmTheTeam() {
    let developer = "certificate leaf[subject.OU] = \"ABC123\""
    let appStore = "certificate leaf[field.1.2.840.113635.100.6.1.9]"
    #expect(AppSigner.confirms("ABC123") { $0 == "anchor apple generic and " + developer })
    #expect(AppSigner.confirms("ABC123") { $0 == "anchor apple generic and " + appStore })
    // Another developer's certificate, or none.
    #expect(!AppSigner.confirms("ABC123") { $0.contains("OTHER1") })
    #expect(!AppSigner.confirms("", holds: { _ in true }))
    #expect(!AppSigner.confirms("A\" or anchor apple", holds: { _ in true }))
}
