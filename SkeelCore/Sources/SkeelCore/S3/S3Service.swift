import Foundation
import AWSS3
import SmithyIdentity
import SmithyIdentityAPI
import AWSClientRuntime
import ClientRuntime

public actor S3Service {
    public nonisolated let profile: Connection
    let client: S3Client

    public init(profile: Connection, secret: String) throws {
        guard profile.provider == .aws else { throw SkeelError("Skeel supports Amazon S3 connections only.") }
        try self.init(profile: profile, secret: secret, endpoint: nil)
    }

    // Integration tests inject their local S3 endpoint without changing saved connections.
    init(profile: Connection, secret: String, endpoint: String?) throws {
        try profile.validate(secret: secret)
        self.profile = profile
        var config = try S3Client.S3ClientConfig(region: profile.region)
        config.awsCredentialIdentityResolver = StaticAWSCredentialIdentityResolver(
            AWSCredentialIdentity(accessKey: profile.accessKeyID, secret: secret))
        if let endpoint {
            config.endpoint = endpoint
            config.forcePathStyle = true
            config.requestChecksumCalculation = .whenRequired
            config.responseChecksumValidation = .whenRequired
        }
        config.addInterceptorProvider(S3InterceptorProvider())
        client = S3Client(config: config)
    }

    #if DEBUG
    public static func browserFixture(bucket: String, scoped: Bool = true) throws -> S3Service {
        let endpoint = "http://127.0.0.1:19247"
        let profile = Connection(name: "Studio Storage", provider: .custom, endpoint: endpoint,
                                 accessKeyID: "skeel-local", bucketFilter: scoped ? bucket : nil)
        return try S3Service(profile: profile, secret: "skeel-local-fixture", endpoint: endpoint)
    }
    #endif

    init(profile: Connection, client: S3Client) {
        self.profile = profile
        self.client = client
    }
    public func buckets() async throws -> [String] {
        try await bucketListing().map(\.name)
    }
    public func test() async throws {
        if profile.buckets.isEmpty { _ = try await buckets(); return }
        var lastError: (any Error)?
        for bucket in profile.buckets {
            try Task.checkCancellation()
            do { _ = try await client.listObjectsV2(input: .init(bucket: bucket, maxKeys: 1)); return }
            catch { lastError = error }
        }
        if let lastError { throw lastError }
    }
    public func list(_ bucket: String, prefix: String, recursive: Bool = false) async throws -> [ObjectInfo] {
        var rows = [String: ObjectInfo]()
        var token: String?
        repeat {
            try Task.checkCancellation()
            let page = try await client.listObjectsV2(input: .init(bucket: bucket, continuationToken: token,
                delimiter: recursive ? nil : "/", optionalObjectAttributes: profile.provider == .aws ? [.restoreStatus] : nil, prefix: prefix))
            for item in page.contents ?? [] {
                guard let key = item.key, !key.isEmpty, recursive || key != prefix else { continue }
                var state = RestoreState.notArchived
                if item.restoreStatus?.isRestoreInProgress == true { state = .inProgress }
                else if let date = item.restoreStatus?.restoreExpiryDate, date > .now { state = .restored(date) }
                rows[key] = ObjectInfo(key: key, size: item.size ?? 0, modified: item.lastModified,
                                       storageClass: item.storageClass?.rawValue ?? "STANDARD", restore: state)
            }
            for folder in page.commonPrefixes ?? [] {
                if let key = folder.prefix, key != prefix { rows[key] = ObjectInfo(key: key) }
            }
            token = page.nextContinuationToken
        } while token != nil
        return rows.values.sorted { $0.key < $1.key }
    }
    public func head(_ bucket: String, _ key: String) async throws -> ObjectMetadata {
        let value = try await client.headObject(input: .init(bucket: bucket, key: key))
        let storage = value.storageClass?.rawValue ?? "STANDARD"
        let archive = ArchiveKind(storageClass: storage, status: value.archiveStatus?.rawValue)
        return ObjectMetadata(contentType: value.contentType, cacheControl: value.cacheControl, contentDisposition: value.contentDisposition,
                              contentEncoding: value.contentEncoding, contentLanguage: value.contentLanguage, metadata: value.metadata ?? [:],
                              size: value.contentLength ?? 0, modified: value.lastModified, eTag: value.eTag, storageClass: storage,
                              archive: archive, restore: .parse(value.restore, kind: archive))
    }
    public func editHeaders(_ bucket: String, _ key: String, _ value: ObjectMetadata) async throws {
        _ = try await client.copyObject(input: .init(bucket: bucket, cacheControl: value.cacheControl, contentDisposition: value.contentDisposition,
            contentEncoding: value.contentEncoding, contentLanguage: value.contentLanguage, contentType: value.contentType,
            copySource: Self.encoded(bucket + "/" + key), copySourceIfMatch: value.eTag, key: key, metadata: value.metadata,
            metadataDirective: .replace, storageClass: .init(rawValue: value.storageClass)))
    }
    public func createFolder(_ bucket: String, key: String) async throws {
        guard key.hasSuffix("/"), key != "/" else { throw SkeelError("Enter a folder name.") }
        _ = try await client.putObject(input: .init(body: .data(Data()), bucket: bucket, key: key))
    }
    public func presign(_ bucket: String, _ key: String, expiration: TimeInterval = 3600) async throws -> URL {
        guard let url = try await GetObjectInput(bucket: bucket, key: key).presignURL(config: client.config, expiration: expiration)
        else { throw SkeelError("Could not create the sharing link.") }
        return url
    }
    public func delete(_ bucket: String, keys: [String]) async throws {
        for start in stride(from: 0, to: keys.count, by: 500) {
            try Task.checkCancellation()
            let chunk = keys[start..<min(keys.count, start + 500)]
            let result = try await client.deleteObjects(input: .init(bucket: bucket, delete: .init(objects: chunk.map { .init(key: $0) })))
            if let errors = result.errors, !errors.isEmpty {
                throw SkeelError(errors.map { "\($0.key ?? "") — \($0.message ?? $0.code ?? "Delete failed")" }.joined(separator: "\n"))
            }
        }
    }
    public static func encoded(_ key: String) -> String {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~/")
        return key.addingPercentEncoding(withAllowedCharacters: allowed)!
    }
    public func restoreObject(_ bucket: String, item: ObjectInfo, tier: RestoreTier, days: RestoreDays) async throws -> RestoreOutcome {
        guard item.archive.allowedTiers.contains(tier) else { throw SkeelError("This retrieval tier is unavailable for this object.") }
        do {
            let response = RestoreResponse()
            try await RestoreResponse.$current.withValue(response) {
                _ = try await client.restoreObject(input: .init(bucket: bucket, key: item.key,
                restoreRequest: .init(days: item.archive.requiresDays ? days.value : nil,
                                      glacierJobParameters: .init(tier: .init(rawValue: tier.rawValue)))))
            }
            switch response.status.withLock({ $0 }) {
            case 200: return .extended
            case 202: return .started
            default: throw SkeelError("Unexpected restore response.")
            }
        } catch let error as AWSServiceError where error.errorCode == "RestoreAlreadyInProgress" {
            return .alreadyInProgress
        } catch let error as AWSServiceError where error.errorCode == "AccessDenied" {
            throw SkeelError("Access denied. This key needs s3:RestoreObject permission for " + item.key + ".")
        }
    }
}

public func describeError(_ error: any Error, scoped: Bool = false) -> String {
    let aws = error as? AWSServiceError
    switch aws?.errorCode {
    case "AccessDenied", "Forbidden": return scoped ? "Access denied. Check permissions for the selected bucket and operation." : "Access denied. For bucket-scoped credentials, enter bucket names in the connection."
    case "InvalidAccessKeyId": return "Unknown Access Key ID for this provider."
    case "InvalidPart": return "S3 could not verify all parts of this transfer (InvalidPart). Retry the transfer."
    case "SignatureDoesNotMatch": return "Signature mismatch. Check the Secret Access Key, region, and endpoint."
    case "PermanentRedirect", "AuthorizationHeaderMalformed":
        if let region = (error as? HTTPError)?.httpResponse.headers.value(for: "x-amz-bucket-region") {
            return "This bucket is in " + region + ". Edit the connection and set Region to " + region + "."
        }
        return aws?.message ?? "Check the bucket region and endpoint."
    case "NoSuchBucket": return "Bucket not found. Check the bucket name and region."
    case "GlacierExpeditedRetrievalNotAvailable": return "Expedited retrieval is unavailable. Choose Standard or Bulk."
    case "InvalidObjectState": return "This object is archived. Restore it before opening, downloading, or copying it."
    case "NotImplemented": return "This endpoint does not support the requested operation."
    default: break
    }
    if let error = error as? URLError {
        switch error.code {
        case .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed, .notConnectedToInternet, .timedOut, .networkConnectionLost:
            return "Could not reach the endpoint. Check the URL and your network connection. " + error.localizedDescription
        default: break
        }
    }
    var messages = [aws?.errorCode, aws?.message, error.localizedDescription].compactMap { $0 }
    var next = (error as NSError).userInfo[NSUnderlyingErrorKey] as? NSError
    var seen = Set<ObjectIdentifier>()
    while let current = next, seen.insert(ObjectIdentifier(current)).inserted {
        if !messages.contains(current.localizedDescription) { messages.append(current.localizedDescription) }
        next = current.userInfo[NSUnderlyingErrorKey] as? NSError
    }
    return messages.joined(separator: " · ")
}

extension S3Service {
    public func previewText(_ bucket: String, key: String) async throws -> String {
        let result = try await client.getObject(input: .init(bucket: bucket, key: key, range: "bytes=0-1048575"))
        let limit = 1024 * 1024
        switch result.body {
        case .data(let data): return String(decoding: (data ?? Data()).prefix(limit), as: UTF8.self)
        case .stream(let stream):
            var bytes = Data()
            defer { stream.close() }
            while bytes.count < limit, let chunk = try await stream.readAsync(upToCount: min(256 * 1024, limit - bytes.count)) {
                try Task.checkCancellation()
                bytes.append(chunk)
            }
            return String(decoding: bytes, as: UTF8.self)
        default: return ""
        }
    }
}
