import SwiftUI
import SkeelCore

private struct Header: Identifiable {
    let id = UUID()
    var key: String
    var value: String
}
struct InfoSheet: View {
    let model: BrowserModel
    let item: ObjectInfo
    let edit: Bool
    @State private var info: ObjectMetadata?
    @State private var fields = [Header]()
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        ActionSheet(title: edit ? "Edit Headers" : "Get Info", action: edit ? "Save" : "Done", enabled: !edit || info != nil) {
            if let info {
                Form {
                    LabeledContent("Key", value: item.key).textSelection(.enabled)
                    if edit {
                        TextField("Content-Type", text: binding(\.contentType))
                            .accessibilityLabel("Content-Type").accessibilityIdentifier("contentType")
                        TextField("Cache-Control", text: binding(\.cacheControl))
                            .accessibilityLabel("Cache-Control").accessibilityIdentifier("cacheControl")
                        TextField("Content-Disposition", text: binding(\.contentDisposition))
                            .accessibilityLabel("Content-Disposition").accessibilityIdentifier("contentDisposition")
                        TextField("Content-Encoding", text: binding(\.contentEncoding))
                            .accessibilityLabel("Content-Encoding").accessibilityIdentifier("contentEncoding")
                        TextField("Content-Language", text: binding(\.contentLanguage))
                            .accessibilityLabel("Content-Language").accessibilityIdentifier("contentLanguage")
                        Section("User Metadata") {
                            ForEach($fields) { $field in
                                HStack {
                                    TextField("Key", text: $field.key)
                                    TextField("Value", text: $field.value)
                                    Button { fields.removeAll { $0.id == field.id } } label: { Label("Remove", systemImage: "minus.circle") }.labelStyle(.iconOnly)
                                }
                            }
                            Button("Add Header") { fields.append(Header(key: "", value: "")) }
                        }
                    } else {
                        LabeledContent("Size", value: info.size.formatted(.byteCount(style: .file)))
                        LabeledContent("Modified", value: info.modified?.formatted() ?? "—")
                        LabeledContent("ETag", value: info.eTag ?? "—")
                        LabeledContent("Storage Class", value: info.storageClass)
                        ForEach([("Content-Type",info.contentType),("Cache-Control",info.cacheControl),("Content-Disposition",info.contentDisposition),
                                 ("Content-Encoding",info.contentEncoding),("Content-Language",info.contentLanguage)], id: \.0) { pair in
                            if let value = pair.1 { LabeledContent(pair.0, value: value) }
                        }
                        ForEach(info.metadata.keys.sorted(), id: \.self) { key in LabeledContent(key, value: info.metadata[key] ?? "") }
                        switch info.restore {
                        case .archived: Text("Archived. Restore to access"); Button("Restore…") { model.sheet = .restore([item]) }
                        case .inProgress:
                            Text("Restore in progress")
                            if let group = model.pendingRestore(for: item.key), let estimate = group.estimatedReady(for: item.key) {
                                LabeledContent(group.tier.rawValue, value: group.requested.formatted())
                                LabeledContent("Estimated ready", value: estimate.formatted())
                            }
                        case .restored(let date): LabeledContent("Restored until", value: date.formatted()); Button("Extend…") { model.sheet = .restore([item]) }
                        case .notArchived: EmptyView()
                        }
                    }
                }.formStyle(.grouped).frame(height: edit ? 380 : 310)
            } else if let error { Text(error).foregroundStyle(.red) }
            else { ProgressView() }
        } perform: {
            if edit, var info, let location = model.location {
                info.metadata = [:]
                for field in fields {
                    let key = field.key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    guard !key.isEmpty, info.metadata[key] == nil else { throw SkeelError("Metadata keys must be nonempty and unique.") }
                    info.metadata[key] = field.value
                }
                try await model.service(location.connection).editHeaders(location.bucket, item.key, info)
                model.refresh()
            }
        }.task {
            guard let location = model.location else { return }
            do {
                let result = try await model.service(location.connection).head(location.bucket, item.key)
                info = result
                fields = result.metadata.sorted { $0.key < $1.key }.map { Header(key: $0.key, value: $0.value) }
            } catch { self.error = describeError(error) }
        }
    }
    private func binding(_ key: WritableKeyPath<ObjectMetadata,String?>) -> Binding<String> {
        Binding(get: { info?[keyPath: key] ?? "" }, set: { info?[keyPath: key] = $0.isEmpty ? nil : $0 })
    }
}
