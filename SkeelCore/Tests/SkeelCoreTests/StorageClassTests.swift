import Foundation
import SmithyHTTPAPI
import Synchronization
import Testing
@testable import SkeelCore

private final class StorageClassTransport: HTTPClient {
    let requests = Mutex([HTTPRequest]())
    let size: Int
    let current: String
    let failPart: Bool

    init(size: Int = 12, current: String = "STANDARD", failPart: Bool = false) {
        self.size = size
        self.current = current
        self.failPart = failPart
    }

    func send(request: HTTPRequest) async throws -> HTTPResponse {
        requests.withLock { $0.append(request) }
        let query = Set(request.queryItems?.map(\.name) ?? [])
        var headers = Headers(["Content-Type": "application/xml"])
        var body = ""
        var status = HTTPStatusCode.ok
        if request.method == .head {
            headers = Headers(["Content-Length": String(size), "ETag": "\"source\"", "x-amz-storage-class": current,
                "Content-Type": "text/plain", "x-amz-meta-owner": "studio", "x-amz-website-redirect-location": "/home"])
        } else if query.contains("tagging") {
            body = "<Tagging><TagSet><Tag><Key>one/two</Key><Value>A+B</Value></Tag></TagSet></Tagging>"
        } else if query.contains("uploads") {
            body = "<InitiateMultipartUploadResult><UploadId>upload</UploadId></InitiateMultipartUploadResult>"
        } else if query.contains("partNumber") {
            status = failPart ? .preconditionFailed : .ok
            body = failPart ? "<Error><Code>PreconditionFailed</Code></Error>" : "<CopyPartResult><ETag>part</ETag><ChecksumCRC32>AAAAAA==</ChecksumCRC32></CopyPartResult>"
        } else if request.method == .post {
            body = "<CompleteMultipartUploadResult><ETag>complete</ETag></CompleteMultipartUploadResult>"
        } else if request.method == .put {
            body = "<CopyObjectResult><ETag>copied</ETag></CopyObjectResult>"
        }
        return HTTPResponse(headers: headers, statusCode: status, body: .data(Data(body.utf8)))
    }
}

@Test func storageClassDestinationsAndCopyDirectives() async throws {
    #expect(ObjectStorageClass.allCases.map(\.rawValue) == ["STANDARD", "INTELLIGENT_TIERING", "STANDARD_IA", "ONEZONE_IA", "GLACIER_IR", "GLACIER", "DEEP_ARCHIVE"])
    for target in ObjectStorageClass.allCases {
        let current: ObjectStorageClass = target == .standard ? .standardIA : .standard
        let options = ObjectStorageClass.destinations(from: current.rawValue)
        #expect(options.count == 6 && options.contains(target) && !options.contains(current))
        let transport = StorageClassTransport(current: current.rawValue)
        let service = try await fixture(transport)
        let item = ObjectInfo(key: "folder/a #+%.txt", storageClass: current.rawValue)
        for metadata in [true, false] {
            for tags in [true, false] {
                try await service.changeStorageClass("fixture", item: item, to: target, preserveMetadata: metadata, preserveTags: tags)
                let request = try #require(transport.requests.withLock { $0.last })
                #expect(request.path == "/folder/a%20%23%2B%25.txt")
                #expect(request.headers.value(for: "x-amz-copy-source") == "fixture/folder/a%20%23%2B%25.txt")
                #expect(request.headers.value(for: "x-amz-storage-class") == target.rawValue)
                #expect(request.headers.value(for: "x-amz-metadata-directive") == (metadata ? "COPY" : "REPLACE"))
                #expect(request.headers.value(for: "x-amz-tagging-directive") == (tags ? "COPY" : "REPLACE"))
                #expect(request.headers.value(for: "x-amz-website-redirect-location") == (metadata ? "/home" : nil))
                #expect(request.headers.value(for: "x-amz-copy-source-if-match") == "\"source\"")
            }
        }
    }
}

@Test func largeStorageClassChangeCopiesRangesAndAbortsOnFailure() async throws {
    let size = 5_000_000_001
    let item = ObjectInfo(key: "large")
    for failPart in [false, true] {
        let transport = StorageClassTransport(size: size, failPart: failPart)
        let service = try await fixture(transport)
        if failPart {
            await #expect(throws: (any Error).self) {
                try await service.changeStorageClass("fixture", item: item, to: .standardIA, preserveMetadata: false, preserveTags: false)
            }
        } else {
            try await service.changeStorageClass("fixture", item: item, to: .standardIA)
        }
        let requests = transport.requests.withLock { $0 }
        let start = try #require(requests.first { $0.queryItems?.contains { $0.name == "uploads" } == true })
        #expect(start.headers.value(for: "x-amz-storage-class") == "STANDARD_IA")
        #expect(start.headers.value(for: "x-amz-tagging") == (failPart ? nil : "one%2Ftwo=A%2BB"))
        #expect(start.headers.value(for: "x-amz-meta-owner") == (failPart ? nil : "studio"))
        #expect(requests.contains { $0.method == .get } == !failPart)
        let parts = requests.filter { $0.method == .put }
        #expect(parts.allSatisfy { $0.headers.value(for: "x-amz-copy-source-if-match") == "\"source\"" })
        #expect(parts.first?.headers.value(for: "x-amz-copy-source-range") == "bytes=0-134217727")
        if failPart {
            #expect(parts.count == 1 && requests.last?.method == .delete)
        } else {
            #expect(parts.last?.headers.value(for: "x-amz-copy-source-range") == "bytes=4966055936-5000000000")
            #expect(requests.last?.method == .post)
            #expect(requests.last?.headers.value(for: "If-Match") == "\"source\"")
        }
    }
}

@Test func unchangedOrStaleStorageClassDoesNotWrite() async throws {
    let transport = StorageClassTransport()
    let service = try await fixture(transport)
    await #expect(throws: SkeelError.self) {
        try await service.changeStorageClass("fixture", item: ObjectInfo(key: "object"), to: .standard)
    }
    await #expect(throws: SkeelError.self) {
        try await service.changeStorageClass("fixture", item: ObjectInfo(key: "object", storageClass: "STANDARD_IA"), to: .glacierInstant)
    }
    #expect(transport.requests.withLock { $0.map(\.method) } == [.head, .head])
}
