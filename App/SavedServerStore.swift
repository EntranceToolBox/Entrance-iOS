import CryptoKit
import Foundation
import Security

struct SavedServer: Identifiable, Codable, Sendable {
    let connection: Connection
    let remark: String

    var id: UUID { connection.id }
}

actor SavedServerStore {
    static let shared = SavedServerStore()

    private let fileManager = FileManager.default
    private let format = Data("entrance.saved-servers.v1".utf8)

    func load() throws -> [SavedServer] {
        let url = try fileURL()
        let ciphertext: Data
        do {
            ciphertext = try Data(contentsOf: url)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return []
        }
        guard let key = try existingKey() else { throw StoreError.missingKey }
        let box = try AES.GCM.SealedBox(combined: ciphertext)
        let plaintext = try AES.GCM.open(box, using: key, authenticating: format)
        return try JSONDecoder().decode([SavedServer].self, from: plaintext)
    }

    func save(_ server: SavedServer) throws -> [SavedServer] {
        var servers = try load()
        servers.removeAll { server.connection.sameServer(as: $0.connection) }
        servers.insert(server, at: 0)

        let url = try fileURL()
        var directory = url.deletingLastPathComponent()
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try directory.setResourceValues(values)

        let plaintext = try JSONEncoder().encode(servers)
        let key = try encryptionKey()
        let box = try AES.GCM.seal(plaintext, using: key, authenticating: format)
        guard let ciphertext = box.combined else { throw StoreError.invalidCiphertext }
        try ciphertext.write(to: url, options: [.atomic, .completeFileProtection])
        return servers
    }

    private func fileURL() throws -> URL {
        guard let support = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        else { throw StoreError.missingDirectory }
        return support.appendingPathComponent("SavedServers", isDirectory: true)
            .appendingPathComponent("servers-v1.enc")
    }

    private var keyQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Bundle.main.bundleIdentifier ?? "com.fcanlnony.Entrance-iOS",
            kSecAttrAccount as String: "entrance.saved-servers.v1",
        ]
    }

    private func existingKey() throws -> SymmetricKey? {
        var query = keyQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw StoreError.keychain(status) }
        guard let bytes = result as? Data, bytes.count == 32 else { throw StoreError.missingKey }
        return SymmetricKey(data: bytes)
    }

    private func encryptionKey() throws -> SymmetricKey {
        if let key = try existingKey() { return key }
        let key = SymmetricKey(size: .bits256)
        var attributes = keyQuery
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        attributes[kSecValueData as String] = key.withUnsafeBytes { Data($0) }
        let status = SecItemAdd(attributes as CFDictionary, nil)
        if status == errSecDuplicateItem, let existing = try existingKey() { return existing }
        guard status == errSecSuccess else { throw StoreError.keychain(status) }
        return key
    }

    private enum StoreError: Error {
        case missingKey
        case missingDirectory
        case invalidCiphertext
        case keychain(OSStatus)
    }
}
