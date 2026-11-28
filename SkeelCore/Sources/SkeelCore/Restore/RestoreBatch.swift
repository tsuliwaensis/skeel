import Foundation

public struct RestoreScan: Sendable {
    public var items = [ObjectInfo]()
    public var skipped = 0
    public var restoring = 0
    public var extensions = 0
    public var bytes = 0
    public init() {}
    mutating func add(_ item: ObjectInfo) {
        guard item.archive != .none else { skipped += 1; return }
        if item.restore == .inProgress { restoring += 1; return }
        if case .restored = item.restore { extensions += 1 }
        items.append(item)
        bytes += item.size
    }
}
extension S3Service {
    public func scanForRestore(_ selection: [ObjectInfo], bucket: String, counting: @Sendable (Int) async -> Void) async throws -> RestoreScan {
        let explicitKeys = Set(selection.filter { !$0.isFolder }.map(\.key))
        let entries = try await contents(selection, bucket: bucket).filter { !$0.isFolder }
        var scan = RestoreScan()
        for start in stride(from: 0, to: entries.count, by: 12) {
            try Task.checkCancellation()
            let end = min(start + 12, entries.count)
            let batch = entries[start..<end]
            try await withThrowingTaskGroup(of: ObjectInfo.self) { group in
                for entry in batch {
                    group.addTask {
                        var row = entry
                        if explicitKeys.contains(row.key) || self.profile.provider == .custom || row.storageClass == "INTELLIGENT_TIERING" {
                            let metadata = try await self.head(bucket, row.key)
                            row.archive = metadata.archive
                            row.restore = metadata.restore
                        }
                        return row
                    }
                }
                for try await row in group { scan.add(row) }
            }
            await counting(end)
        }
        return scan
    }
}

/// A retry resumes with the remaining objects, including objects whose earlier request failed.
public actor RestoreBatch {
    private var remaining: [String: ObjectInfo]
    private let service: S3Service
    private let watcher: RestoreWatcher
    private let location: Location
    private let title: String
    private let tier: RestoreTier
    private let days: RestoreDays

    public init(items: [ObjectInfo], service: S3Service, watcher: RestoreWatcher, location: Location, title: String, tier: RestoreTier, days: RestoreDays) {
        remaining = Dictionary(items.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        self.service = service
        self.watcher = watcher
        self.location = location
        self.title = title
        self.tier = tier
        self.days = days
    }
    public func run(progress: @escaping TransferProgress) async throws {
        let batch = Array(remaining.values)
        let groupID = UUID()
        var errors = [String]()
        var count = 0
        do {
            for start in stride(from: 0, to: batch.count, by: 12) {
                try Task.checkCancellation()
                await withTaskGroup(of: (String, String?).self) { group in
                    for row in batch[start..<min(batch.count, start + 12)] {
                        group.addTask { [service, watcher, location, title, tier, days] in
                            do {
                                try Task.checkCancellation()
                                let outcome = try await service.restoreObject(location.bucket, item: row, tier: tier, days: days)
                                if outcome != .extended {
                                    try await watcher.record(id: groupID, location: location, title: title, tier: tier, item: row,
                                                             startedHere: outcome == .started)
                                }
                                return (row.key, nil)
                            } catch { return (row.key, describeError(error)) }
                        }
                    }
                    for await (key, error) in group {
                        if let error { errors.append(key + " — " + error) } else { remaining[key] = nil }
                        count += 1
                        await progress(Double(count) / Double(batch.count))
                    }
                }
            }
        } catch { try await watcher.seal(groupID); throw error }
        try await watcher.seal(groupID)
        try Task.checkCancellation()
        if !errors.isEmpty { throw SkeelError(errors.joined(separator: "\n")) }
    }
}
