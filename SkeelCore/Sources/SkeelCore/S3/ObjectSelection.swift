import Foundation

extension S3Service {
    public func contents(_ selection: [ObjectInfo], bucket: String) async throws -> [ObjectInfo] {
        var objects = [String: ObjectInfo]()
        for item in selection {
            try Task.checkCancellation()
            if item.isFolder {
                for object in try await list(bucket, prefix: item.key, recursive: true) { objects[object.key] = object }
            } else { objects[item.key] = item }
        }
        return objects.values.sorted { $0.key < $1.key }
    }
    public func downloadSelection(_ selection: [ObjectInfo], from location: Location, to directory: URL,
                                  progress: @escaping TransferProgress) async throws {
        let objects = try await contents(selection, bucket: location.bucket)
        // Stage the complete selection next to the destination. A cancelled transfer can restart cleanly.
        let fm = FileManager.default
        let stage = directory.appending(path: ".skeel-download-" + UUID().uuidString)
        try fm.createDirectory(at: stage, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: stage) }
        var paths = [String: String]()
        var roots = Set<String>()
        let files = try objects.map { item -> (ObjectInfo, URL) in
            guard item.key.hasPrefix(location.prefix) else { throw SkeelError("Object outside the selected prefix.") }
            let relative = String(item.key.dropFirst(location.prefix.count))
            let url = try FilePaths.destination(root: stage, relative: relative)
            var prefix = ""
            for part in relative.split(separator: "/") {
                prefix += "/" + part
                let normalized = prefix.precomposedStringWithCanonicalMapping.lowercased()
                if let previous = paths[normalized], !previous.utf8.elementsEqual(prefix.utf8) {
                    throw SkeelError("Two remote names map to the same local path: " + prefix)
                }
                paths[normalized] = prefix
            }
            if let root = relative.split(separator: "/").first { roots.insert(String(root)) }
            return (item, url)
        }
        for name in roots {
            let final = try FilePaths.destination(root: directory, relative: name)
            if fm.fileExists(atPath: final.path) { throw SkeelError("A file or folder named " + name + " already exists at the destination.") }
        }
        for (index, pair) in files.enumerated() {
            try Task.checkCancellation()
            let (item, url) = pair
            try fm.createDirectory(at: item.isFolder ? url : url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if !item.isFolder {
                if fm.fileExists(atPath: url.path) { throw SkeelError("A file and folder share the same local name.") }
                try await download(location.bucket, key: item.key, to: url) {
                    await progress((Double(index) + $0) / Double(files.count))
                }
            }
        }
        try Task.checkCancellation()
        var placed = [String]()
        do {
            for name in roots.sorted() {
                try fm.moveItem(at: stage.appending(path: name), to: directory.appending(path: name))
                placed.append(name)
            }
        } catch {
            for name in placed.reversed() {
                try fm.moveItem(at: directory.appending(path: name), to: stage.appending(path: name))
            }
            throw error
        }
    }
    public func uploadSelection(_ urls: [URL], to location: Location, progress: @escaping TransferProgress) async throws {
        var entries = [(URL, String, Bool)]()
        for url in urls {
            let base = location.prefix + url.lastPathComponent
            let values = try url.resourceValues(forKeys: [.isDirectoryKey,.isSymbolicLinkKey])
            guard values.isSymbolicLink != true else { throw SkeelError("Choose the original file for \(url.lastPathComponent).") }
            entries.append((url, base, values.isDirectory == true))
            if values.isDirectory == true {
                // Build a stable manifest first so enumeration failures cannot produce silent partial uploads.
                var pending = [(url, base)]
                while let (dir, prefix) = pending.popLast() {
                    try Task.checkCancellation()
                    for child in try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey,.isSymbolicLinkKey,.isRegularFileKey]) {
                        let value = try child.resourceValues(forKeys: [.isDirectoryKey,.isSymbolicLinkKey,.isRegularFileKey])
                        guard value.isSymbolicLink != true, value.isRegularFile == true || value.isDirectory == true else { continue }
                        let key = prefix + "/" + child.lastPathComponent
                        entries.append((child, key, value.isDirectory == true))
                        if value.isDirectory == true { pending.append((child, key)) }
                    }
                }
            }
        }
        let count = entries.count
        for (index, entry) in entries.enumerated() {
            try Task.checkCancellation()
            if entry.2 { try await createFolder(location.bucket, key: entry.1 + "/") }
            else {
                try await upload(entry.0, bucket: location.bucket, key: entry.1) { await progress((Double(index) + $0) / Double(count)) }
            }
        }
    }
}
