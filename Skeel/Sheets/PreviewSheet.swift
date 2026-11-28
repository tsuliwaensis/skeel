import SwiftUI
import SkeelCore
import AVKit
import PDFKit
import QuickLookUI
import UniformTypeIdentifiers

struct PreviewSheet: View {
    let model: BrowserModel
    let item: ObjectInfo
    @State private var player: AVPlayer?
    @State private var image: NSImage?
    @State private var pdf: PDFDocument?
    @State private var text: String?
    @State private var local: URL?
    @State private var error: String?
    @State private var archive = false
    var body: some View {
        VStack {
            HStack { Text(item.name).font(.headline); Spacer(); Button("Done") { model.sheet = nil }.keyboardShortcut(.cancelAction).accessibilityIdentifier("dismissPreview") }
            Group {
                if let player { VideoPlayer(player: player) }
                else if let image { Image(nsImage: image).resizable().scaledToFit() }
                else if let pdf { PDFPreview(document: pdf) }
                else if let text { ScrollView { Text(text).font(.system(.body, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) } }
                else if let error {
                    VStack { Text(error); if archive { Button("Restore…") { model.sheet = .restore([item]) } } }
                } else if let local { QuickPreview(url: local) }
                else { ProgressView("Loading preview…") }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }.padding().frame(width: 680, height: 460)
        .task {
            guard let location = model.location else { return }
            do {
                let service = try await model.service(location.connection)
                let info = try await service.head(location.bucket, item.key)
                if info.restore == .archived { archive = true; throw SkeelError("Restore this object to preview it.") }
                if info.restore == .inProgress { throw SkeelError("Restore in progress.") }
                let type = info.contentType.flatMap { UTType(mimeType: $0.components(separatedBy: ";")[0]) }
                let fallback = UTType(filenameExtension: (item.name as NSString).pathExtension)
                let types = [type, fallback].compactMap { $0 }
                if types.contains(where: { $0.conforms(to: .audiovisualContent) }) {
                    player = AVPlayer(url: try await service.presign(location.bucket, item.key))
                } else if types.contains(where: { $0.conforms(to: .text) || $0.conforms(to: .json) || $0.conforms(to: .xml) }) {
                    let slice = info.size == 0 ? "" : try await service.previewText(location.bucket, key: item.key)
                    text = slice + (info.size > 1024 * 1024 ? "\n… (first 1 MiB)" : "")
                } else {
                    let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    let file = try FilePaths.destination(root: directory, relative: item.name)
                    do {
                        try await service.download(location.bucket, key: item.key, to: file)
                        try Task.checkCancellation()
                    } catch { try? FileManager.default.removeItem(at: directory); throw error }
                    if types.contains(where: { $0.conforms(to: .image) }) { image = NSImage(contentsOf: file) }
                    if types.contains(.pdf) { pdf = PDFDocument(url: file) }
                    local = file
                }
            } catch { self.error = describeError(error) }
        }.onDisappear {
            player?.pause()
            if let local { try? FileManager.default.removeItem(at: local.deletingLastPathComponent()) }
        }
    }
}
private struct PDFPreview: NSViewRepresentable {
    let document: PDFDocument
    func makeNSView(context: Context) -> PDFView { let view = PDFView(); view.autoScales = true; view.document = document; return view }
    func updateNSView(_ nsView: PDFView, context: Context) {}
}
private struct QuickPreview: NSViewRepresentable {
    let url: URL
    func makeNSView(context: Context) -> QLPreviewView {
        let view = QLPreviewView(frame: .zero, style: .normal)!
        view.previewItem = url as NSURL
        return view
    }
    func updateNSView(_ nsView: QLPreviewView, context: Context) {}
}
