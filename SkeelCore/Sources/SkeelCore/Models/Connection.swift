import Foundation

public struct SkeelError: LocalizedError, Sendable {
    public let errorDescription: String?
    public init(_ message: String) { errorDescription = message }
}

public enum Provider: String, Codable, Sendable {
    case aws, custom
}

public struct Connection: Identifiable, Codable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var provider: Provider
    public var region: String
    public var endpoint: String?
    public var accessKeyID: String
    public var bucketFilter: String?

    enum CodingKeys: String, CodingKey {
        case id, name, provider, region, endpoint
        case accessKeyID = "access_key_id", bucketFilter = "bucket_filter"
    }

    public init(id: String = UUID().uuidString, name: String = "", provider: Provider = .aws,
                region: String = "us-east-1", endpoint: String? = nil, accessKeyID: String = "", bucketFilter: String? = nil) {
        self.id = id
        self.name = name
        self.provider = provider
        self.region = region
        self.endpoint = endpoint
        self.accessKeyID = accessKeyID
        self.bucketFilter = bucketFilter
    }

    public var buckets: [String] {
        var seen = Set<String>()
        return (bucketFilter ?? "").split { $0.isWhitespace || $0 == "," || $0 == ";" }
            .map(String.init).filter { seen.insert($0).inserted }
    }

    public func sharesStorage(with other: Connection) -> Bool { storageIdentity == other.storageIdentity }

    private var storageIdentity: String {
        guard provider == .custom, let url = endpoint.flatMap(URLComponents.init(string:)),
              let host = url.host?.lowercased() else { return "aws" }
        if (host.hasSuffix(".amazonaws.com") || host.hasSuffix(".amazonaws.com.cn")) &&
            (host.hasPrefix("s3.") || host.hasPrefix("s3-")) { return "aws" }
        let path = url.percentEncodedPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let defaultPort = url.scheme?.lowercased() == "https" ? 443 : 80
        let port = url.port.flatMap { $0 == defaultPort ? nil : String($0) } ?? ""
        return host + ":" + port + "/" + path
    }

    public func validate(secret: String) throws {
        for (value, label) in [(name, "Connection name"), (region, "Region"), (accessKeyID, "Access Key ID"), (secret, "Secret Access Key")] {
            guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw SkeelError("\(label) is required.") }
        }
        if provider == .custom {
            guard let endpoint, let url = URLComponents(string: endpoint), ["http","https"].contains(url.scheme),
                  url.host?.isEmpty == false, url.user == nil, url.password == nil, url.query == nil, url.fragment == nil
            else { throw SkeelError("Enter an HTTP or HTTPS endpoint with a host.") }
        }
    }
}

public struct Location: Hashable, Codable, Sendable {
    public let connection: String
    public var bucket: String
    public var prefix: String
    public init(_ connection: String, _ bucket: String = "", _ prefix: String = "") {
        self.connection = connection
        self.bucket = bucket
        self.prefix = prefix
    }
}

public struct ObjectInfo: Identifiable, Hashable, Sendable {
    public var id: String { key }
    public let key: String
    public var size: Int
    public var modified: Date?
    public var storageClass: String
    public var contentType: String
    public var archive: ArchiveKind
    public var restore: RestoreState
    public var isFolder: Bool { key.hasSuffix("/") }
    public var name: String { key.split(separator: "/").last.map(String.init) ?? key }
    public init(key: String, size: Int = 0, modified: Date? = nil, storageClass: String = "STANDARD", restore: RestoreState = .notArchived) {
        self.key = key
        self.size = size
        self.modified = modified
        self.storageClass = storageClass
        self.archive = ArchiveKind(storageClass: storageClass, status: nil)
        self.restore = restore == .notArchived && archive != .none ? .archived : restore
        self.contentType = key.hasSuffix("/") ? "—" : "application/octet-stream"
    }
}

public struct ObjectMetadata: Sendable {
    public var contentType, cacheControl, contentDisposition, contentEncoding, contentLanguage: String?
    public var metadata: [String: String]
    public var size: Int
    public var modified: Date?
    public var eTag: String?
    public var storageClass: String
    public var archive: ArchiveKind
    public var restore: RestoreState
}
