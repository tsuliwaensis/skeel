import Foundation

public enum FilePaths {
    /// Reject ambiguous components and existing symlinks before materializing a remote key.
    public static func destination(root: URL, relative: String) throws -> URL {
        var parts = relative.components(separatedBy: "/")
        if parts.last == "" { parts.removeLast() }
        guard !parts.isEmpty else { throw SkeelError("Empty object name.") }
        var url = root.resolvingSymlinksInPath()
        for part in parts {
            guard !part.isEmpty, part != ".", part != "..", !part.contains("\0") else {
                throw SkeelError("This object key cannot be represented as a local path.")
            }
            url.appendPathComponent(part)
            if (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) != nil {
                throw SkeelError("A symbolic link occupies the download path.")
            }
        }
        return url
    }
    public static func validateCopy(source: Location, key: String, destination: Location, newKey: String, sameStorage: Bool) throws {
        guard !key.isEmpty, !newKey.isEmpty, (!key.hasSuffix("/") || newKey.hasSuffix("/")) else { throw SkeelError("Enter a destination name.") }
        if sameStorage && source.bucket == destination.bucket &&
            (key == newKey || (key.hasSuffix("/") && (newKey.hasPrefix(key) || key.hasPrefix(newKey)))) {
            throw SkeelError("Choose a destination outside the source folder and its parents.")
        }
    }
}
