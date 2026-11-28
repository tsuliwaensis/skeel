import AWSS3
import ClientRuntime
import SmithyHTTPAPI
import Synchronization

final class RestoreResponse: Sendable {
    @TaskLocal static var current: RestoreResponse?
    let status = Mutex<Int?>(nil)
}

struct S3InterceptorProvider: HttpInterceptorProvider {
    func create<InputType, OutputType>() -> any Interceptor<InputType, OutputType, HTTPRequest, HTTPResponse> {
        S3Interceptor<InputType, OutputType>()
    }
}

private struct S3Interceptor<InputType, OutputType>: Interceptor {
    typealias RequestType = HTTPRequest
    typealias ResponseType = HTTPResponse
    func modifyBeforeSigning(context: some MutableRequest<InputType, HTTPRequest>) async throws {
        let request = context.getRequest()
        let path = context.getAttributes().path
        let builder = request.toBuilder()
        // Smithy's endpoint join removes one final slash. In S3 that slash belongs to the key.
        if path.count > 1, path.hasSuffix("/"), !request.path.hasSuffix(path) {
            builder.withPath(request.path + "/")
        }
        // Presigned browser requests send a Host header including the nonstandard endpoint port.
        if let port = request.destination.port, port != (request.destination.scheme == .https ? 443 : 80) {
            builder.updateHeader(name: "Host", value: "\(request.destination.host):\(port)")
        }
        context.updateRequest(updated: builder.build())
    }
    func readAfterTransmit(context: some BeforeDeserialization<InputType, HTTPRequest, HTTPResponse>) async throws {
        if context.getInput() is RestoreObjectInput {
            let code = context.getResponse().statusCode.rawValue
            RestoreResponse.current?.status.withLock { $0 = code }
        }
    }
}
