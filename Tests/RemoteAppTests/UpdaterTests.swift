//
//  UpdaterTests.swift
//  Remote Control
//
//  Copyright © 2026 Advandz Technologies, LLC.
//

import XCTest
import CryptoKit
@testable import RemoteApp

final class UpdaterTests: XCTestCase {
    private func hash(_ url: URL) -> String {
        SHA256.hash(data: (try? Data(contentsOf: url)) ?? Data()).map { String(format: "%02x", $0) }.joined()
    }

    /// A good signature passes; a changed file, version, key or garbage fails.
    func testUpdateSignature() throws {
        let key = Curve25519.Signing.PrivateKey()
        let pub = key.publicKey.rawRepresentation.base64EncodedString()
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("sigtest-\(UUID().uuidString).dmg")
        try Data("pretend disk image".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let sig = try key.signature(for: UpdateSigning.message(version: "1.2.0", sha256: hash(file))).base64EncodedString()

        XCTAssertTrue(UpdateSigning.verify(file: file, version: "1.2.0", signature: sig + "\n", publicKey: pub))
        XCTAssertFalse(UpdateSigning.verify(file: file, version: "1.2.1", signature: sig, publicKey: pub))
        let other = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation.base64EncodedString()
        XCTAssertFalse(UpdateSigning.verify(file: file, version: "1.2.0", signature: sig, publicKey: other))
        XCTAssertFalse(UpdateSigning.verify(file: file, version: "1.2.0", signature: "", publicKey: pub))
        XCTAssertFalse(UpdateSigning.verify(file: file, version: "1.2.0", signature: "not base64!!", publicKey: pub))
        // A signature made with the app's real key can't be forged here, so the built-in key rejects ours.
        XCTAssertFalse(UpdateSigning.verify(file: file, version: "1.2.0", signature: sig))
        try Data("tampered disk image".utf8).write(to: file)
        XCTAssertFalse(UpdateSigning.verify(file: file, version: "1.2.0", signature: sig, publicKey: pub))
    }

    func testBuiltInPublicKeyIsValid() {
        let data = Data(base64Encoded: UpdateSigning.publicKey)
        XCTAssertNotNil(data.flatMap { try? Curve25519.Signing.PublicKey(rawRepresentation: $0) })
    }

    func testVersions() {
        XCTAssertEqual(AppVersion("v1.0"), AppVersion("1.0.0"))
        XCTAssertLessThan(AppVersion("1.0")!, AppVersion("1.0.1")!)
        XCTAssertLessThan(AppVersion("1.9.9")!, AppVersion("1.10")!)
        XCTAssertNil(AppVersion("1.2.0-beta"))
        XCTAssertNil(AppVersion("latest"))
        XCTAssertEqual(AppVersion.newest(in: ["v1.0", "v1.2.0-beta", "v1.1.3", "nightly"])?.tag, "v1.1.3")
    }

    func testOnlyGitHubDownloadsAreTrusted() {
        XCTAssertTrue(Updater.isTrusted(URL(string: "https://github.com/advandz/remote-control-app/releases/download/v1.1/x.dmg")!))
        XCTAssertTrue(Updater.isTrusted(URL(string: "https://objects.githubusercontent.com/x.dmg")!))
        XCTAssertFalse(Updater.isTrusted(URL(string: "http://github.com/x.dmg")!))
        XCTAssertFalse(Updater.isTrusted(URL(string: "https://github.com.evil.example/x.dmg")!))
        XCTAssertFalse(Updater.isTrusted(URL(string: "http://localhost:8000/x.dmg")!))
        XCTAssertTrue(Updater.isTrusted(URL(string: "http://localhost:8000/x.dmg")!, testing: true))
    }
}
