import Foundation
import AWSS3
import UniformTypeIdentifiers

public typealias TransferProgress = @Sendable (Double) async -> Void

extension S3Service {
    public func download(_ bucket: String, key: String, to url: URL, ifMatch: String? = nil, progress: TransferProgress = { _ in }) async throws {
        let result = try await client.getObject(input: .init(bucket: bucket, ifMatch: ifMatch, key: key))
        let temp = url.deletingLastPathComponent().appending(path: ".skeel-\(UUID().uuidString)")
        guard FileManager.default.createFile(atPath: temp.path, contents: nil) else { throw SkeelError("Could not create the download file.") }
        defer { try? FileManager.default.removeItem(at: temp) }
        let file = try FileHandle(forWritingTo: temp)
        defer { try? file.close() }
        var written = 0
        switch result.body {
        case .stream(let stream):
            try await withTaskCancellationHandler {
                while let data = try await stream.readAsync(upToCount: 256 * 1024) {
                    try Task.checkCancellation()
                    try file.write(contentsOf: data)
                    written += data.count
                    await progress(Double(written) / Double(max(1, result.contentLength ?? written)))
                }
            } onCancel: { stream.closeWithError(CancellationError()) }
        case .data(let data):
            if let data { try file.write(contentsOf: data); written = data.count }
        default: break
        }
        try Task.checkCancellation()
        if let size = result.contentLength, written != size { throw SkeelError("The download ended before all bytes arrived.") }
        try file.close()
        if FileManager.default.fileExists(atPath: url.path) { _ = try FileManager.default.replaceItemAt(url, withItemAt: temp) }
        else { try FileManager.default.moveItem(at: temp, to: url) }
        await progress(1)
    }
    public func upload(_ url: URL, bucket: String, key: String, metadata: ObjectMetadata? = nil, progress: TransferProgress = { _ in }) async throws {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let size = try handle.seekToEnd()
        try handle.seek(toOffset: 0)
        let type = metadata?.contentType ?? UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
        let partSize = max(8 * 1024 * 1024, Int((size + 9999) / 10000))
        try Task.checkCancellation()
        if size <= partSize {
            let data = try handle.read(upToCount: Int(size) + 1) ?? Data()
            guard data.count == size else { throw SkeelError("The upload source changed size.") }
            _ = try await client.putObject(input: .init(body: .data(data), bucket: bucket, cacheControl: metadata?.cacheControl,
                contentDisposition: metadata?.contentDisposition, contentEncoding: metadata?.contentEncoding, contentLanguage: metadata?.contentLanguage,
                contentType: type, key: key, metadata: metadata?.metadata))
        } else {
            let start = try await client.createMultipartUpload(input: .init(bucket: bucket, cacheControl: metadata?.cacheControl,
                contentDisposition: metadata?.contentDisposition, contentEncoding: metadata?.contentEncoding, contentLanguage: metadata?.contentLanguage,
                contentType: type, key: key, metadata: metadata?.metadata))
            guard let id = start.uploadId else { throw SkeelError("Missing multipart upload ID.") }
            do {
                var parts = [S3ClientTypes.CompletedPart]()
                var sent = 0
                while let data = try handle.read(upToCount: partSize), !data.isEmpty {
                    try Task.checkCancellation()
                    let number = parts.count + 1
                    let result = try await client.uploadPart(input: .init(body: .data(data), bucket: bucket, key: key, partNumber: number, uploadId: id))
                    parts.append(.init(checksumCRC32: result.checksumCRC32, checksumCRC32C: result.checksumCRC32C,
                                       checksumCRC64NVME: result.checksumCRC64NVME, checksumSHA1: result.checksumSHA1,
                                       checksumSHA256: result.checksumSHA256, eTag: result.eTag, partNumber: number))
                    sent += data.count
                    await progress(Double(sent) / Double(size))
                }
                try Task.checkCancellation()
                guard sent == size else { throw SkeelError("The upload source changed size.") }
                _ = try await client.completeMultipartUpload(input: .init(bucket: bucket, key: key, multipartUpload: .init(parts: parts), uploadId: id))
            } catch {
                try await abortMultipart(bucket: bucket, key: key, id: id, cause: error)
                throw error
            }
        }
        await progress(1)
    }

    @discardableResult
    public func copy(_ bucket: String, key: String, to destination: S3Service, bucket target: String, key newKey: String,
                     move: Bool, progress: @escaping TransferProgress = { _ in }) async throws -> String? {
        let sameEndpoint = profile.sharesStorage(with: destination.profile)
        guard !(sameEndpoint && bucket == target && key == newKey) else { throw SkeelError("Choose a different destination.") }
        let info = try await head(bucket, key)
        if self === destination && info.size <= 5_000_000_000 {
            _ = try await client.copyObject(input: .init(bucket: target, copySource: Self.encoded(bucket + "/" + key),
                                                        copySourceIfMatch: info.eTag, key: newKey))
        } else {
            let temp = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: temp) }
            try await download(bucket, key: key, to: temp, ifMatch: info.eTag) { await progress($0 / 2) }
            try Task.checkCancellation()
            try await destination.upload(temp, bucket: target, key: newKey, metadata: info) { await progress(0.5 + $0 / 2) }
        }
        try Task.checkCancellation()
        if move {
            try await removeCopiedObject(bucket: bucket, key: key, eTag: info.eTag)
        }
        await progress(1)
        return info.eTag
    }

    func removeCopiedObject(bucket: String, key: String, eTag: String?) async throws {
        guard let eTag else { throw SkeelError("The server did not identify the copied version of " + key + ". Its source was kept.") }
        _ = try await client.deleteObject(input: .init(bucket: bucket, ifMatch: eTag, key: key))
    }

    func abortMultipart(bucket: String, key: String, id: String, cause: any Error) async throws {
        // Aborting must survive cancellation of the transfer task.
        do {
            try await Task { [client] in
                _ = try await client.abortMultipartUpload(input: .init(bucket: bucket, key: key, uploadId: id))
            }.value
        } catch {
            throw SkeelError(describeError(cause) + " Multipart cleanup also failed: " + describeError(error))
        }
    }
}
