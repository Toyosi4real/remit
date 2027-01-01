import Foundation
import Testing
@testable import RemitCore

/// Few enough rounds that a test can hash a password without a wait. The real number has a test of its own.
let quickHasher = PasswordHasher(testingRounds: 2)

@Suite struct PasswordTests {
    private func hex(_ password: String, _ salt: String, _ rounds: Int) throws -> String {
        try PasswordHasher.derive(password, salt: Data(salt.utf8), rounds: rounds, length: 64).withUnsafeBytes { $0.map { String(format: "%02x", $0) }.joined() }
    }

    /// The PBKDF2-HMAC-SHA256 vectors published in RFC 7914, section 11.
    @Test func theHashIsTheStandardOne() throws {
        #expect(try hex("passwd", "salt", 1) == "55ac046e56e3089fec1691c22544b605f94185216dde0465e68b9d57c20dacbc49ca9cccf179b645991664b39d77ef317c71b845b1e30bd509112041d3a19783")
        #expect(try hex("Password", "NaCl", 80_000) == "4ddcd8f60b98be21830cee5ef22701f9641a4418d04c0414aeff08876b34ab56a1d425a1225833549adb841b51c9b3176a272bdebba1d078478f62b397f33c8d")
    }

    @Test func aStoredPasswordIsSaltedAndSaysHowItWasMade() throws {
        let hasher = PasswordHasher()
        let stored = try hasher.hash("correct horse")
        #expect(stored.hasPrefix("pbkdf2-sha256$600000$") && !stored.contains("correct horse"))
        #expect(hasher.matches("correct horse", stored: stored) && !hasher.matches("correct horsf", stored: stored))
        #expect(try quickHasher.hash("correct horse") != quickHasher.hash("correct horse"))
        // Made with other settings, it still works, and is known to be out of date.
        let old = try quickHasher.hash("correct horse")
        #expect(hasher.matches("correct horse", stored: old) && hasher.isOutdated(old) && !hasher.isOutdated(stored))
        for bad in ["", "plain", "pbkdf2-sha256$0$$", "md5$1$AAAA$AAAA", "pbkdf2-sha256$2$AAAA$AAAA"] { #expect(!quickHasher.matches("", stored: bad)) }
        let composed = try quickHasher.hash("caf\u{e9} at noon")
        // é typed as one character or as e and an accent is the same password.
        #expect(quickHasher.matches("cafe\u{301} at noon", stored: composed))
    }

    @Test func checkingAgainstNothingTakesAsLongAsAgainstAPassword() throws {
        // The same hashing is done with nothing stored as with something, at the full number of rounds.
        let hasher = PasswordHasher(), stored = try hasher.hash("correct horse")
        let time = { (stored: String?) -> Double in
            let start = DispatchTime.now().uptimeNanoseconds
            #expect(!hasher.matches("wrong password", stored: stored))
            return Double(DispatchTime.now().uptimeNanoseconds - start)
        }
        let known = (0..<3).map { _ in time(stored) }.min()!, unknown = (0..<3).map { _ in time(nil) }.min()!
        #expect(unknown > known / 3 && known > unknown / 3)
    }
}
