import SwiftUI
import SkeelCore

struct TransferQueueView: View {
    let model: BrowserModel
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Transfers").font(.headline)
                Spacer()
                Button("Clear Finished") { Task { await model.manager.clearFinished() } }
                Button { model.queueOpen = false } label: { Label("Collapse", systemImage: "chevron.down") }.labelStyle(.iconOnly)
            }.padding(8)
            List(model.transfers.reversed()) { row in
                HStack {
                    VStack(alignment: .leading) {
                        Text(row.title).lineLimit(1)
                        Text(row.error ?? row.status.rawValue.capitalized).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                    Spacer()
                    if row.kind == .restore, let count = row.objectCount { Text("\(Int((row.fraction * Double(count)).rounded())) of \(count) objects").font(.caption) }
                    if row.status == .failed, row.error?.contains("This object is archived") == true, let source = row.source {
                        Button("Restore…") { model.navigate(source); model.sheet = .restore(row.selection) }
                    }
                    if row.status == .running { ProgressView(value: row.fraction).frame(width: 110) }
                    if [.queued,.running].contains(row.status) { Button("Cancel") { Task { await model.manager.cancel(row.id) } } }
                    if [.failed,.cancelled].contains(row.status) { Button("Retry") { Task { await model.manager.retry(row.id) } } }
                    if row.status == .done, let url = row.file {
                        Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                    }
                }
            }.overlay { if model.transfers.isEmpty { Text("No transfers").foregroundStyle(.secondary) } }
        }
    }
}
