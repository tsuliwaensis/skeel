import AWSS3
import AWSClientRuntime
import ClientRuntime
import Foundation

public struct BucketEntry: Identifiable, Hashable, Sendable {
    public var id: String { name }
    public let name: String
    public let timestamp: Date?

    public init(name: String, timestamp: Date? = nil) {
        self.name = name
        self.timestamp = timestamp
    }
}

extension S3Service {
    public func bucketListing(includeScopedDates: Bool = false) async throws -> [BucketEntry] {
        let scoped = profile.buckets.map { BucketEntry(name: $0) }
        if !scoped.isEmpty && !includeScopedDates { return scoped }
        var entries = [String: BucketEntry]()
        var token: String?
        do {
            repeat {
                try Task.checkCancellation()
                let page = try await client.listBuckets(input: .init(continuationToken: token, maxBuckets: 1000))
                for bucket in page.buckets ?? [] {
                    if let name = bucket.name { entries[name] = BucketEntry(name: name, timestamp: bucket.creationDate) }
                }
                token = page.continuationToken
            } while token != nil
        } catch let error as AWSServiceError where error.errorCode == "AccessDenied" && !scoped.isEmpty {
            return scoped
        }
        if !scoped.isEmpty { return scoped.map { entries[$0.name] ?? $0 } }
        return entries.values.sorted { $0.name < $1.name }
    }

    public func createBucket(_ name: String) async throws {
        guard name.range(of: #"^[a-z0-9][a-z0-9.-]{1,61}[a-z0-9]$"#, options: .regularExpression) != nil,
              !name.contains("..") else {
            throw SkeelError("Use 3–63 lowercase letters, digits, periods, or hyphens. Start and end with a letter or digit and avoid adjacent periods.")
        }
        var input = CreateBucketInput(bucket: name)
        if profile.region == "us-east-1" {
            // Recreating an owned bucket in this region can reset its ACL.
            do {
                _ = try await client.headBucket(input: .init(bucket: name))
                throw SkeelError("A bucket named “\(name)” already exists.")
            } catch let error as HTTPError where error.httpResponse.statusCode == .notFound {}
        } else {
            input.createBucketConfiguration = .init(locationConstraint: .init(rawValue: profile.region))
        }
        _ = try await client.createBucket(input: input)
    }
}
