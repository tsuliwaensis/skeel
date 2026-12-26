import Foundation
import AWSS3
import AWSClientRuntime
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
                checksumAlgorithm: .crc32, checksumType: .composite,
                contentDisposition: metadata?.contentDisposition, contentEncoding: metadata?.contentEncoding, contentLanguage: metadata?.contentLanguage,
                contentType: type, key: key, metadata: metadata?.metadata))
            guard let id = start.uploadId else { throw SkeelError("Missing multipart upload ID.") }
            do {
                try await uploadParts(handle, size: Int(size), partSize: partSize, bucket: bucket, key: key, id: id, progress: progress)
            } catch {
                try await abortMultipart(bucket: bucket, key: key, id: id, cause: error)
                throw error
            }
        }
        await progress(1)
    }

    private func uploadParts(_ file: FileHandle, size: Int, partSize: Int, bucket: String, key: String,
                             id: String, progress: TransferProgress) async throws {
        func send(_ index: Int, expectedChecksum: String? = nil) async throws -> S3ClientTypes.CompletedPart {
            try Task.checkCancellation()
            let offset = index * partSize
            let length = min(partSize, size - offset)
            try file.seek(toOffset: UInt64(offset))
            guard let data = try file.read(upToCount: length), data.count == length else {
                throw SkeelError("The upload source changed size.")
            }
            let number = index + 1
            let result = try await client.uploadPart(input: .init(body: .data(data), bucket: bucket,
                checksumAlgorithm: .crc32, checksumCRC32: expectedChecksum, key: key, partNumber: number, uploadId: id))
            guard let tag = result.eTag, !tag.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw SkeelError("S3 returned no ETag for upload part \(number).")
            }
            guard let checksum = result.checksumCRC32, !checksum.isEmpty else {
                throw SkeelError("S3 returned no CRC32 checksum for upload part \(number).")
            }
            if let expectedChecksum, expectedChecksum != checksum {
                throw SkeelError("The checksum changed while retrying upload part \(number).")
            }
            return .init(checksumCRC32: checksum, eTag: tag, partNumber: number)
        }

        func complete(_ parts: [S3ClientTypes.CompletedPart]) async throws {
            try Task.checkCancellation()
            guard try file.seekToEnd() == size else { throw SkeelError("The upload source changed size.") }
            _ = try await client.completeMultipartUpload(input: .init(bucket: bucket, key: key,
                multipartUpload: .init(parts: parts), uploadId: id))
        }

        var parts = [S3ClientTypes.CompletedPart]()
        for offset in stride(from: 0, to: size, by: partSize) {
            parts.append(try await send(parts.count))
            let sent = offset + partSize
            if sent < size { await progress(Double(sent) / Double(size)) }
        }
        do {
            try await complete(parts)
        } catch where (error as? AWSServiceError)?.errorCode == "InvalidPart" {
            let retry = try await partsToRetry(parts, bucket: bucket, key: key, id: id)
            guard !retry.isEmpty else { throw error }
            for index in retry {
                // Have S3 reject the replacement if the source bytes changed since the first read.
                parts[index] = try await send(index, expectedChecksum: parts[index].checksumCRC32)
            }
            try await complete(parts)
        }
    }

    // ListParts is for verification only. Always complete with the ETags returned by UploadPart.
    private func partsToRetry(_ parts: [S3ClientTypes.CompletedPart], bucket: String, key: String, id: String) async throws -> IndexSet {
        try Task.checkCancellation()
        let pages = client.listPartsPaginated(input: .init(bucket: bucket, key: key, uploadId: id))
        var retry = IndexSet(integersIn: parts.indices)
        do {
            for try await page in pages {
                try Task.checkCancellation()
                for remote in page.parts ?? [] {
                    guard let number = remote.partNumber, number > 0, number <= parts.count else { continue }
                    let local = parts[number - 1]
                    guard remote.eTag == local.eTag else { continue }
                    if let checksum = remote.checksumCRC32, checksum != local.checksumCRC32 { continue }
                    retry.remove(number - 1)
                }
            }
        } catch where (error as? AWSServiceError)?.errorCode == "AccessDenied" {
            throw SkeelError("S3 rejected an upload part and denied permission to check the uploaded parts (s3:ListMultipartUploadParts).")
        }
        return retry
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
