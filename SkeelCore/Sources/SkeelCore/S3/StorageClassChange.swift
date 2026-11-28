import AWSS3
import Foundation

public enum ObjectStorageClass: String, CaseIterable, Sendable {
    case standard = "STANDARD"
    case intelligentTiering = "INTELLIGENT_TIERING"
    case standardIA = "STANDARD_IA"
    case oneZoneIA = "ONEZONE_IA"
    case glacierInstant = "GLACIER_IR"
    case glacierFlexible = "GLACIER"
    case glacierDeepArchive = "DEEP_ARCHIVE"

    public var name: String {
        switch self {
        case .standard: "Standard"
        case .intelligentTiering: "Intelligent-Tiering"
        case .standardIA: "Standard-IA"
        case .oneZoneIA: "One Zone-IA"
        case .glacierInstant: "Glacier Instant Retrieval"
        case .glacierFlexible: "Glacier Flexible Retrieval"
        case .glacierDeepArchive: "Glacier Deep Archive"
        }
    }

    public static func destinations(from current: String) -> [Self] {
        allCases.filter { $0.rawValue != current }
    }
}

extension S3Service {
    public func changeStorageClass(_ bucket: String, item: ObjectInfo, to destination: ObjectStorageClass,
                                   preserveMetadata: Bool = true, preserveTags: Bool = true,
                                   progress: TransferProgress = { _ in }) async throws {
        guard !item.isFolder else { throw SkeelError("Select a single object.") }
        let key = item.key
        let source = try await client.headObject(input: .init(bucket: bucket, key: key))
        let current = source.storageClass?.rawValue ?? "STANDARD"
        guard current == item.storageClass else { throw SkeelError("The storage class changed. Refresh the listing and choose a destination again.") }
        guard current != destination.rawValue else { throw SkeelError("Choose a different storage class.") }
        guard let size = source.contentLength, let eTag = source.eTag else { throw SkeelError("S3 did not return the object size and ETag.") }
        let storage = S3ClientTypes.StorageClass(rawValue: destination.rawValue)
        let path = Self.encoded(bucket + "/" + key)
        try Task.checkCancellation()
        if size <= 5_000_000_000 {
            _ = try await client.copyObject(input: .init(bucket: bucket, bucketKeyEnabled: source.bucketKeyEnabled,
                copySource: path, copySourceIfMatch: eTag, ifMatch: eTag, key: key,
                metadataDirective: preserveMetadata ? .copy : .replace,
                serverSideEncryption: source.serverSideEncryption, ssekmsKeyId: source.ssekmsKeyId,
                storageClass: storage, taggingDirective: preserveTags ? .copy : .replace,
                websiteRedirectLocation: preserveMetadata ? source.websiteRedirectLocation : nil))
        } else {
            // Multipart copy has no COPY directives. Apply the chosen properties at initiation.
            var request = CreateMultipartUploadInput(bucket: bucket, bucketKeyEnabled: source.bucketKeyEnabled,
                checksumAlgorithm: .crc32, key: key, serverSideEncryption: source.serverSideEncryption,
                ssekmsKeyId: source.ssekmsKeyId, storageClass: storage)
            if preserveMetadata {
                guard source.missingMeta ?? 0 == 0 else {
                    throw SkeelError("S3 could not return all metadata for this multipart copy.")
                }
                request.metadata = source.metadata
                request.cacheControl = source.cacheControl
                request.contentDisposition = source.contentDisposition
                request.contentEncoding = source.contentEncoding
                request.contentLanguage = source.contentLanguage
                request.contentType = source.contentType
                request.expires = source.expires
                request.websiteRedirectLocation = source.websiteRedirectLocation
            }
            if preserveTags {
                let tags = try await client.getObjectTagging(input: .init(bucket: bucket, key: key, versionId: source.versionId))
                request.tagging = try tags.tagSet?.map { tag in
                    guard let name = tag.key, let value = tag.value else { throw SkeelError("S3 returned an incomplete tag.") }
                    return Self.encodedQueryValue(name) + "=" + Self.encodedQueryValue(value)
                }.joined(separator: "&")
            }
            let versionedPath = path + (source.versionId.map { "?versionId=" + Self.encodedQueryValue($0) } ?? "")
            let upload = try await client.createMultipartUpload(input: request)
            guard let id = upload.uploadId else { throw SkeelError("Missing multipart upload ID.") }
            do {
                let partSize = max(128 * 1024 * 1024, (size + 9_999) / 10_000)
                var parts = [S3ClientTypes.CompletedPart]()
                for start in stride(from: 0, to: size, by: partSize) {
                    try Task.checkCancellation()
                    let end = min(start + partSize, size)
                    let number = parts.count + 1
                    let response = try await client.uploadPartCopy(input: .init(bucket: bucket,
                        copySource: versionedPath, copySourceIfMatch: eTag, copySourceRange: "bytes=\(start)-\(end - 1)",
                        key: key, partNumber: number, uploadId: id))
                    guard let part = response.copyPartResult, let tag = part.eTag else { throw SkeelError("Missing ETag for part \(number).") }
                    parts.append(.init(checksumCRC32: part.checksumCRC32, eTag: tag, partNumber: number))
                    await progress(Double(end) / Double(size))
                }
                try Task.checkCancellation()
                _ = try await client.completeMultipartUpload(input: .init(bucket: bucket, ifMatch: eTag, key: key,
                    multipartUpload: .init(parts: parts), uploadId: id))
            } catch {
                try await abortMultipart(bucket: bucket, key: key, id: id, cause: error)
                throw error
            }
        }
        await progress(1)
    }

    private static func encodedQueryValue(_ value: String) -> String {
        encoded(value).replacingOccurrences(of: "/", with: "%2F")
    }
}
