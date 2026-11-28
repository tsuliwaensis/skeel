import AppKit
import SkeelCore

enum ObjectAction: String, CaseIterable {
    case preview = "Preview"
    case openFolder = "Open Folder"
    case folderSize = "Folder Size"
    case info = "Get Info"
    case headers = "Edit Headers…"
    case storageClass = "Change Storage Class…"
    case browser = "Open in Browser"
    case copyURL = "Copy URL"
    case presign = "Create Sharing Link…"
    case rename = "Rename"
    case download = "Download…"
    case copy = "Copy To…"
    case move = "Move To…"
    case restore = "Restore…"
    case delete = "Delete…"

    var symbol: String {
        switch self {
        case .preview: "eye"
        case .openFolder: "folder"
        case .folderSize: "sum"
        case .info: "info.circle"
        case .headers: "list.bullet.rectangle"
        case .storageClass: "square.3.layers.3d"
        case .browser: "safari"
        case .copyURL: "doc.on.clipboard"
        case .presign: "link"
        case .rename: "pencil"
        case .download: "arrow.down.to.line"
        case .copy: "doc.on.doc"
        case .move: "arrow.forward.square"
        case .restore: "snowflake"
        case .delete: "trash"
        }
    }

    var visibleWithoutSelection: Bool {
        self != .openFolder && self != .folderSize && self != .restore
    }

    func isAvailable(for items: [ObjectInfo]) -> Bool {
        guard let first = items.first else { return false }
        switch self {
        case .preview, .info, .headers, .storageClass, .browser, .copyURL, .presign: return items.count == 1 && !first.isFolder
        case .openFolder, .folderSize: return items.count == 1 && first.isFolder
        case .rename: return items.count == 1
        case .restore: return items.canRestore
        case .download, .copy, .move, .delete: return true
        }
    }

    @MainActor func perform(on items: [ObjectInfo], in model: BrowserModel) {
        guard isAvailable(for: items), let first = items.first else { return }
        switch self {
        case .preview, .openFolder: model.open(first)
        case .folderSize: model.folderSize(first)
        case .info, .headers: model.sheet = .info(first, edit: self == .headers)
        case .storageClass:
            if let location = model.location { model.sheet = .storageClass(first, location) }
        case .presign:
            if let location = model.location { model.sheet = .presign(first, location) }
        case .copyURL: model.copyPublicURL(first)
        case .browser:
            guard let location = model.location, model.accessible(items) else { return }
            model.run { NSWorkspace.shared.open(try await model.service(location.connection).presign(location.bucket, first.key)) }
        case .rename:
            model.selected = [first.key]
            model.renamingKey = first.key
        case .download: model.download(items)
        case .copy, .move:
            if model.accessible(items) { model.sheet = .copy(items, move: self == .move) }
        case .restore: model.sheet = .restore(items)
        case .delete:
            if let location = model.location { model.sheet = .delete(items, location) }
        }
    }
}
