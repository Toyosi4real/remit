import Crypto
import CryptoExtras
import Foundation

/// Turns passwords into what is stored in their place, and checks them against it.
///
/// PBKDF2-HMAC-SHA256 with a salt of its own for each password. The result reads `pbkdf2-sha256$600000$salt$hash`: the
/// number of rounds travels with it, so it can be raised later and older passwords still work until their next sign-in.
public struct PasswordHasher: Sendable {
    public static let rounds = 600_000
    /// Letters, digits and everything else a person can see, counted as they would count them. No rule about which.
    public static let minimumLength = 10
    static let maximumLength = 1000

    let rounds: Int
    /// Each one keeps a processor busy for a noticeable moment. Past this many at once the others wait their turn, so a
    /// crowd of sign-ins cannot starve the rest of the server.
    private final class Turnstile: @unchecked Sendable { let places = DispatchSemaphore(value: 4) }
    private static let turnstile = Turnstile()

    public init() { rounds = PasswordHasher.rounds }
    /// Fewer rounds than any real password should have, for tests that are about something else.
    init(testingRounds: Int) { rounds = testingRounds }

    static func derive(_ password: String, salt: Data, rounds: Int, length: Int = 32) throws -> SymmetricKey {
        // The same letter can be typed as one character or as two, depending on the keyboard.
        let bytes = Data(password.precomposedStringWithCanonicalMapping.utf8)
        turnstile.places.wait()
        defer { turnstile.places.signal() }
        return try KDF.Insecure.PBKDF2.deriveKey(from: bytes, salt: salt, using: .sha256, outputByteCount: length, unsafeUncheckedRounds: rounds)
    }

    func hash(_ password: String) throws -> String {
        let salt = Data(Secret.bytes(16))
        let key = try PasswordHasher.derive(password, salt: salt, rounds: rounds)
        return "pbkdf2-sha256$\(rounds)$\(salt.base64EncodedString())$\(key.withUnsafeBytes { Data($0) }.base64EncodedString())"
    }

    private static func parts(_ stored: String) -> (rounds: Int, salt: Data, key: Data)? {
        let p = stored.split(separator: "$").map(String.init)
        guard p.count == 4, p[0] == "pbkdf2-sha256", let rounds = Int(p[1]), rounds > 0,
              let salt = Data(base64Encoded: p[2]), let key = Data(base64Encoded: p[3]), key.count == 32 else { return nil }
        return (rounds, salt, key)
    }

    /// Whether this is the password. With nothing stored the answer is no, after the same work as for a real one, so the time
    /// taken does not tell a stranger which emails have accounts.
    func matches(_ password: String, stored: String?) -> Bool {
        let known = stored.flatMap(PasswordHasher.parts)
        let against = known ?? (rounds, Data(count: 16), Data(count: 32))
        guard let key = try? PasswordHasher.derive(password, salt: against.salt, rounds: against.rounds) else { return false }
        // Comparing two SymmetricKeys takes the same time wherever they differ.
        return (key == SymmetricKey(data: against.key)) && known != nil
    }

    /// Whether a stored password was made with fewer rounds than this build uses.
    func isOutdated(_ stored: String) -> Bool { (PasswordHasher.parts(stored)?.rounds ?? 0) < rounds }
}

/// Random values nobody can guess, and the fingerprints kept of them.
enum Secret {
    static func bytes(_ count: Int) -> [UInt8] {
        var rng = SystemRandomNumberGenerator()           // the operating system's own source on both macOS and Linux
        return (0..<count).map { _ in UInt8.random(in: .min ... .max, using: &rng) }
    }

    static func hex(_ count: Int) -> String { hex(bytes(count)) }
    private static func hex(_ bytes: some Sequence<UInt8>) -> String { bytes.map { String(format: "%02x", $0) }.joined() }

    /// What is stored of a session's token. Whoever reads the database cannot turn it back into a cookie.
    static func fingerprint(_ token: String) -> String { hex(SHA256.hash(data: Data(token.utf8))) }
}
