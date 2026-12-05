import CryptoKit
import Foundation
import Security

/// The approved-app list is only trusted if it carries a valid HMAC made with a key that the
/// helper created and keeps in the user's login keychain. The keychain item also stores the list
/// generation, so an older (validly signed) copy of the file cannot be replayed.
///
/// The helper never creates a key while a list file exists, never shows keychain UI, and caches the
/// key after first use: a key that disappears or changes while the helper runs is treated as tampering.
final class ApprovedListStore {
    struct KeyRecord: Codable { var key: Data; var generation: Int }
    struct Payload: Codable { var generation: Int; var entries: [ApprovedEntry] }
    struct FileFormat: Codable { var format: Int; var payload: String; var mac: String }

    enum LoadResult {
        case trusted([ApprovedEntry])
        case rejected(String)
    }

    private var cachedKey: KeyRecord?
    private let fileURL: URL
    private let service: String

    init(fileURL: URL = QDL.approvedListURL, service: String = QDL.keychainService) {
        self.fileURL = fileURL
        self.service = service
    }

    /// SecKeychainSetUserInteractionAllowed is deprecated but is the only way to guarantee the
    /// legacy login keychain never shows a prompt from the helper.
    private func withoutKeychainUI<T>(_ body: () throws -> T) rethrows -> T {
        Self.setKeychainUI(false)
        defer { Self.setKeychainUI(true) }
        return try body()
    }

    private typealias SetInteractionFn = @convention(c) (DarwinBoolean) -> OSStatus
    private static let setInteraction: SetInteractionFn? = {
        guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "SecKeychainSetUserInteractionAllowed") else { return nil }
        return unsafeBitCast(sym, to: SetInteractionFn.self)
    }()
    static var canDisableKeychainUI: Bool { setInteraction != nil }
    private static func setKeychainUI(_ allowed: Bool) { _ = setInteraction?(DarwinBoolean(allowed)) }

    // MARK: Keychain (legacy login keychain; ACL + partition list restrict it to this team's code)

    private func baseQuery() -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: QDL.keychainAccount]
    }

    /// Reads the key without ever showing UI. A planted item (created by other code) is not readable
    /// without a prompt, so it reads as an error here and the list is rejected.
    private func readKeyRecord() -> (KeyRecord?, OSStatus) {
        withoutKeychainUI { readKeyRecordNoUI() }
    }

    private func readKeyRecordNoUI() -> (KeyRecord?, OSStatus) {
        var q = baseQuery()
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        let st = SecItemCopyMatching(q as CFDictionary, &out)
        guard st == errSecSuccess, let data = out as? Data else { return (nil, st) }
        guard let rec = try? JSONDecoder().decode(KeyRecord.self, from: data), rec.key.count == 32 else {
            return (nil, errSecDecode)
        }
        return (rec, errSecSuccess)
    }

    private func writeKeyRecord(_ rec: KeyRecord, create: Bool) throws {
        let data = try JSONEncoder().encode(rec)
        try withoutKeychainUI { try writeKeyRecordNoUI(data, create: create) }
    }

    private func writeKeyRecordNoUI(_ data: Data, create: Bool) throws {
        let st: OSStatus
        if create {
            var q = baseQuery()
            q[kSecValueData as String] = data
            q[kSecAttrLabel as String] = "Quiet Display Launcher approved-app list key"
            st = SecItemAdd(q as CFDictionary, nil)
        } else {
            st = SecItemUpdate(baseQuery() as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        }
        guard st == errSecSuccess else {
            throw SigningError.message("keychain write failed: \(CodeSigning.osStatusText(st))")
        }
    }

    func deleteKey() {
        SecItemDelete(baseQuery() as CFDictionary)
        cachedKey = nil
    }

    // MARK: Load / save

    private func mac(_ payload: Data, key: Data) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: payload, using: SymmetricKey(data: key)))
    }

    func load() -> LoadResult {
        let fileExists = FileManager.default.fileExists(atPath: fileURL.path)
        let (rec, st) = readKeyRecord()

        if let cached = cachedKey {
            guard let rec, rec.key == cached.key else {
                return .rejected("the list key in the keychain was removed or replaced while the helper was running")
            }
            cachedKey = rec
        } else if let rec {
            cachedKey = rec
        } else if st == errSecItemNotFound {
            return fileExists
                ? .rejected("a list file exists but its keychain key is missing")
                : .trusted([])
        } else {
            return .rejected("the list key could not be read without a prompt (\(CodeSigning.osStatusText(st)))")
        }
        guard let key = cachedKey else { return .trusted([]) }

        guard fileExists else {
            // Deleting the file can only remove approvals, never add them.
            return .trusted([])
        }
        guard let raw = try? Data(contentsOf: fileURL),
              let file = try? JSONDecoder().decode(FileFormat.self, from: raw),
              file.format == 1,
              let payloadData = Data(base64Encoded: file.payload),
              let macData = Data(base64Encoded: file.mac) else {
            return .rejected("the list file is unreadable")
        }
        guard HMAC<SHA256>.isValidAuthenticationCode(macData, authenticating: payloadData,
                                                     using: SymmetricKey(data: key.key)) else {
            return .rejected("the list file's signature does not match (edited outside the app)")
        }
        guard let payload = try? QDLJSON.decoder().decode(Payload.self, from: payloadData) else {
            return .rejected("the list payload is unreadable")
        }
        guard payload.generation == key.generation else {
            return .rejected("the list file is an older or newer copy than the one last saved (generation \(payload.generation), expected \(key.generation))")
        }
        return .trusted(payload.entries)
    }

    /// Writes a new list. Only call after the caller has verified the change was user-approved.
    func save(_ entries: [ApprovedEntry]) throws {
        var rec: KeyRecord
        var create = false
        if let cached = cachedKey {
            rec = cached
        } else {
            let (existing, st) = readKeyRecord()
            if let existing {
                rec = existing
            } else if st == errSecItemNotFound {
                var bytes = [UInt8](repeating: 0, count: 32)
                guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
                    throw SigningError.message("random key generation failed")
                }
                rec = KeyRecord(key: Data(bytes), generation: 0)
                create = true
            } else {
                throw SigningError.message("cannot read list key: \(CodeSigning.osStatusText(st))")
            }
        }
        rec.generation += 1
        let payload = try QDLJSON.encoder().encode(Payload(generation: rec.generation, entries: entries))
        let file = FileFormat(format: 1, payload: payload.base64EncodedString(),
                              mac: mac(payload, key: rec.key).base64EncodedString())
        try writeKeyRecord(rec, create: create)
        cachedKey = rec
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try JSONEncoder().encode(file).write(to: fileURL, options: .atomic)
        chmod(fileURL.path, 0o600)
    }

    /// Discards a rejected list: removes the file and the key so a fresh key is created on next save.
    func reset() {
        try? FileManager.default.removeItem(at: fileURL)
        deleteKey()
    }
}
