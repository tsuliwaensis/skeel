import AWSClientRuntime
import AWSS3
import Foundation

extension S3Service {
    public func publicObjectURL(_ bucket: String, key: String) async throws -> URL? {
        try await publicObjectURL(bucket, key: key, checkingWith: .ephemeral)
    }

    func publicObjectURL(_ bucket: String, key: String, checkingWith configuration: URLSessionConfiguration) async throws -> URL? {
        guard profile.provider == .aws else {
            throw SkeelError("This connection uses a custom S3 endpoint. An Amazon S3 URL would point to a different service.")
        }
        do {
            let status = try await client.getBucketPolicyStatus(input: .init(bucket: bucket))
            guard let isPublic = status.policyStatus?.isPublic else {
                throw SkeelError("S3 did not return a bucket policy status.")
            }
            guard isPublic else { return nil }
        } catch let error as AWSServiceError where error.errorCode == "NoSuchBucketPolicy" {
            return nil
        }

        var block = S3ClientTypes.PublicAccessBlockConfiguration()
        do {
            let result = try await client.getPublicAccessBlock(input: .init(bucket: bucket))
            guard let settings = result.publicAccessBlockConfiguration else {
                throw SkeelError("S3 did not return the bucket’s Block Public Access settings.")
            }
            block = settings
        } catch let error as AWSServiceError where error.errorCode == "NoSuchPublicAccessBlockConfiguration" {
            // No bucket-level settings. The anonymous read still checks effective access.
        }
        // BlockPublicPolicy and BlockPublicAcls restrict new grants. These checks concern existing grants.
        guard block.restrictPublicBuckets != true else { return nil }
        if try await objectACLsEnabled(bucket) {
            guard block.ignorePublicAcls != true else { return nil }
            let acl = try await client.getObjectAcl(input: .init(bucket: bucket, key: key))
            guard acl.grants?.contains(where: { grant in
                grant.grantee?.type == .group && grant.grantee?.uri == "http://acs.amazonaws.com/groups/global/AllUsers"
                    && (grant.permission == .read || grant.permission == .fullControl)
            }) == true else { return nil }
        }

        var components = URLComponents()
        components.scheme = "https"
        components.host = bucket + ".s3." + profile.region + ".amazonaws.com"
        components.percentEncodedPath = "/" + Self.encoded(key)
        guard let url = components.url, !key.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }) else {
            throw SkeelError("This object key cannot be represented by a permanent browser URL.")
        }

        // IsPublic describes the bucket policy; it does not identify which keys allow anonymous GetObject.
        configuration.urlCredentialStorage = nil
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        let session = URLSession(configuration: configuration, delegate: PublicURLRedirectDelegate(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(from: url)
        bytes.task.cancel() // Only the response headers are needed, even for large or empty objects.
        guard let http = response as? HTTPURLResponse else { throw SkeelError("S3 did not return an HTTP response.") }
        switch http.statusCode {
        case 200: return url
        case 401, 403, 404: return nil
        default: throw SkeelError("S3 returned HTTP \(http.statusCode) when checking anonymous access.")
        }
    }

    private func objectACLsEnabled(_ bucket: String) async throws -> Bool {
        do {
            let response = try await client.getBucketOwnershipControls(input: .init(bucket: bucket))
            switch response.ownershipControls?.rules?.first?.objectOwnership {
            case .bucketownerenforced: return false
            case .bucketownerpreferred, .objectwriter: return true
            default: throw SkeelError("S3 did not identify whether object ACLs are enabled.")
            }
        } catch let error as AWSServiceError where error.errorCode == "OwnershipControlsNotFoundError" {
            return true // Legacy bucket with no Object Ownership configuration.
        }
    }
}

private final class PublicURLRedirectDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
