import Foundation
import SmithyHTTPAPI
import Testing
@testable import SkeelCore

private actor UploadTransport: HTTPClient {
    enum Scenario { case normal, missingETag, invalidPart, persistentFailure, listingDenied }
    let scenario: Scenario
    private(set) var checksums = [String]()
    private(set) var sent = [Int]()
    private(set) var attempts = 0
    private(set) var bytes = 0
    private(set) var completed = false
    private(set) var aborted = false

    init(_ scenario: Scenario = .normal) {
        self.scenario = scenario
    }

    func send(request: HTTPRequest) async throws -> HTTPResponse {
        let query = request.queryItems ?? []
        var headers = Headers(["Content-Type": "application/xml"])
        var body = ""
        if query.contains(where: { $0.name == "uploads" }) {
            #expect(request.headers.value(for: "x-amz-checksum-algorithm") == "CRC32")
            #expect(request.headers.value(for: "x-amz-checksum-type") == "COMPOSITE")
            body = "<InitiateMultipartUploadResult><UploadId>fixture</UploadId></InitiateMultipartUploadResult>"
        } else {
            #expect(query.contains { $0.name == "uploadId" && $0.value == "fixture" })
            if request.method == .put {
                let number = try #require(query.first { $0.name == "partNumber" }?.value.flatMap(Int.init))
                let checksum = try #require(request.headers.value(for: "x-amz-checksum-crc32"))
                let data = try #require(try await request.body.readData())
                bytes += data.count
                sent.append(number)
                if attempts == 0 {
                    try #require(number == checksums.count + 1)
                    checksums.append(checksum)
                } else {
                    #expect(checksum == checksums[number - 1])
                    #expect(data.first == UInt8(number))
                }
                headers = Headers(["x-amz-checksum-crc32": checksum])
                if scenario != .missingETag { headers.update(name: "ETag", value: "\"part-\(number)-\(attempts)\"") }
            } else if request.method == .get {
                if scenario == .listingDenied {
                    let error = "<Error><Code>AccessDenied</Code></Error>"
                    return HTTPResponse(headers: headers, statusCode: .forbidden, body: .data(Data(error.utf8)))
                }
                // The first page confirms part 1. Part 2 is missing and part 3 has a stale ETag.
                let marker = query.first { $0.name == "part-number-marker" }?.value
                let number = marker == nil ? 1 : 3
                let tag = marker == nil ? "part-1-0" : "stale"
                body = """
                <ListPartsResult>
                    <IsTruncated>\(marker == nil)</IsTruncated>
                    \(marker == nil ? "<NextPartNumberMarker>1</NextPartNumberMarker>" : "")
                    <Part><PartNumber>\(number)</PartNumber><ETag>"\(tag)"</ETag>
                    <ChecksumCRC32>\(checksums[number - 1])</ChecksumCRC32></Part>
                </ListPartsResult>
                """
            } else if request.method == .delete {
                aborted = true
            } else {
                #expect(request.method == .post)
                let data = try #require(try await request.body.readData())
                let xml = try XMLDocument(data: data)
                let parts = try #require(xml.rootElement()).elements(forName: "Part")
                try #require(parts.count == checksums.count)
                for (index, part) in parts.enumerated() {
                    let number = index + 1
                    #expect(part.elements(forName: "PartNumber").first?.stringValue == String(number))
                    let version = number == 1 ? 0 : attempts
                    #expect(part.elements(forName: "ETag").first?.stringValue == "\"part-\(number)-\(version)\"")
                    #expect(part.elements(forName: "ChecksumCRC32").first?.stringValue == checksums[index])
                }
                attempts += 1
                if scenario == .persistentFailure || scenario == .listingDenied || (scenario == .invalidPart && attempts == 1) {
                    let error = "<Error><Code>InvalidPart</Code><Message>Invalid part</Message></Error>"
                    return HTTPResponse(headers: headers, statusCode: .badRequest, body: .data(Data(error.utf8)))
                }
                completed = true
                body = "<CompleteMultipartUploadResult><ETag>complete</ETag></CompleteMultipartUploadResult>"
            }
        }
        return HTTPResponse(headers: headers, statusCode: .ok, body: .data(Data(body.utf8)))
    }
}

@Test func multipartUploadPreservesPartReceipts() async throws {
    let url = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    try Data([1]).write(to: url)
    let file = try FileHandle(forWritingTo: url)
    let size = 3_000_000_000
    try file.truncate(atOffset: UInt64(size))
    try file.close()
    let transport = UploadTransport()
    let service = try await fixture(transport)
    try await service.upload(url, bucket: "fixture-bucket", key: "large file.bin")
    #expect(await transport.bytes == size)
    #expect(await transport.checksums.count == 358)
    #expect(await transport.completed)
    #expect(await !transport.aborted)
}

@Test(arguments: [UploadTransport.Scenario.missingETag, .listingDenied])
private func multipartUploadAbortsOnUnverifiableParts(scenario: UploadTransport.Scenario) async throws {
    let url = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    try Data(repeating: 0, count: 8 * 1024 * 1024 + 1).write(to: url)
    let transport = UploadTransport(scenario)
    let service = try await fixture(transport)
    let error = await #expect(throws: SkeelError.self) {
        try await service.upload(url, bucket: "fixture-bucket", key: "missing-tag")
    }
    let reason = scenario == .missingETag ? "ETag" : "s3:ListMultipartUploadParts"
    #expect(error?.localizedDescription.contains(reason) == true)
    #expect(await transport.checksums.count == (scenario == .missingETag ? 1 : 2))
    #expect(await transport.aborted)
    #expect(await !transport.completed)
}

@Test(arguments: [false, true]) func invalidPartRepairsOnlyDiscrepanciesOnce(persistent: Bool) async throws {
    let url = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    var data = Data(repeating: 1, count: 8 * 1024 * 1024)
    data.append(Data(repeating: 2, count: data.count))
    data.append(3)
    try data.write(to: url)
    let transport = UploadTransport(persistent ? .persistentFailure : .invalidPart)
    let service = try await fixture(transport)
    if persistent {
        await #expect(throws: (any Error).self) {
            try await service.upload(url, bucket: "fixture-bucket", key: "repair")
        }
    } else {
        try await service.upload(url, bucket: "fixture-bucket", key: "repair")
    }
    #expect(await transport.sent == [1, 2, 3, 2, 3])
    #expect(await transport.attempts == 2)
    #expect(await transport.completed == !persistent)
    #expect(await transport.aborted == persistent)
}
