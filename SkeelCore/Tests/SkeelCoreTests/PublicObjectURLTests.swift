import Foundation
import SmithyHTTPAPI
import Testing
@testable import SkeelCore

private struct AccessSettings: HTTPClient {
    var isPublic = true
    var block = "<RestrictPublicBuckets>false</RestrictPublicBuckets>"
    var ownership = "BucketOwnerEnforced"
    var group = "AllUsers"
    var permission = "READ"
    var errors = [String: String]()

    func send(request: HTTPRequest) async throws -> HTTPResponse {
        let operation = try #require(request.queryItems?.map(\.name).first { ["policyStatus", "publicAccessBlock", "ownershipControls", "acl"].contains($0) })
        var status = HTTPStatusCode.ok
        let xml: String
        if let error = errors[operation] {
            status = error == "AccessDenied" ? .forbidden : .notFound
            xml = "<Error><Code>\(error)</Code></Error>"
        } else {
            switch operation {
            case "policyStatus": xml = "<PolicyStatus><IsPublic>\(isPublic)</IsPublic></PolicyStatus>"
            case "publicAccessBlock": xml = "<PublicAccessBlockConfiguration>\(block)</PublicAccessBlockConfiguration>"
            case "ownershipControls": xml = "<OwnershipControls><Rule><ObjectOwnership>\(ownership)</ObjectOwnership></Rule></OwnershipControls>"
            default:
                xml = """
                <AccessControlPolicy xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance"><AccessControlList><Grant>
                <Grantee xsi:type="Group"><URI>http://acs.amazonaws.com/groups/global/\(group)</URI></Grantee>
                <Permission>\(permission)</Permission></Grant></AccessControlList></AccessControlPolicy>
                """
            }
        }
        return HTTPResponse(headers: .init(["Content-Type": "application/xml"]), statusCode: status, body: .data(Data(xml.utf8)))
    }

    func url(for key: String = "object") async throws -> URL? {
        let service = try await fixture(self)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [AnonymousRead.self]
        return try await service.publicObjectURL("fixture-bucket", key: key, checkingWith: config)
    }
}

private final class AnonymousRead: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url else { return }
        #expect(request.httpMethod == "GET")
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(request.value(forHTTPHeaderField: "Cookie") == nil)
        #expect(url.query == nil)
        let status = Int(url.lastPathComponent) ?? 200
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@Test func publicURLRequiresReadablePolicyAndEffectiveObjectACL() async throws {
    let existing = "<BlockPublicPolicy>true</BlockPublicPolicy><BlockPublicAcls>true</BlockPublicAcls>"
    let ignoreACL = "<IgnorePublicAcls>true</IgnorePublicAcls>"
    let restricted = "<RestrictPublicBuckets>true</RestrictPublicBuckets>"
    let key = "folder/café +%?#.txt"
    let enforced = AccessSettings(block: ignoreACL, errors: ["acl": "AccessDenied"])
    let result = try await enforced.url(for: key)
    #expect(result?.absoluteString == "https://fixture-bucket.s3.us-east-1.amazonaws.com/folder/caf%C3%A9%20%2B%25%3F%23.txt")
    for settings in [
        AccessSettings(block: existing, ownership: "ObjectWriter"),
        AccessSettings(ownership: "BucketOwnerPreferred", permission: "FULL_CONTROL"),
        AccessSettings(errors: ["publicAccessBlock": "NoSuchPublicAccessBlockConfiguration", "ownershipControls": "OwnershipControlsNotFoundError"])
    ] {
        #expect(try await settings.url() != nil)
    }
    for settings in [
        AccessSettings(isPublic: false), AccessSettings(errors: ["policyStatus": "NoSuchBucketPolicy"]),
        AccessSettings(block: restricted), AccessSettings(block: ignoreACL, ownership: "ObjectWriter"),
        AccessSettings(ownership: "BucketOwnerPreferred", group: "AuthenticatedUsers"),
        AccessSettings(ownership: "ObjectWriter", permission: "READ_ACP")
    ] {
        #expect(try await settings.url() == nil)
    }
}

@Test func publicURLDistinguishesPrivateObjectFromVerificationFailure() async throws {
    for status in ["401", "403", "404"] {
        #expect(try await AccessSettings().url(for: status) == nil)
    }
    for status in ["301", "500"] {
        await #expect(throws: SkeelError.self) { try await AccessSettings().url(for: status) }
    }
    for operation in ["policyStatus", "publicAccessBlock", "ownershipControls", "acl"] {
        await #expect(throws: (any Error).self) {
            try await AccessSettings(ownership: "ObjectWriter", errors: [operation: "AccessDenied"]).url()
        }
    }
}
