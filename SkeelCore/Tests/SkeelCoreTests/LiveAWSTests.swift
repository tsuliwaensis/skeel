import AWSClientRuntime
import AWSS3
import Foundation
import Testing
@testable import SkeelCore

/// Opt in with explicitly supplied test credentials. All object writes are under a fresh UUID prefix.
@Test(.enabled(if: ProcessInfo.processInfo.environment["SKEEL_AWS_PROBE"] == "1"))
func liveAWSConnection() async throws {
    let environment = ProcessInfo.processInfo.environment
    guard let access = environment["AWS_ACCESS_KEY_ID"], let secret = environment["AWS_SECRET_ACCESS_KEY"] else {
        throw SkeelError("Missing explicit AWS test credentials.")
    }
    let bucket = environment["SKEEL_AWS_BUCKET"]
    let profile = Connection(name: "AWS fixture", region: environment["AWS_REGION"] ?? "us-east-1", accessKeyID: access, bucketFilter: bucket)
    let service = try S3Service(profile: profile, secret: secret)
    guard let bucket, !bucket.isEmpty else {
        do {
            _ = try await service.buckets()
            print("AWS SDK ListBuckets succeeded.")
        } catch {
            guard (error as? AWSServiceError)?.errorCode == "AccessDenied" else { throw error }
            #expect(describeError(error).contains("bucket-scoped"))
            print("AWS SDK ListBuckets returned AccessDenied. A named bucket is required for object tests.")
        }
        return
    }
    let prefix = "skeel-verification/" + UUID().uuidString.lowercased() + "/"
    let key = prefix + "round trip #1.txt"
    let dir = URL.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let file = dir.appending(path: "fixture.txt")
    let data = Data("Skeel integration fixture".utf8)
    try data.write(to: file)
    try await service.test()
    try await service.upload(file, bucket: bucket, key: key)
    do {
        let entries = try await service.list(bucket, prefix: prefix)
        #expect(entries.map(\.key) == [key])
        var metadata = try await service.head(bucket, key)
        #expect(metadata.size == data.count)
        metadata.contentType = "text/plain"
        metadata.cacheControl = "no-cache"
        metadata.metadata["skeel-test"] = "round-trip"
        try await service.editHeaders(bucket, key, metadata)
        let updated = try await service.head(bucket, key)
        #expect(updated.contentType == "text/plain")
        #expect(updated.cacheControl == "no-cache")
        #expect(updated.metadata["skeel-test"] == "round-trip")
        let url = try await service.presign(bucket, key)
        let (body, response) = try await URLSession.shared.data(from: url)
        #expect((response as? HTTPURLResponse)?.statusCode == 200 && body == data)
        let downloaded = dir.appending(path: "download")
        try await service.download(bucket, key: key, to: downloaded)
        #expect(try Data(contentsOf: downloaded) == data)
    } catch {
        try await service.delete(bucket, keys: [key])
        throw error
    }
    try await service.delete(bucket, keys: [key])
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["SKEEL_AWS_STORAGE_CLASS_TEST"] == "1"))
func liveAWSStorageClassChange() async throws {
    let env = ProcessInfo.processInfo.environment
    guard let bucket = env["SKEEL_AWS_BUCKET"], !bucket.isEmpty, let access = env["AWS_ACCESS_KEY_ID"],
          let secret = env["AWS_SECRET_ACCESS_KEY"] else { throw SkeelError("Missing storage class test credentials or bucket.") }
    let profile = Connection(name: "Storage class test", region: env["AWS_REGION"] ?? "us-east-1", accessKeyID: access, bucketFilter: bucket)
    let service = try S3Service(profile: profile, secret: secret)
    let client = await service.client
    let key = "skeel-verification/" + UUID().uuidString + "/class #1.txt"
    let original = try await client.putObject(input: .init(body: .data(Data("Storage class test".utf8)), bucket: bucket,
        contentType: "text/plain", ifNoneMatch: "*", key: key, metadata: ["project": "skeel"]))
    var versions: [String?] = [original.versionId]
    func cleanUp() async throws {
        for version in Set(versions) { _ = try await client.deleteObject(input: .init(bucket: bucket, key: key, versionId: version)) }
    }
    do {
        var item = ObjectInfo(key: key)
        for target in [ObjectStorageClass.intelligentTiering, .standard] {
            let preserve = target == .intelligentTiering
            try await service.changeStorageClass(bucket, item: item, to: target, preserveMetadata: preserve, preserveTags: preserve)
            let head = try await client.headObject(input: .init(bucket: bucket, key: key))
            versions.append(head.versionId)
            item.storageClass = head.storageClass?.rawValue ?? "STANDARD"
            #expect(item.storageClass == target.rawValue)
            #expect(head.metadata?["project"] == (preserve ? "skeel" : nil))
        }
    } catch {
        try await cleanUp()
        throw error
    }
    try await cleanUp()
}

/// The fixture must consist of the four disposable keys created by the migration verification run.
@Test(.enabled(if: ProcessInfo.processInfo.environment["SKEEL_AWS_RESTORE_PROBE"] == "1"))
func liveAWSRestoreSubmission() async throws {
    let env = ProcessInfo.processInfo.environment
    guard let bucket = env["SKEEL_AWS_BUCKET"], let prefix = env["SKEEL_AWS_RESTORE_PREFIX"],
          prefix.hasPrefix("skeel-verification/"), prefix.hasSuffix("/"),
          let access = env["AWS_ACCESS_KEY_ID"], let secret = env["AWS_SECRET_ACCESS_KEY"] else {
        throw SkeelError("Missing disposable archive fixture configuration.")
    }
    let profile = Connection(name: "Archive fixture", region: env["AWS_REGION"] ?? "us-east-1", accessKeyID: access, bucketFilter: bucket)
    let service = try S3Service(profile: profile, secret: secret)
    let scan = try await service.scanForRestore([ObjectInfo(key: prefix)], bucket: bucket) { _ in }
    let expected = Set(["flexible-bulk.txt", "flexible-expedited.txt", "deep-bulk.txt"])
    guard Set(scan.items.map(\.name)) == expected, scan.skipped == 1 else {
        throw SkeelError("The folder scan did not match the disposable fixture manifest.")
    }
    #expect(scan.items.contains { $0.archive.deep })
    for row in scan.items.sorted(by: { $0.name < $1.name }) {
        let tier: RestoreTier = row.name == "flexible-expedited.txt" ? .expedited : .bulk
        do {
            let result = try await service.restoreObject(bucket, item: row, tier: tier, days: RestoreDays()!)
            print("AWS restore fixture", row.name, String(describing: result))
            #expect(result == .started || result == .alreadyInProgress)
        } catch {
            Issue.record("AWS restore fixture \(row.name): \(describeError(error))")
        }
    }
}

/// Resumable verification of server-side restores. Submissions are made by a separate test.
/// Use a directory unique to the fixture. The marker prevents resubmission or re-adding completed groups.
@Test(.enabled(if: ProcessInfo.processInfo.environment["SKEEL_AWS_WATCH_PROBE"] == "1"))
func liveAWSRestoreWatcher() async throws {
    let env = ProcessInfo.processInfo.environment
    guard let bucket = env["SKEEL_AWS_BUCKET"], let prefix = env["SKEEL_AWS_RESTORE_PREFIX"],
          prefix.hasPrefix("skeel-verification/"), prefix.hasSuffix("/"), let directory = env["SKEEL_AWS_RESTORE_DIRECTORY"],
          let access = env["AWS_ACCESS_KEY_ID"], let secret = env["AWS_SECRET_ACCESS_KEY"] else {
        throw SkeelError("Missing archive verification configuration.")
    }
    let root = URL(fileURLWithPath: directory)
    let settings = root.appending(path: "initialized.txt")
    let completed = root.appending(path: "completed.txt")
    let profile = Connection(id: "live-fixture", name: "Archive fixture", region: env["AWS_REGION"] ?? "us-east-1", accessKeyID: access, bucketFilter: bucket)
    let service = try S3Service(profile: profile, secret: secret)
    let watcher = RestoreWatcher(directory: root)
    let location = Location(profile.id, bucket, prefix)
    let names = ["flexible-expedited.txt", "flexible-bulk.txt", "deep-bulk.txt"]
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    if FileManager.default.fileExists(atPath: settings.path) {
        guard try String(contentsOf: settings, encoding: .utf8) == bucket + "/" + prefix else { throw SkeelError("Watcher belongs to another fixture.") }
    } else {
        let bulkID = UUID(), fastID = UUID()
        for name in names {
            let item = ObjectInfo(key: prefix + name, storageClass: name.hasPrefix("deep") ? "DEEP_ARCHIVE" : "GLACIER")
            let fast = name.contains("expedited")
            try await watcher.record(id: fast ? fastID : bulkID, location: location, title: fast ? "Expedited object" : "Bulk folder",
                                     tier: fast ? .expedited : .bulk, item: item)
        }
        try await watcher.seal(fastID)
        try await watcher.seal(bulkID)
        try (bucket + "/" + prefix).write(to: settings, atomically: true, encoding: .utf8)
    }
    let ready = try await watcher.poll(force: false) { location, key in
        try await service.head(location.bucket, key).restore
    }
    for group in ready {
        print("AWS finished restore group", group.title, "objects", group.total, "expiry", String(describing: group.lastExpiry))
    }
    let pending = try await watcher.pending()
    let pendingKeys = Set(pending.flatMap(\.remaining))
    for name in names where !pendingKeys.contains(prefix + name) {
        let marker = root.appending(path: name + ".verified")
        if FileManager.default.fileExists(atPath: marker.path) { continue }
        let key = prefix + name
        let info = try await service.head(bucket, key)
        guard case .restored(let expiry) = info.restore else { throw SkeelError("Missing restored-copy expiry for " + name) }
        let file = root.appending(path: name + ".download")
        defer { try? FileManager.default.removeItem(at: file) }
        try await service.download(bucket, key: key, to: file)
        guard try Data(contentsOf: file) == Data("Skeel disposable Glacier integration fixture.\n".utf8) else {
            throw SkeelError("Restored object content differs for " + name)
        }
        try expiry.formatted(.iso8601).write(to: marker, atomically: true, encoding: .utf8)
    }
    if pendingKeys.isEmpty {
        try Date.now.formatted(.iso8601).write(to: completed, atomically: true, encoding: .utf8)
    }
    print("Remaining live AWS objects:", pendingKeys.count)
}
