import Foundation
import Testing
import AWSS3
import SmithyHTTPAPI
import Synchronization
@testable import SkeelCore

private final class Transport: HTTPClient {
    struct Request: Sendable {
        var path: String
        var body: String
        var optionalAttribute: String?
    }
    let requests = Mutex([Request]())
    let response: HTTPResponse
    init(_ code: HTTPStatusCode, body: String = "") {
        response = HTTPResponse(headers: .init(["Content-Type": "application/xml"]),
                                statusCode: code, body: .data(Data(body.utf8)))
    }
    func send(request: HTTPRequest) async throws -> HTTPResponse {
        let bytes = try await request.body.readData()
        let captured = Request(path: request.path, body: String(decoding: bytes ?? Data(), as: UTF8.self),
                               optionalAttribute: request.headers.value(for: "x-amz-optional-object-attributes"))
        requests.withLock { $0.append(captured) }
        return response
    }
}
func fixture(_ transport: any HTTPClient, profile: Connection = Connection(name: "Fixture", accessKeyID: "fixture")) async throws -> S3Service {
    let base = try S3Service(profile: profile, secret: "fixture")
    var config = await base.client.config
    config.httpClientEngine = transport
    config.maxAttempts = 1
    return S3Service(profile: profile, client: S3Client(config: config))
}
@Test func restoreResponseAndRequestBodies() async throws {
    let days = try #require(RestoreDays())
    for (status, expected) in [(HTTPStatusCode.accepted, RestoreOutcome.started), (.ok, .extended), (.conflict, .alreadyInProgress)] {
        let transport = Transport(status, body: status == .conflict ? "<Error><Code>RestoreAlreadyInProgress</Code></Error>" : "")
        let service = try await fixture(transport)
        var row = ObjectInfo(key: "cold", storageClass: "GLACIER")
        #expect(try await service.restoreObject("fixture-bucket", item: row, tier: .bulk, days: days) == expected)
        let request = try #require(transport.requests.withLock { $0.first })
        #expect(request.body.contains("<Days>3</Days>") && request.body.contains("<Tier>Bulk</Tier>"))
        row.archive = .itDeepArchive
        _ = try await service.restoreObject("fixture-bucket", item: row, tier: .standard, days: days)
        let last = try #require(transport.requests.withLock { $0.last })
        #expect(!last.body.contains("<Days>") && last.body.contains("<Tier>Standard</Tier>"))
        await #expect(throws: SkeelError.self) { try await service.restoreObject("fixture-bucket", item: row, tier: .expedited, days: days) }
    }
}
@Test func awsListingRequestsRestoreStatusAndDeleteBatches() async throws {
    let transport = Transport(.ok, body: """
    <ListBucketResult xmlns="http://s3.amazonaws.com/doc/2006-03-01/"><IsTruncated>false</IsTruncated><Contents><Key>cold</Key><Size>17</Size><StorageClass>GLACIER</StorageClass><RestoreStatus><IsRestoreInProgress>true</IsRestoreInProgress></RestoreStatus></Contents></ListBucketResult>
    """)
    let service = try await fixture(transport)
    let rows = try await service.list("bucket", prefix: "")
    #expect(rows.first?.restore == .inProgress)
    #expect(transport.requests.withLock { $0.first?.optionalAttribute } == "RestoreStatus")
    let deletion = Transport(.ok, body: "<DeleteResult/>")
    let other = try await fixture(deletion)
    try await other.delete("fixture", keys: (0..<1001).map { "key-\($0)" })
    let sizes = deletion.requests.withLock { $0.map { $0.body.components(separatedBy: "<Key>").count - 1 } }
    #expect(sizes == [500,500,1])
}

@Test func customEndpointPathAndMarkerSurviveSigning() async throws {
    let profile = Connection(name: "Mounted service", provider: .custom, endpoint: "http://localhost:9111/base/path",
                             accessKeyID: "fixture")
    let original = try S3Service(profile: profile, secret: "fixture", endpoint: profile.endpoint)
    var config = await original.client.config
    let transport = Transport(.ok)
    config.httpClientEngine = transport
    let service = S3Service(profile: profile, client: S3Client(config: config))
    try await service.createFolder("fixture-bucket", key: "space here/test/")
    #expect(transport.requests.withLock { $0.first?.path } == "/base/path/fixture-bucket/space%20here/test/")
    #expect(config.forcePathStyle == true)
    #expect(config.requestChecksumCalculation == .whenRequired && config.responseChecksumValidation == .whenRequired)
}
