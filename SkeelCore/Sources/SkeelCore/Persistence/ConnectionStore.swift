import Foundation
import Security

protocol SecretStorage: Sendable {
    func read(service: String, account: String) throws -> Data?
    func write(_ data: Data, service: String, account: String) throws
}

private struct Keychain: SecretStorage {
    func read(service: String, account: String) throws -> Data? {
        let query: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service,
                                      kSecAttrAccount: account, kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        try check(status)
        guard let data = result as? Data else { throw SkeelError("Keychain returned an unreadable item.") }
        return data
    }
    func write(_ data: Data, service: String, account: String) throws {
        var query: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account]
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData: data] as CFDictionary)
        if status == errSecItemNotFound {
            query[kSecValueData] = data
            try check(SecItemAdd(query as CFDictionary, nil))
        } else { try check(status) }
    }
    private func check(_ status: OSStatus) throws {
        guard status == errSecSuccess else {
            throw SkeelError(SecCopyErrorMessageString(status, nil) as String? ?? "Keychain error \(status)")
        }
    }
}

public actor ConnectionStore {
    static let service = "com.rhpt.skeel", account = "skeel://secrets"
    public static let support = URL.applicationSupportDirectory.appending(path: "Skeel")
    let directory: URL
    let vault: any SecretStorage
    private var cached: [String: String]?
    public init() {
        directory = Self.support
        vault = Keychain()
    }
    init(directory: URL, vault: any SecretStorage) {
        self.directory = directory
        self.vault = vault
    }
    private var file: URL { directory.appending(path: "connections.json") }
    public func load() throws -> [Connection] {
        try readProfiles().filter { $0.provider == .aws }
    }
    private func readProfiles() throws -> [Connection] {
        guard FileManager.default.fileExists(atPath: file.path) else { return [] }
        return try JSONDecoder().decode([Connection].self, from: Data(contentsOf: file))
    }
    private func secrets() throws -> [String: String] {
        if let cached { return cached }
        let data = try vault.read(service: Self.service, account: Self.account)
        let values = try data.map { try JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
        cached = values
        return values
    }
    public func secret(for id: String) throws -> String { try secrets()[id] ?? "" }
    public func save(_ profile: Connection, secret: String) throws {
        guard profile.provider == .aws else { throw SkeelError("Skeel supports Amazon S3 connections only.") }
        var profiles = try readProfiles()
        guard !profiles.contains(where: { $0.id == profile.id && $0.provider != .aws }) else {
            throw SkeelError("This connection belongs to a different provider.")
        }
        var values = try secrets()
        let value = secret.isEmpty ? values[profile.id] ?? "" : secret.trimmingCharacters(in: .whitespacesAndNewlines)
        try profile.validate(secret: value)
        values[profile.id] = value
        if let index = profiles.firstIndex(where: { $0.id == profile.id }) { profiles[index] = profile }
        else { profiles.append(profile) }
        try commit(profiles, secrets: values)
    }
    public func remove(_ id: String) throws {
        let profiles = try readProfiles()
        guard profiles.contains(where: { $0.id == id && $0.provider == .aws }) else { return }
        var values = try secrets()
        values.removeValue(forKey: id)
        try commit(profiles.filter { $0.id != id }, secrets: values)
    }
    private func commit(_ profiles: [Connection], secrets values: [String: String]) throws {
        let old = try secrets()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(profiles)
        if old != values { try writeSecrets(values) }
        do { try data.write(to: file, options: .atomic) }
        catch {
            if old != values { try writeSecrets(old) }
            throw error
        }
    }
    private func writeSecrets(_ values: [String: String]) throws {
        try vault.write(JSONEncoder().encode(values), service: Self.service, account: Self.account)
        cached = values
    }
}
