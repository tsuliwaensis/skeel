import Foundation
import Testing
@testable import SkeelCore

private actor Gate {
    private var open = false
    private var continuations = [CheckedContinuation<Void, Never>]()
    func wait() async {
        if open { return }
        await withCheckedContinuation { continuations.append($0) }
    }
    func release() {
        open = true
        for waiter in continuations { waiter.resume() }
        continuations.removeAll()
    }
}
private actor Attempts {
    var count = 0
    func failOnce() throws {
        count += 1
        if count == 1 { throw SkeelError("Retry fixture") }
    }
}
@Test(.timeLimit(.minutes(1))) func transferLimitRetryAndCancellation() async throws {
    let manager = TransferManager(limit: 1)
    let gate = Gate(), attempts = Attempts()
    let updates = await manager.updates()
    await manager.enqueue("first", kind: .upload) { _ in await gate.wait() }
    await manager.enqueue("second", kind: .download) { _ in try await attempts.failOnce() }
    var iterator = updates.makeAsyncIterator()
    let initial = await iterator.next() ?? []
    #expect(initial.map(\.status) == [.running,.queued])
    let id = try #require(initial.last?.id)
    await manager.cancel(id)
    let cancelled = await iterator.next()
    #expect(cancelled?.last?.status == .cancelled)
    await manager.retry(id)
    await gate.release()
    while let rows = await iterator.next() {
        if rows.last?.status == .failed { break }
    }
    await manager.retry(id)
    while let rows = await iterator.next() {
        if rows.allSatisfy({ $0.status == .done }) { break }
    }
    #expect(await attempts.count == 2)
    await manager.clearFinished()
    #expect(await iterator.next()?.isEmpty == true)
}
