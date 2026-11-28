import Foundation

/// Preserve the complete source tree until all copies for this folder have succeeded.
/// Keep the manifest across retries so a changed source cannot be deleted by a later attempt.
public actor FolderTransfer {
    let source: S3Service
    let destination: S3Service
    let bucket: String
    let target: String
    let keys: [(String, String)]
    let move: Bool
    private var copied = Set<Int>()
    private var tags = [Int: String]()
    private var removed = Set<Int>()

    public init(source: S3Service, bucket: String, destination: S3Service, target: String, keys: [(String, String)], move: Bool) {
        self.source = source
        self.destination = destination
        self.bucket = bucket
        self.target = target
        self.keys = keys
        self.move = move
    }
    public func run(progress: @escaping TransferProgress) async throws {
        let total = Double(max(1, keys.count)) * (move ? 2 : 1)
        for (index, pair) in keys.enumerated() where !copied.contains(index) {
            try Task.checkCancellation()
            tags[index] = try await source.copy(bucket, key: pair.0, to: destination, bucket: target, key: pair.1, move: false) {
                await progress((Double(index) + $0) / total)
            }
            copied.insert(index)
        }
        if move {
            guard tags.count == keys.count else { throw SkeelError("The server did not identify all copied versions. The source folder was kept.") }
            for index in keys.indices.reversed() where !removed.contains(index) {
                try Task.checkCancellation()
                try await source.removeCopiedObject(bucket: bucket, key: keys[index].0, eTag: tags[index])
                removed.insert(index)
                await progress(Double(copied.count + removed.count) / total)
            }
        }
    }
}
