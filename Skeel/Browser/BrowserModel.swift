import SwiftUI
import SkeelCore
import UserNotifications
import OSLog

enum BrowserSheet: Identifiable {
    case storageClass(ObjectInfo, Location), presign(ObjectInfo, Location)
    case connection(Connection), info(ObjectInfo, edit: Bool), copy([ObjectInfo], move: Bool), restore([ObjectInfo])
    case newBucket(Connection), newFolder, delete([ObjectInfo], Location), preview(ObjectInfo), remove(Connection)
    var id: String { String(describing: self) }
}

@Observable @MainActor
final class BrowserModel {
    private(set) var profiles = [Connection]()
    var location: Location?
    var sidebarLocation: Location? {
        get { location.map { Location($0.connection, $0.bucket) } }
        set {
            // The sidebar represents a bucket, even while its detail shows a nested prefix.
            if let newValue, newValue != sidebarLocation { navigate(newValue) }
        }
    }
    var buckets = [BucketEntry]()
    var currentProfile: Connection? { profiles.first { $0.id == location?.connection } }
    var bucketSort: [KeyPathComparator<BucketEntry>] {
        didSet { bucketSortPreference.write(bucketSort, to: preferences) }
    }
    var visibleBuckets: [BucketEntry] {
        let matches = filter.isEmpty ? buckets : buckets.filter { $0.name.localizedCaseInsensitiveContains(filter) }
        return matches.sorted(using: bucketSort)
    }
    var children = [String: [ObjectInfo]]()
    var expanded = Set<String>()
    var folderSizes = [String: Int]()
    var selected = Set<String>()
    var renamingKey: String?
    var filter = ""
    var sort: [KeyPathComparator<ObjectInfo>] {
        didSet { objectSortPreference.write(sort, to: preferences) }
    }
    var sortColumn: ObjectSortColumn {
        get { ObjectSortColumn.allCases.first { $0.comparator.keyPath == sort.first?.keyPath } ?? .name }
        set {
            guard newValue != sortColumn else { return }
            sort = [newValue.comparator] + sort.filter { $0.keyPath != newValue.comparator.keyPath }
        }
    }
    var loading = false
    var sheet: BrowserSheet?
    var sheetAfterDismissal: BrowserSheet?
    var message: String?
    var banner: String?
    var queueOpen = false
    var transfers = [Transfer]()
    var pendingRestores = [RestoreGroup]()
    var back = [Location]()
    var forward = [Location]()
    let store = ConnectionStore()
    let manager = TransferManager()
    let watcher = RestoreWatcher()
    @ObservationIgnored private var clients = [String: S3Service]()
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var started = false
    @ObservationIgnored private var startRestoreMonitoringOnConnection = false
    @ObservationIgnored private var preferences: UserDefaults? = .standard

    init(profiles: [Connection] = [], preferences: UserDefaults? = .standard) {
        self.profiles = profiles
        self.preferences = preferences
        sort = objectSortPreference.read(preferences)
        bucketSort = bucketSortPreference.read(preferences)
    }

    var launchLocation: Location? {
        guard preferences?.bool(forKey: rememberPreviousConnectionKey) == true,
              let data = preferences?.data(forKey: "location"),
              let previous = try? JSONDecoder().decode(Location.self, from: data),
              profiles.contains(where: { $0.id == previous.connection }) else { return nil }
        return previous
    }

    func start() async {
        #if DEBUG
        if !started, let bucket = ProcessInfo.processInfo.environment["SKEEL_UI_BUCKET"],
           bucket.range(of: #"^skeel-ui-studio-[0-9a-f]{8}$"#, options: .regularExpression) != nil {
            started = true
            preferences = nil
            do {
                let bucketScene = ProcessInfo.processInfo.environment["SKEEL_UI_BUCKET_SCENE"] == "1"
                let service = try S3Service.browserFixture(bucket: bucket, scoped: !bucketScene)
                let profile = service.profile
                clients[profile.id] = service
                profiles = [profile]
                navigate(Location(profile.id, bucketScene ? "" : bucket))
                Task { await observeQueue() }
            } catch { report(error) }
            return
        }
        #endif
        guard !started, NSClassFromString("XCTestCase") == nil,
              ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        started = true
        startRestoreMonitoringOnConnection = true
        do {
            profiles = try await store.load()
            if let launchLocation { navigate(launchLocation) }
        } catch { report(error) }
        Task { await observeQueue() }
    }
    func service(_ id: String) async throws -> S3Service {
        if let cached = clients[id] { return cached }
        guard let profile = profiles.first(where: { $0.id == id }) else { throw SkeelError("Choose a saved connection.") }
        let secret = try await store.secret(for: id)
        guard profiles.contains(profile) else { throw CancellationError() }
        if let cached = clients[id] { return cached }
        let result = try S3Service(profile: profile, secret: secret)
        clients[id] = result
        return result
    }
    func save(_ profile: Connection, secret: String) async throws {
        try await store.save(profile, secret: secret)
        clients[profile.id] = nil
        profiles = try await store.load()
        navigate(Location(profile.id))
    }
    func createBucket(_ name: String, in profile: Connection) async throws {
        guard !buckets.contains(where: { $0.name == name }) else { throw SkeelError("A bucket named “\(name)” already exists.") }
        let client = try await service(profile.id)
        try await client.createBucket(name)
        if var current = profiles.first(where: { $0.id == profile.id }), !current.buckets.isEmpty, !current.buckets.contains(name) {
            current.bucketFilter = (current.buckets + [name]).joined(separator: ", ")
            do {
                try await store.save(current, secret: "")
                clients[profile.id] = nil
                profiles = try await store.load()
            } catch {
                message = "Bucket “\(name)” was created, but its name could not be saved to the connection. " + describeError(error)
            }
        }
        if location?.connection == profile.id { refresh() }
        banner = "Created “\(name)”"
    }
    func remove(_ profile: Connection) async throws {
        try await store.remove(profile.id)
        profiles = try await store.load()
        clients[profile.id] = nil
        back.removeAll { $0.connection == profile.id }
        forward.removeAll { $0.connection == profile.id }
        if location?.connection == profile.id {
            location = nil
            preferences?.removeObject(forKey: "location")
            refresh()
        }
    }
    func navigate(_ next: Location, history: Bool = true) {
        if history, let location, location != next { back.append(location); forward.removeAll() }
        if location?.connection != next.connection { buckets = [] }
        if location != next {
            renamingKey = nil
            children = [:]
            expanded = []
            selected = []
        }
        location = next
        if startRestoreMonitoringOnConnection {
            startRestoreMonitoringOnConnection = false
            Task { await observeRestores() }
        }
        preferences?.set(try? JSONEncoder().encode(next), forKey: "location")
        filter = ""
        refresh()
    }
    func goBack() {
        guard let previous = back.popLast(), let location else { return }
        forward.append(location)
        navigate(previous, history: false)
    }
    func goForward() {
        guard let next = forward.popLast(), let location else { return }
        back.append(location)
        navigate(next, history: false)
    }
    func refresh() {
        loadTask?.cancel()
        generation = UUID()
        folderSizes = [:]
        guard let location else {
            buckets = []
            children = [:]
            selected = []
            expanded = []
            loading = false
            return
        }
        let foldersToReload = expanded
        children = children.filter { $0.key == location.prefix || foldersToReload.contains($0.key) }
        loading = location.bucket.isEmpty ? buckets.isEmpty : children[location.prefix] == nil
        let revision = generation
        loadTask = Task {
            defer { if generation == revision { loading = false } }
            do {
                let service = try await service(location.connection)
                let listing = try await service.bucketListing(includeScopedDates: location.bucket.isEmpty)
                try Task.checkCancellation()
                buckets = listing
                if !location.bucket.isEmpty {
                    if let pending = try? await watcher.pending(), generation == revision { pendingRestores = pending }
                    try await loadPrefix(location.prefix, at: location, service: service, revision: revision, foldersToReload: foldersToReload)
                    if generation == revision, !selected.isEmpty { selected.formIntersection(rows.map(\.key)) }
                }
            } catch { if generation == revision { report(error) } }
        }
    }
    private func loadPrefix(_ prefix: String, at location: Location, service: S3Service, revision: UUID, foldersToReload: Set<String>) async throws {
        let list = try await service.list(location.bucket, prefix: prefix)
        guard generation == revision else { return }
        let oldFolders = (children[prefix] ?? []).filter(\.isFolder).map(\.key)
        if !oldFolders.isEmpty {
            let removed = Set(oldFolders).subtracting(list.lazy.filter(\.isFolder).map(\.key))
            for key in removed {
                expanded = expanded.filter { !$0.hasPrefix(key) }
                children = children.filter { !$0.key.hasPrefix(key) }
            }
        }
        children[prefix] = list
        loading = false
        for folder in list where foldersToReload.contains(folder.key) && expanded.contains(folder.key) {
            try Task.checkCancellation()
            guard generation == revision else { return }
            try await loadPrefix(folder.key, at: location, service: service, revision: revision, foldersToReload: foldersToReload)
        }
        let files = list.enumerated().filter { !$0.element.isFolder }
        for start in stride(from: 0, to: files.count, by: 8) {
            guard !Task.isCancelled, generation == revision else { return }
            let batch = files[start..<min(start + 8, files.count)]
            let updates = await withTaskGroup(of: (Int, ObjectMetadata?).self) { group in
                for (index, row) in batch { group.addTask { (index, try? await service.head(location.bucket, row.key)) } }
                var results = [(Int, ObjectMetadata?)]()
                for await result in group { results.append(result) }
                return results
            }
            guard generation == revision else { return }
            for (i, metadata) in updates {
                guard let metadata, children[prefix]?.indices.contains(i) == true,
                      children[prefix]?[i].key == list[i].key else { continue }
                children[prefix]?[i].contentType = metadata.contentType ?? "application/octet-stream"
                children[prefix]?[i].storageClass = metadata.storageClass
                children[prefix]?[i].archive = metadata.archive
                children[prefix]?[i].restore = metadata.restore
            }
        }
    }
    func toggle(_ row: ObjectInfo) {
        guard let location else { return }
        if expanded.remove(row.key) != nil { return }
        expanded.insert(row.key)
        guard children[row.key] == nil else { return }
        children[row.key] = []
        let revision = generation
        Task {
            do { try await loadPrefix(row.key, at: location, service: service(location.connection), revision: revision, foldersToReload: expanded) }
            catch { if generation == revision { children[row.key] = nil; expanded.remove(row.key); report(error) } }
        }
    }
    var rows: [ObjectInfo] {
        guard let location else { return [] }
        var result = [ObjectInfo]()
        func append(_ prefix: String) {
            let siblings = (children[prefix] ?? []).sorted { left, right in
                if left.isFolder != right.isFolder { return left.isFolder }
                let comparison = sort.compare(left, right)
                return comparison == .orderedSame ? left.key < right.key : comparison == .orderedAscending
            }
            for row in siblings {
                if filter.isEmpty || row.name.localizedCaseInsensitiveContains(filter) { result.append(row) }
                if expanded.contains(row.key) { append(row.key) }
            }
        }
        append(location.prefix)
        return result
    }
    func selection(_ ids: Set<String>) -> [ObjectInfo] {
        guard !ids.isEmpty else { return [] }
        let picked = rows.filter { ids.contains($0.key) }
        let folders = picked.filter(\.isFolder)
        return picked.filter { row in !folders.contains { $0.key != row.key && row.key.hasPrefix($0.key) } }
    }
    func open(_ row: ObjectInfo) {
        guard var next = location else { return }
        if row.isFolder { next.prefix = row.key; navigate(next) }
        else if accessible([row]) { sheet = .preview(row) }
    }
    func accessible(_ rows: [ObjectInfo]) -> Bool {
        if rows.contains(where: { $0.restore == .inProgress }) { message = "Restore in progress."; return false }
        if rows.contains(where: { $0.restore == .archived }) { sheet = .restore(rows); return false }
        return true
    }
    func report(_ error: any Error) {
        if error is CancellationError || Task.isCancelled { return }
        let text = describeError(error)
        Logger(subsystem: "com.rhpt.skeel", category: "Browser").error("\(text, privacy: .private)")
        message = text
    }
    func run(_ operation: @escaping @MainActor () async throws -> Void) {
        Task { do { try await operation() } catch { report(error) } }
    }
    private func observeQueue() async {
        var completed = Set<UUID>()
        for await update in await manager.updates() {
            transfers = update
            for row in update where row.status == .done && completed.insert(row.id).inserted {
                banner = row.title + " completed"
                if Date.now.timeIntervalSince(row.started ?? .now) > 30 { await notify(row.title + " completed") }
                guard let location else { continue }
                if row.kind == .delete, let source = row.source,
                   source.connection != location.connection || source.bucket != location.bucket { continue }
                refresh()
            }
        }
    }
    func pendingRestore(for key: String) -> RestoreGroup? {
        guard let location else { return nil }
        return pendingRestores.first {
            $0.location.connection == location.connection && $0.location.bucket == location.bucket && $0.remaining.contains(key)
        }
    }

    private func observeRestores() async {
        var first = true
        while !Task.isCancelled {
            do {
                let before = try await watcher.pending()
                let finished = try await watcher.poll(force: first) { location, key in
                    try await self.service(location.connection).head(location.bucket, key).restore
                }
                pendingRestores = try await watcher.pending()
                if let location, before.contains(where: { group in
                    guard group.location.connection == location.connection, group.location.bucket == location.bucket else { return false }
                    let remaining = pendingRestores.first { $0.id == group.id }?.remaining.count ?? 0
                    return remaining < group.remaining.count
                }) { refresh() }
                for group in finished {
                    let text = group.total == 1 ? "\(group.title) is ready" + (group.lastExpiry.map { " until \($0.formatted(date: .abbreviated, time: .omitted))" } ?? "") : "\(group.title): \(group.total) objects ready"
                    banner = text
                    await notify(text)
                }
            } catch { report(error) }
            first = false
            try? await Task.sleep(for: .seconds(60))
        }
    }
    private func notify(_ text: String) async {
        let center = UNUserNotificationCenter.current()
        guard (try? await center.requestAuthorization(options: [.alert,.sound])) == true else { return }
        let content = UNMutableNotificationContent()
        content.title = "Skeel"
        content.body = text
        try? await center.add(.init(identifier: UUID().uuidString, content: content, trigger: nil))
    }
}
