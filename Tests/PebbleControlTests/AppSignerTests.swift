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
