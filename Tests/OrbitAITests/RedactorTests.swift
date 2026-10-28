import XCTest
@testable import OrbitAI

final class RedactorTests: XCTestCase {
    func testStripsCredentials() {
        let secrets = [
            "sk-ant-api03-" + String(repeating: "a1B2", count: 12),
            "sk-proj-" + String(repeating: "Zx9_", count: 8),
            "ghp_" + String(repeating: "A1b2C3d4", count: 5),
            "github_pat_" + String(repeating: "11AB", count: 10),
            "xoxb-1234567890-abcdefghij",
            "AKIAIOSFODNN7EXAMPLE",
            "AIzaSyD" + String(repeating: "x", count: 32),
            "eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.dozjgNryP4J3jVmNHl0w5N_XgL0n3I9PlFUP0THsR8U",
            "4111 1111 1111 1111",
            String(repeating: "deadbeef", count: 5),
        ]
        for s in secrets {
            let out = Redactor.scrub("hey here it is: \(s) thanks")
            XCTAssertFalse(out.contains(s), "leaked \(s)")
            XCTAssertTrue(out.contains("[redacted]"))
        }
    }

    func testStripsLabeledSecretsAndCodes() {
        XCTAssertFalse(Redactor.scrub("password: hunter2!!").contains("hunter2"))
        XCTAssertFalse(Redactor.scrub("api key = abc123xyz").contains("abc123xyz"))
        XCTAssertFalse(Redactor.scrub("Your verification code is 482913").contains("482913"))
        XCTAssertFalse(Redactor.scrub("-----BEGIN OPENSSH PRIVATE KEY-----\nAAAA\n-----END OPENSSH PRIVATE KEY-----").contains("AAAA"))
    }

    func testKeepsOrdinaryText() {
        let s = "Dentist on Thursday at 3pm, bring insurance card. Rent due Nov 1."
        XCTAssertEqual(Redactor.scrub(s), s)
    }

    func testScrubsWholeItem() {
        let item = InboxItem(id: "1", source: "Messages", from: "a", title: "token: abc.def",
                             body: "use ghp_" + String(repeating: "Q", count: 30), date: Date(), explicitRequest: false)
        let out = Redactor.scrub(item)
        XCTAssertFalse(out.title.contains("abc.def"))
        XCTAssertFalse(out.body.contains("ghp_"))
    }

    /// The AI module must not be able to see the vault. This is enforced by the target graph
    /// (OrbitAI has no dependencies); this test documents it by checking the module's sources.
    func testModuleHasNoVaultReferences() throws {
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Sources/OrbitAI")
        let files = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        for f in files where f.pathExtension == "swift" {
            let src = try String(contentsOf: f, encoding: .utf8)
            for banned in ["VaultCore", "VaultModel", "VaultEntry", "vault.bin", "vault.sekey", "vault.pqkey", "SecureEnclave", "Keychain", "SecItem"] {
                XCTAssertFalse(src.contains(banned), "\(f.lastPathComponent) mentions \(banned)")
            }
        }
    }
}
