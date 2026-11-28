import AWSS3
import Foundation
import Testing
@testable import SkeelCore

@Test func connectionSchemaAndFilters() throws {
    let p = Connection(name: "Test", accessKeyID: "id", bucketFilter: "a, b;c\n d\te a")
    #expect(p.buckets == ["a","b","c","d","e"])
    let data = try JSONEncoder().encode(p)
    #expect(try JSONDecoder().decode(Connection.self, from: data) == p)
    #expect(String(decoding: data, as: UTF8.self).contains("access_key_id"))
    #expect(!String(decoding: data, as: UTF8.self).contains("secret"))
    #expect(throws: SkeelError.self) { try p.validate(secret: "") }
    var invalid = p
    invalid.provider = .custom
    #expect(throws: SkeelError.self) { try invalid.validate(secret: "test") }
    #expect(S3Service.encoded("a/😃 #+%") == "a/%F0%9F%98%83%20%23%2B%25")
}

@Test func restoreDecisions() throws {
    #expect(RestoreDays(0) == nil && RestoreDays(91) == nil)
    #expect(RestoreDays(1)?.value == 1 && RestoreDays(90)?.value == 90)
    #expect(RestoreDays()?.value == 3 && RestoreTier.defaultTier == .bulk)
    #expect(!ArchiveKind.itDeepArchive.requiresDays && ArchiveKind.deepArchive.requiresDays)
    #expect(ArchiveKind.deepArchive.allowedTiers == [.standard,.bulk])
    #expect(ArchiveKind(storageClass: "GLACIER_IR", status: nil) == .none)
    #expect(ArchiveKind(storageClass: "INTELLIGENT_TIERING", status: "ARCHIVE_ACCESS") == .itArchive)
    let expiry = Date(timeIntervalSince1970: 1795737600)
    let header = "ongoing-request=\"false\", expiry-date=\"Fri, 27 Nov 2026 00:00:00 GMT\""
    #expect(RestoreState.parse(header, kind: .flexible, now: .distantPast) == .restored(expiry))
    #expect(RestoreState.parse(header, kind: .flexible, now: .distantFuture) == .archived)
    #expect(RestoreState.parse("ongoing-request=\"true\"", kind: .deepArchive) == .inProgress)
    #expect(RestoreState.parse("malformed", kind: .deepArchive) == .archived)
    #expect(RestoreState.parse(nil, kind: .none) == .notArchived)
    #expect(RestoreDays()?.expiry(ready: Date(timeIntervalSince1970: 1)) == Date(timeIntervalSince1970: 4 * 86400))
    #expect(RestoreTier.bulk.waitHours(deep: true) == 48)
}

@Test func localPathsAndCopyValidation() throws {
    let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
    #expect(throws: SkeelError.self) { try FilePaths.destination(root: root, relative: "../outside") }
    let loc = Location("id", "bucket")
    #expect(throws: SkeelError.self) { try FilePaths.validateCopy(source: loc, key: "a/", destination: loc, newKey: "a/b/", sameStorage: true) }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["SKEEL_MINIO_TEST"] == "1"))
func disposableMinIO() async throws {
    let profile = Connection(name: "Local", provider: .custom, endpoint: "http://127.0.0.1:19247", accessKeyID: "skeel-local")
    let service = try S3Service(profile: profile, secret: "skeel-local-fixture", endpoint: profile.endpoint)
    let client = await service.client
    let bucket = "skeel-test-" + UUID().uuidString.lowercased()
    _ = try await client.createBucket(input: .init(bucket: bucket))
    let dir = URL.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let data = Data(repeating: 42, count: 17 * 1024 * 1024)
    let local = dir.appending(path: "fixture.bin")
    try data.write(to: local)
    let key = "folder/a #+%.bin"
    do {
        try await service.createFolder(bucket, key: "folder/")
        try await service.upload(local, bucket: bucket, key: key)
        let roots = try await service.list(bucket, prefix: "").map(\.key)
        #expect(roots == ["folder/"])
        let nested = try await service.list(bucket, prefix: "folder/").map(\.key)
        #expect(nested == [key])
        let dest = dir.appending(path: "download")
        try await service.download(bucket, key: key, to: dest)
        #expect(try Data(contentsOf: dest) == data)
        let partial = dir.appending(path: "existing")
        try Data("original".utf8).write(to: partial)
        let cancelled = Task {
            try await service.download(bucket, key: key, to: partial) { fraction in
                if fraction > 0 && fraction < 1 { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        await #expect(throws: CancellationError.self) { try await cancelled.value }
        #expect(try Data(contentsOf: partial) == Data("original".utf8))
        let other = try S3Service(profile: profile, secret: "skeel-local-fixture", endpoint: profile.endpoint)
        try await service.copy(bucket, key: key, to: other, bucket: bucket, key: "copy.bin", move: false)
        #expect(try await other.head(bucket, "copy.bin").size == data.count)
        let selectedFolder = [ObjectInfo(key: "folder/")]
        try await service.downloadSelection(selectedFolder, from: Location(profile.id, bucket), to: dir) { _ in }
        #expect(try Data(contentsOf: dir.appending(path: key)) == data)
        let invalidMove = FolderTransfer(source: service, bucket: bucket, destination: other, target: bucket,
                                         keys: [(key, "target/file.bin"), ("missing-file", "target/missing-file")], move: true)
        await #expect(throws: (any Error).self) { try await invalidMove.run { _ in } }
        #expect(try await service.head(bucket, key).size == data.count)
        let url = try await service.presign(bucket, key)
        let expires = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "X-Amz-Expires" }
        #expect(expires?.value == "3600")
        let (signed, response) = try await URLSession.shared.data(from: url)
        #expect((response as? HTTPURLResponse)?.statusCode == 200 && signed == data)
        var headers = try await service.head(bucket, key)
        headers.metadata["example"] = "value"
        try await service.editHeaders(bucket, key, headers)
        try await service.copy(bucket, key: key, to: service, bucket: bucket, key: "moved.bin", move: true)
        #expect(try await service.head(bucket, "moved.bin").metadata["example"] == "value")
        let task = Task {
            try await service.upload(local, bucket: bucket, key: "cancel") { _ in
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        let uploads = try await client.listMultipartUploads(input: .init(bucket: bucket))
        #expect(uploads.uploads?.isEmpty != false)
        let legacy = ObjectInfo(key: "storage #1.txt", storageClass: "REDUCED_REDUNDANCY")
        for metadata in [true, false] {
            for tags in [true, false] {
                _ = try await client.putObject(input: .init(body: .data(Data("fixture".utf8)), bucket: bucket,
                    contentType: "text/plain", key: legacy.key, metadata: ["owner": "studio"],
                    storageClass: .reducedRedundancy, tagging: "project=Skeel"))
                try await service.changeStorageClass(bucket, item: legacy, to: .standard, preserveMetadata: metadata, preserveTags: tags)
                let changed = try await service.head(bucket, legacy.key)
                #expect(changed.storageClass == "STANDARD")
                #expect(changed.metadata["owner"] == (metadata ? "studio" : nil))
                let result = try await client.getObjectTagging(input: .init(bucket: bucket, key: legacy.key))
                #expect(result.tagSet?.first?.value == (tags ? "Skeel" : nil))
                #expect(try await service.previewText(bucket, key: legacy.key) == "fixture")
            }
        }
        try await service.delete(bucket, keys: try await service.list(bucket, prefix: "", recursive: true).map(\.key))
        _ = try await client.deleteBucket(input: .init(bucket: bucket))
    } catch {
        let objects = try await service.list(bucket, prefix: "", recursive: true)
        try await service.delete(bucket, keys: objects.map(\.key))
        _ = try await client.deleteBucket(input: .init(bucket: bucket))
        throw error
    }
}
