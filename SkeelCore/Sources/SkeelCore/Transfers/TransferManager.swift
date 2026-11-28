import Foundation

public struct Transfer: Identifiable, Sendable {
    public enum Status: String, Sendable { case queued, running, cancelling, cancelled, failed, done }
    public let id: UUID
    public enum Kind: String, Sendable { case upload, download, copy, move, delete, restore, storageClass }
    public let kind: Kind
    public let title: String
    public let objectCount: Int?
    public let source: Location?
    public let selection: [ObjectInfo]
    public var status: Status = .queued
    public var fraction: Double = 0
    public var error: String?
    public let file: URL?
    public var started: Date?
}

public actor TransferManager {
    public typealias Work = @Sendable (@escaping TransferProgress) async throws -> Void
    private let limit: Int
    private var rows = [Transfer]()
    private var work = [UUID: Work]()
    private var tasks = [UUID: Task<Void, Never>]()
    private var emitted = [UUID: Date]()
    private var listeners = [UUID: AsyncStream<[Transfer]>.Continuation]()
    public init(limit: Int = 3) { self.limit = max(1, limit) }
    public func updates() -> AsyncStream<[Transfer]> {
        let id = UUID()
        let (stream, sink) = AsyncStream<[Transfer]>.makeStream(bufferingPolicy: .bufferingNewest(1))
        listeners[id] = sink
        sink.yield(rows)
        sink.onTermination = { _ in Task { await self.removeListener(id) } }
        return stream
    }
    private func removeListener(_ id: UUID) { listeners[id] = nil }
    private func publish() { for listener in listeners.values { listener.yield(rows) } }
    public func enqueue(_ title: String, kind: Transfer.Kind, file: URL? = nil, objectCount: Int? = nil, source: Location? = nil, selection: [ObjectInfo] = [], work operation: @escaping Work) {
        let id = UUID()
        rows.append(Transfer(id: id, kind: kind, title: title, objectCount: objectCount, source: source, selection: selection, file: file))
        work[id] = operation
        publish()
        schedule()
    }
    public func cancel(_ id: UUID) {
        guard let index = rows.firstIndex(where: { $0.id == id }) else { return }
        switch rows[index].status {
        case .queued: rows[index].status = .cancelled
        case .running: rows[index].status = .cancelling; tasks[id]?.cancel()
        default: return
        }
        publish()
    }
    public func retry(_ id: UUID) {
        guard let i = rows.firstIndex(where: { $0.id == id }), [.cancelled,.failed].contains(rows[i].status) else { return }
        rows[i].status = .queued
        rows[i].error = nil
        rows[i].fraction = 0
        publish()
        schedule()
    }
    public func clearFinished() {
        for row in rows where [.done,.cancelled].contains(row.status) { work[row.id] = nil }
        rows.removeAll { [.done,.cancelled].contains($0.status) }
        publish()
    }
    private func schedule() {
        while tasks.count < limit, let index = rows.firstIndex(where: { $0.status == .queued }) {
            let id = rows[index].id
            guard let operation = work[id] else { return }
            rows[index].status = .running
            rows[index].started = .now
            tasks[id] = Task {
                do {
                    try Task.checkCancellation()
                    try await operation { value in await self.report(id, value) }
                    finish(id, error: nil)
                } catch { finish(id, error: error) }
            }
        }
        publish()
    }
    private func report(_ id: UUID, _ fraction: Double) {
        guard Date.now.timeIntervalSince(emitted[id] ?? .distantPast) >= 0.25,
              let i = rows.firstIndex(where: { $0.id == id }) else { return }
        rows[i].fraction = min(1, max(0, fraction))
        emitted[id] = .now
        publish()
    }
    private func finish(_ id: UUID, error: (any Error)?) {
        guard let i = rows.firstIndex(where: { $0.id == id }) else { return }
        if let error {
            rows[i].status = Task.isCancelled || error is CancellationError ? .cancelled : .failed
            rows[i].error = describeError(error)
        } else {
            rows[i].status = .done
            rows[i].fraction = 1
            work[id] = nil
        }
        tasks[id] = nil
        emitted[id] = nil
        schedule()
    }
}
