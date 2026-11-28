import AppKit
import SwiftUI
import SkeelCore
import UniformTypeIdentifiers

/// The row icon provides a native Finder drag without taking over table selection and double clicks.
struct FilePromiseIcon: NSViewRepresentable {
    let row: ObjectInfo
    let model: BrowserModel
    func makeNSView(context: Context) -> PromiseImage { PromiseImage() }
    func updateNSView(_ view: PromiseImage, context: Context) {
        view.image = NSImage(systemSymbolName: row.isFolder ? "folder" : "doc", accessibilityDescription: row.name)
        view.toolTip = "Drag to Finder"
        view.selectRow = { model.selected = [row.key] }
        view.makeWriter = {
            guard let location = model.location, model.accessible([row]) else { return nil }
            let kind = row.isFolder ? UTType.folder : UTType(filenameExtension: (row.name as NSString).pathExtension) ?? .data
            let delegate = PromiseWriter(row: row, location: location, model: model)
            let provider = NSFilePromiseProvider(fileType: kind.identifier, delegate: delegate)
            provider.userInfo = delegate
            return provider
        }
    }
}
final class PromiseImage: NSImageView, NSDraggingSource {
    var makeWriter: (() -> NSFilePromiseProvider?)?
    var selectRow: (() -> Void)?
    override func mouseDown(with event: NSEvent) {
        let start = event.locationInWindow
        selectRow?()
        while let next = window?.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            if next.type == .leftMouseUp { return }
            let point = next.locationInWindow
            if hypot(point.x - start.x, point.y - start.y) > 3 {
                beginPromise(event: next)
                return
            }
        }
    }
    private func beginPromise(event: NSEvent) {
        guard let provider = makeWriter?() else { return }
        let drag = NSDraggingItem(pasteboardWriter: provider)
        drag.setDraggingFrame(bounds, contents: image)
        beginDraggingSession(with: [drag], event: event, source: self)
    }
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? .copy : []
    }
}
final class PromiseWriter: NSObject, NSFilePromiseProviderDelegate {
    let row: ObjectInfo
    let location: Location
    let model: BrowserModel
    init(row: ObjectInfo, location: Location, model: BrowserModel) {
        self.row = row
        self.location = location
        self.model = model
    }
    func operationQueue(for filePromiseProvider: NSFilePromiseProvider) -> OperationQueue { .main }
    func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, fileNameForType fileType: String) -> String { row.name }
    nonisolated func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, writePromiseTo url: URL, completionHandler: @escaping ((any Error)?) -> Void) {
        // AppKit invokes this callback on operationQueue(for:), which is the main queue.
        // Keep its unannotated completion handler on that same queue.
        nonisolated(unsafe) let complete = completionHandler
        Task { @MainActor in
            do {
                let service = try await model.service(location.connection)
                if row.isFolder {
                    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
                    let contents = try await service.list(location.bucket, prefix: row.key, recursive: true)
                    let leaves = contents.filter { $0.key != row.key }
                    let root = Location(location.connection, location.bucket, row.key)
                    try await service.downloadSelection(leaves, from: root, to: url) { _ in }
                } else { try await service.download(location.bucket, key: row.key, to: url) }
                complete(nil)
            } catch { complete(error) }
        }
    }
}
