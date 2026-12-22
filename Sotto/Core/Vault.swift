import CryptoKit
import Foundation
import Security

enum VaultError: LocalizedError {
    case keychain(OSStatus)
    case invalidRecoveryKey
    case corrupt

    var errorDescription: String? {
        switch self {
        case .keychain(let status):
            let text = SecCopyErrorMessageString(status, nil) as String? ?? "code \(status)"
            return "Keychain error: \(text)"
        case .invalidRecoveryKey: return "That is not a valid Sotto recovery key."
        case .corrupt: return "Encrypted data could not be read with this key."
        }
    }
}

/// AES-256-GCM encryption for everything Sotto writes to disk.
/// The key lives in the macOS Keychain and is never written anywhere else.
final class Vault {
    private let key: SymmetricKey

    init(key: SymmetricKey) {
        self.key = key
    }

    /// Bytes a sealed box adds to what is in it: the nonce and the tag.
    static let overhead = 28

    // MARK: Seal and open

    /// Returns nonce + ciphertext + tag. `context` is authenticated but not stored,
    /// so a blob cannot be moved to another row or field without detection.
    func seal(_ plaintext: Data, context: String = "") throws -> Data {
        let box = try AES.GCM.seal(plaintext, using: key, authenticating: Data(context.utf8))
        guard let combined = box.combined else { throw VaultError.corrupt }
        return combined
    }

    func open(_ blob: Data, context: String = "") throws -> Data {
        do {
            let box = try AES.GCM.SealedBox(combined: blob)
            return try AES.GCM.open(box, using: key, authenticating: Data(context.utf8))
        } catch {
            throw VaultError.corrupt
        }
    }

    func seal(_ text: String, context: String) throws -> Data {
        try seal(Data(text.utf8), context: context)
    }

    func openString(_ blob: Data, context: String) throws -> String {
        String(decoding: try open(blob, context: context), as: UTF8.self)
    }

    /// Base64 form of the key, shown to the user only on explicit request.
    var recoveryKey: String {
        key.withUnsafeBytes { Data($0).base64EncodedString() }
    }

    // MARK: Keychain

    private static let service = "app.sotto.Sotto"
    private static let account = "master-key-v1"

    private static var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    /// Loads the key, creating one on first run. A new key is only ever created
    /// when the Keychain says there is none, never on a read error, so a
    /// transient failure cannot orphan existing data.
    static func fromKeychain() throws -> Vault {
        guard !Practice.isOn else { return Vault(key: SymmetricKey(size: .bits256)) }
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess:
            guard let data = result as? Data, data.count == 32 else { throw VaultError.corrupt }
            return Vault(key: SymmetricKey(data: data))
        case errSecItemNotFound:
            let key = SymmetricKey(size: .bits256)
            try store(key)
            return Vault(key: key)
        default:
            throw VaultError.keychain(status)
        }
    }

    private static func store(_ key: SymmetricKey) throws {
        var attributes = baseQuery
        attributes[kSecValueData as String] = key.withUnsafeBytes { Data($0) }
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        attributes[kSecAttrLabel as String] = "Sotto encryption key"
        let status = SecItemAdd(attributes as CFDictionary, nil)
        guard status == errSecSuccess else { throw VaultError.keychain(status) }
    }

    /// Replaces the Keychain key with one exported from another install.
    static func importRecoveryKey(_ text: String) throws {
        guard !Practice.isOn else { throw SottoError.message("The practice copy has no key in the Keychain.") }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = Data(base64Encoded: trimmed), data.count == 32 else {
            throw VaultError.invalidRecoveryKey
        }
        deleteKeychainKey()
        try store(SymmetricKey(data: data))
    }

    static func deleteKeychainKey() {
        guard !Practice.isOn else { return }
        SecItemDelete(baseQuery as CFDictionary)
    }
}
