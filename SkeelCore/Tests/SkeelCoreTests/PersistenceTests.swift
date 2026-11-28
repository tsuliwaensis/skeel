import Foundation
import Synchronization
import Testing
@testable import SkeelCore

private final class Vault: SecretStorage {
    let items = Mutex<[String: Data]>([:])
    func read(service: String, account: String) throws -> Data? { items.withLock { $0[service + account] } }
    func write(_ data: Data, service: String, account: String) throws { items.withLock { $0[service + account] = data } }
}
@Test func savedCustomProfilesStayPrivateWhenAWSConnectionsChange() async throws {
    let dir = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let custom = Connection(name: "Existing endpoint", provider: .custom, endpoint: "http://localhost", accessKeyID: "id")
    let aws = Connection(name: "AWS", accessKeyID: "id")
    let file = dir.appending(path: "connections.json")
    try JSONEncoder().encode([custom]).write(to: file)
    let vault = Vault()
    try vault.write(JSONEncoder().encode([custom.id: "saved"]), service: ConnectionStore.service, account: ConnectionStore.account)
    let store = ConnectionStore(directory: dir, vault: vault)
    #expect(try await store.load().isEmpty)
    await #expect(throws: SkeelError.self) { try await store.save(custom, secret: "new") }
    #expect(throws: SkeelError.self) { try S3Service(profile: custom, secret: "saved") }
    try await store.save(aws, secret: "test")
    #expect(try await store.load() == [aws])
    try await store.remove(aws.id)
    #expect(try JSONDecoder().decode([Connection].self, from: Data(contentsOf: file)) == [custom])
    #expect(try await store.secret(for: custom.id) == "saved")
}

@Test func watcherResumesAndGroupsNotifications() async throws {
    let dir = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let id = UUID(), loc = Location("id","bucket")
    let first = RestoreWatcher(directory: dir)
    for n in 0..<20 {
        try await first.record(id: id, location: loc, title: "folder/", tier: .bulk, item: ObjectInfo(key: "folder/\(n)", storageClass: "DEEP_ARCHIVE"))
    }
    try await first.seal(id)
    let restarted = RestoreWatcher(directory: dir)
    let sampled = try await restarted.poll(force: false) { _,_ in .notArchived }
    #expect(sampled.isEmpty)
    #expect(try await restarted.pending().first?.remaining.count == 4)
    let groups = try await restarted.poll(force: true) { _,_ in .notArchived }
    #expect(groups.count == 1 && groups.first?.total == 20)
    #expect(try await restarted.pending().isEmpty)
    #expect(RestoreWatcher.interval(.expedited) == 60)
}

@Test func estimatesFollowEachObjectAcrossRestarts() async throws {
    let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let watcher = RestoreWatcher(directory: directory)
    let id = UUID(), location = Location("connection", "bucket")
    for (key, storage, startedHere) in [("fast", "GLACIER", true), ("slow", "DEEP_ARCHIVE", true), ("external", "GLACIER", false)] {
        try await watcher.record(id: id, location: location, title: "Archives", tier: .bulk,
                                 item: ObjectInfo(key: key, storageClass: storage), startedHere: startedHere)
    }
    let restarted = RestoreWatcher(directory: directory)
    let groups = try await restarted.pending()
    let group = try #require(groups.first)
    let fast = try #require(group.estimatedReady(for: "fast"))
    let slow = try #require(group.estimatedReady(for: "slow"))
    #expect(abs(slow.timeIntervalSince(fast) - 36 * 3600) < 5)
    #expect(group.estimatedReady(for: "external") == nil)
    #expect(group.estimatedReady(for: "unrelated") == nil)

    var legacy = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(group)) as? [String: Any])
    legacy.removeValue(forKey: "estimatesByKey")
    let decoded = try JSONDecoder().decode(RestoreGroup.self, from: JSONSerialization.data(withJSONObject: legacy))
    #expect(decoded.estimatedReady(for: "fast") == group.expected)
}

@Test func restoreSelectionTotals() {
    var scan = RestoreScan()
    scan.add(ObjectInfo(key: "ordinary"))
    scan.add(ObjectInfo(key: "deep", size: 42, storageClass: "DEEP_ARCHIVE"))
    scan.add(ObjectInfo(key: "ongoing", size: 6, storageClass: "GLACIER", restore: .inProgress))
    scan.add(ObjectInfo(key: "ready", size: 7, storageClass: "GLACIER", restore: .restored(.distantFuture)))
    #expect(scan.items.count == 2 && scan.bytes == 49 && scan.skipped == 1 && scan.extensions == 1 && scan.restoring == 1)
}
