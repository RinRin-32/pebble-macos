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
