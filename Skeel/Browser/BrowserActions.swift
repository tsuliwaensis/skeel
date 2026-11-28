import AppKit
import SkeelCore

extension BrowserModel {
    func copyPublicURL(_ item: ObjectInfo) {
        guard let location else { return }
        run {
            let url: URL?
            do {
                url = try await self.service(location.connection).publicObjectURL(location.bucket, key: item.key)
            } catch {
                throw SkeelError("Could not verify public access to “\(item.key)”. " + describeError(error, scoped: true))
            }
            try self.copyVerifiedURL(url, for: item, to: .general)
        }
    }

    func copyVerifiedURL(_ url: URL?, for item: ObjectInfo, to pasteboard: NSPasteboard) throws {
        guard let url else {
            message = "“\(item.key)” is not publicly accessible."
            return
        }
        pasteboard.clearContents()
        guard pasteboard.setString(url.absoluteString, forType: .string) else {
            throw SkeelError("Could not copy the URL to the clipboard.")
        }
        banner = "URL copied"
    }

    func uploadPanel(folders: Bool) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = folders
        panel.canChooseFiles = !folders
        panel.allowsMultipleSelection = true
        if panel.runModal() == .OK { upload(panel.urls) }
    }
    func upload(_ urls: [URL]) {
        guard let location, !location.bucket.isEmpty, !urls.isEmpty else { return }
        run {
            let service = try await self.service(location.connection)
            for url in urls {
                await self.manager.enqueue("Upload " + url.lastPathComponent, kind: .upload) { progress in
                    try await service.uploadSelection([url], to: location, progress: progress)
                }
            }
            self.queueOpen = true
        }
    }
    func download(_ items: [ObjectInfo]) {
        guard let location, !items.isEmpty, accessible(items) else { return }
        let single = items.count == 1 && !items[0].isFolder
        let url: URL?
        if single {
            let panel = NSSavePanel()
            panel.nameFieldStringValue = items[0].name
            url = panel.runModal() == .OK ? panel.url : nil
        } else {
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            url = panel.runModal() == .OK ? panel.url : nil
        }
        guard let url else { return }
        run {
            let service = try await self.service(location.connection)
            await self.manager.enqueue("Download " + (items.count == 1 ? items[0].name : "\(items.count) items"), kind: .download, file: url, source: location, selection: items) { progress in
                if single { try await service.download(location.bucket, key: items[0].key, to: url, progress: progress) }
                else { try await service.downloadSelection(items, from: location, to: url, progress: progress) }
            }
            self.queueOpen = true
        }
    }
    func finishRename(_ item: ObjectInfo, name: String) {
        guard renamingKey == item.key, let source = location else { return }
        renamingKey = nil
        guard name != item.name else { return }
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !name.hasPrefix("/") else {
            message = "Enter a relative name."
            return
        }
        var parent = source
        parent.prefix = String(item.key.dropLast(item.name.count + (item.isFolder ? 1 : 0)))
        run { try await self.copy([item], from: source, to: parent, move: true, rename: name) }
    }

    func copy(_ items: [ObjectInfo], from source: Location, to destination: Location, move: Bool, rename: String? = nil) async throws {
        let origin = try await service(source.connection)
        let target = try await service(destination.connection)
        let sameStorage = origin.profile.sharesStorage(with: target.profile)
        var mappings = [(ObjectInfo, [(String, String)])]()
        var destinations = Set<String>()
        for item in items {
            let name = rename ?? item.name
            guard !name.isEmpty, !name.hasPrefix("/") else { throw SkeelError("Enter a relative name.") }
            let newKey = destination.prefix + name + (item.isFolder && !name.hasSuffix("/") ? "/" : "")
            try FilePaths.validateCopy(source: source, key: item.key, destination: destination, newKey: newKey, sameStorage: sameStorage)
            var children = [(String, String)]()
            for child in try await origin.contents([item], bucket: source.bucket) {
                let result = newKey + String(child.key.dropFirst(item.key.count))
                guard destinations.insert(result).inserted else { throw SkeelError("Two selected items have the same destination.") }
                children.append((child.key, result))
            }
            mappings.append((item, children))
        }
        if sameStorage && source.bucket == destination.bucket && !destinations.isDisjoint(with: Set(mappings.flatMap { $0.1.map { $0.0 } })) {
            throw SkeelError("The destination overlaps a selected source.")
        }
        for (item, children) in mappings {
            let transfer = FolderTransfer(source: origin, bucket: source.bucket, destination: target, target: destination.bucket, keys: children, move: move)
            await manager.enqueue((move ? "Move " : "Copy ") + item.key, kind: move ? .move : .copy, source: source, selection: [item]) { progress in
                try await transfer.run(progress: progress)
            }
        }
        queueOpen = true
    }
    func folderSize(_ item: ObjectInfo) {
        guard let location else { return }
        run {
            let size = try await self.service(location.connection).list(location.bucket, prefix: item.key, recursive: true).reduce(0) { $0 + $1.size }
            if self.location == location { self.folderSizes[item.key] = size }
        }
    }
}
