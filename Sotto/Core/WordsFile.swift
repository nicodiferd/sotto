import CommonCrypto
import CryptoKit
import Foundation
import Security

/// What Sotto learned about words, as one locked file for another Mac: the
/// Directory with its misheard spellings, snippets, styles per app, switches
/// and shortcuts. `WordsMove` fills it and brings it in.
///
/// What is not in it, and has no field to be in: dictations, meetings, notes,
/// voices, remarks on people, About me, and anything that came from a mail.
struct WordsFile: Codable, Equatable {
    struct Word: Codable, Equatable {
        var text: String
        var misheard: [String] = []
        var kind: VocabularyTerm.Kind = .term
        var source: VocabularyTerm.Source = .manual
        var pack = ""
        var isOn = true
        var fixCase = false
        var pinned = false
        /// How much it is used, one number, so that the same words are listened for first.
        var weight = 0.0
        /// Sotto stopped listening for it: the owner took it back too often.
        var stopped = false
    }
    struct Phrase: Codable, Equatable {
        var phrase: String
        var text: String
    }

    var version = 1
    var words: [Word] = []
    var snippets: [Phrase] = []
    var styles = AppChoices()
    /// By the name of the setting, as it is stored.
    var settings: [String: Data] = [:]
    /// By the name of the shortcut. An empty list is a shortcut without keys.
    var shortcuts: [String: [Int]] = [:]

    var isEmpty: Bool {
        words.isEmpty && snippets.isEmpty && styles.groups.isEmpty && styles.apps.isEmpty && settings.isEmpty && shortcuts.isEmpty
    }
}

enum WordsFileError: LocalizedError {
    case notOurs, newer, wrongPassphrase, tooShort, noRandom

    var errorDescription: String? {
        switch self {
        case .notOurs: return "This is not a file with words from Sotto."
        case .newer: return "This file is from a newer Sotto. Update this one first."
        case .wrongPassphrase: return "This passphrase does not open the file."
        case .tooShort: return "Use at least \(WordsFile.shortestPassphrase) characters."
        case .noRandom: return "The file could not be locked."
        }
    }
}

extension WordsFile {
    static let ending = "sottowords"
    static let shortestPassphrase = 10
    /// How often the passphrase is hashed (PBKDF2, SHA-256): about a fifth of a second, for whoever guesses too.
    static let rounds = 600_000
    /// Nobody has a Directory this large. A file from elsewhere must not fill the memory.
    static let largest = 20_000_000

    /// Around the locked part: what is needed to open it, and nothing about what is in it.
    private struct Envelope: Codable {
        var sottoWords = 1
        var salt: Data
        var rounds: Int
        var box: Data
        var context: String { "sotto-words:\(sottoWords):\(rounds):" + salt.base64EncodedString() }
    }

    /// Slow on purpose: call it away from the main thread.
    func locked(with passphrase: String, rounds: Int = WordsFile.rounds) throws -> Data {
        guard passphrase.count >= Self.shortestPassphrase else { throw WordsFileError.tooShort }
        var salt = Data(count: 16)
        guard salt.withUnsafeMutableBytes({ SecRandomCopyBytes(kSecRandomDefault, 16, $0.baseAddress!) }) == errSecSuccess else { throw WordsFileError.noRandom }
        var envelope = Envelope(salt: salt, rounds: rounds, box: Data())
        let plain = try JSONEncoder().encode(self)
        envelope.box = try Vault(key: try Self.key(passphrase, salt, rounds)).seal(plain, context: envelope.context)
        return try JSONEncoder().encode(envelope)
    }

    static func unlocked(_ data: Data, with passphrase: String) throws -> WordsFile {
        guard data.count <= largest, let envelope = try? JSONDecoder().decode(Envelope.self, from: data) else { throw WordsFileError.notOurs }
        guard envelope.sottoWords == 1 else { throw WordsFileError.newer }
        guard envelope.salt.count == 16, (1...10_000_000).contains(envelope.rounds) else { throw WordsFileError.notOurs }
        guard let plain = try? Vault(key: try key(passphrase, envelope.salt, envelope.rounds)).open(envelope.box, context: envelope.context) else {
            throw WordsFileError.wrongPassphrase
        }
        guard let file = try? JSONDecoder().decode(WordsFile.self, from: plain) else { throw WordsFileError.newer }
        return file
    }

    private static func key(_ passphrase: String, _ salt: Data, _ rounds: Int) throws -> SymmetricKey {
        // The same letters typed on another keyboard are the same passphrase.
        let typed = Array(passphrase.precomposedStringWithCanonicalMapping.utf8)
        var key = [UInt8](repeating: 0, count: 32)
        let status = typed.withUnsafeBytes { typed in
            salt.withUnsafeBytes { salt in
                CCKeyDerivationPBKDF(
                    CCPBKDFAlgorithm(kCCPBKDF2), typed.bindMemory(to: CChar.self).baseAddress, typed.count, salt.bindMemory(to: UInt8.self).baseAddress, salt.count,
                    CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), UInt32(rounds), &key, key.count)
            }
        }
        guard status == kCCSuccess else { throw WordsFileError.noRandom }
        return SymmetricKey(data: key)
    }
}
