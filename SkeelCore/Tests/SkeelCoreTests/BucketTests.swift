import Foundation
import SmithyHTTPAPI
import Synchronization
import Testing
@testable import SkeelCore

private final class BucketTransport: HTTPClient {
    var requests: [(HTTPMethodType, String)] { captured.withLock { $0 } }
    private let captured = Mutex([(HTTPMethodType, String)]())
    let owned: Bool
    let denyListing: Bool

    init(owned: Bool = false, denyListing: Bool = false) {
        self.owned = owned
        self.denyListing = denyListing
    }
    func send(request: HTTPRequest) async throws -> HTTPResponse {
        let body = try await request.body.readData()
        captured.withLock { $0.append((request.method, String(decoding: body ?? Data(), as: UTF8.self))) }
        var status = HTTPStatusCode.ok
        var xml = ""
        switch request.method {
        case .head: status = owned ? .ok : .notFound
        case .get:
            if denyListing {
                status = .forbidden
                xml = "<Error><Code>AccessDenied</Code></Error>"
            } else {
                let second = request.queryItems?.contains(where: { $0.name == "continuation-token" && $0.value == "next" }) == true
                let token = second ? "" : "<ContinuationToken>next</ContinuationToken>"
                let name = second ? "beta" : "alpha"
                xml = "<ListAllMyBucketsResult><Buckets><Bucket><Name>\(name)</Name><CreationDate>2026-01-01T00:00:00Z</CreationDate></Bucket></Buckets>\(token)</ListAllMyBucketsResult>"
            }
        default: break
        }
        return HTTPResponse(headers: .init(["Content-Type": "application/xml"]), statusCode: status, body: .data(Data(xml.utf8)))
    }
}

@Test func bucketListingPaginatesAndPreservesScopedConnections() async throws {
    let service = try await fixture(BucketTransport())
    let rows = try await service.bucketListing()
    #expect(rows.map(\.name) == ["alpha", "beta"])
    #expect(rows.allSatisfy { $0.timestamp != nil })
    let profile = Connection(name: "Fixture", accessKeyID: "fixture", bucketFilter: "beta, unlisted")
    let transport = BucketTransport()
    let scoped = try await fixture(transport, profile: profile)
    #expect(try await scoped.buckets() == ["beta", "unlisted"])
    #expect(transport.requests.isEmpty)
    let scopedRows = try await scoped.bucketListing(includeScopedDates: true)
    #expect(scopedRows.map(\.name) == ["beta", "unlisted"])
    #expect(scopedRows.first?.timestamp != nil && scopedRows.last?.timestamp == nil)
    let denied = try await fixture(BucketTransport(denyListing: true), profile: profile)
    #expect(try await denied.bucketListing(includeScopedDates: true) == profile.buckets.map { BucketEntry(name: $0) })
}

@Test func bucketCreationUsesConnectionRegionAndProtectsExistingBuckets() async throws {
    let east = BucketTransport()
    try await fixture(east).createBucket("new-bucket")
    #expect(east.requests.map(\.0) == [.head, .put])
    #expect(east.requests.last?.1.contains("LocationConstraint") == false)
    let other = BucketTransport()
    let profile = Connection(name: "Fixture", region: "us-east-2", accessKeyID: "fixture")
    try await fixture(other, profile: profile).createBucket("new-bucket")
    #expect(other.requests.map(\.0) == [.put])
    #expect(other.requests.last?.1.contains("<LocationConstraint>us-east-2</LocationConstraint>") == true)
    let owned = BucketTransport(owned: true)
    let service = try await fixture(owned)
    await #expect(throws: SkeelError.self) { try await service.createBucket("owned-bucket") }
    await #expect(throws: SkeelError.self) { try await service.createBucket("BAD NAME") }
    #expect(owned.requests.map(\.0) == [.head])
}
