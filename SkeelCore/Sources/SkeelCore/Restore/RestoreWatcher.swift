import Foundation

public struct RestoreGroup: Identifiable, Codable, Sendable {
    public var id: UUID
    public var location: Location
    public var title: String
    public var tier: RestoreTier
    public var requested: Date
    public var expected: Date
    public var remaining: Set<String>
    public var total: Int
    public var nextCheck: Date
    public var sealed: Bool
    public var lastExpiry: Date?
    // Older records only contain the estimate for the whole group.
    fileprivate var estimatesByKey: [String: Date]?

    public func estimatedReady(for key: String) -> Date? {
        guard remaining.contains(key) else { return nil }
        if let estimatesByKey { return estimatesByKey[key] }
        return expected
    }
}

public actor RestoreWatcher {
    private let file: URL
    private var groups: [RestoreGroup]?
    public init(directory: URL = ConnectionStore.support) { file = directory.appending(path: "restores.json") }
    private func read() throws -> [RestoreGroup] {
        if let groups { return groups }
        var loaded = try FileManager.default.fileExists(atPath: file.path)
            ? JSONDecoder().decode([RestoreGroup].self, from: Data(contentsOf: file)) : []
        // After a restart no submitter is still adding members.
        for i in loaded.indices { loaded[i].sealed = true }
        groups = loaded
        return loaded
    }
    private func save(_ values: [RestoreGroup]) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(values).write(to: file, options: .atomic)
        groups = values
    }
    public func record(id: UUID, location: Location, title: String, tier: RestoreTier, item: ObjectInfo, startedHere: Bool = true) throws {
        var values = try read()
        let now = Date.now
        let expected = now.addingTimeInterval(tier.waitHours(deep: item.archive.deep) * 3600)
        if let i = values.firstIndex(where: { $0.id == id }) {
            if values[i].remaining.insert(item.key).inserted { values[i].total += 1 }
            if startedHere { values[i].estimatesByKey?[item.key] = expected }
            values[i].expected = max(values[i].expected, expected)
        } else {
            values.append(.init(id: id, location: location, title: title, tier: tier, requested: now,
                                expected: expected, remaining: [item.key], total: 1, nextCheck: now, sealed: false,
                                estimatesByKey: startedHere ? [item.key: expected] : [:]))
        }
        try save(values)
    }
    public func seal(_ id: UUID) throws {
        var values = try read()
        if let i = values.firstIndex(where: { $0.id == id }) { values[i].sealed = true; try save(values) }
    }
    public func pending() throws -> [RestoreGroup] { try read() }
    public static func interval(_ tier: RestoreTier) -> TimeInterval { tier == .expedited ? 60 : 15 * 60 }
    public func poll(force: Bool, lookup: @Sendable (Location, String) async throws -> RestoreState) async throws -> [RestoreGroup] {
        let now = Date.now
        var completed = [RestoreGroup]()
        for group in try read() where group.sealed && (force || group.nextCheck <= now) {
            try Task.checkCancellation()
            let keys = group.remaining.sorted()
            let sample = force || now >= group.expected ? keys[...] : keys.prefix(16)
            var ready = Set<String>()
            var expiry = group.lastExpiry
            for key in sample {
                try Task.checkCancellation()
                switch try? await lookup(group.location, key) {
                case .restored(let date): ready.insert(key); expiry = date
                case .notArchived: ready.insert(key)
                default: break
                }
            }
            var values = try read()
            guard let i = values.firstIndex(where: { $0.id == group.id }) else { continue }
            values[i].remaining.subtract(ready)
            for key in ready { values[i].estimatesByKey?.removeValue(forKey: key) }
            values[i].lastExpiry = expiry
            values[i].nextCheck = now.addingTimeInterval(Self.interval(group.tier))
            if values[i].remaining.isEmpty { completed.append(values.remove(at: i)) }
            try save(values)
        }
        return completed
    }
}
