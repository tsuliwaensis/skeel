import SwiftUI
import SkeelCore

struct SheetHost: View {
    let model: BrowserModel
    let sheet: BrowserSheet
    var body: some View {
        Group {
            switch sheet {
            case .connection(let profile): ConnectionForm(model: model, profile: profile)
            case .remove(let profile):
                ActionSheet(title: "Delete Connection", action: "Delete", destructive: true) {
                    Text("Remove “\(profile.name)” and its saved credentials from Skeel?")
                } perform: { try await model.remove(profile) }
            case .newFolder: NewFolderSheet(model: model)
            case .newBucket(let profile): NewBucketSheet(model: model, profile: profile)
            case .delete(let items, let location): DeleteSheet(model: model, items: items, location: location)
            case .copy(let items, let move): CopySheet(model: model, items: items, move: move)
            case .info(let item, let edit): InfoSheet(model: model, item: item, edit: edit)
            case .storageClass(let item, let location): StorageClassSheet(model: model, item: item, location: location)
            case .presign(let item, let location): PresignedURLSheet(model: model, item: item, location: location)
            case .preview(let item): PreviewSheet(model: model, item: item)
            case .restore(let items): RestoreSheet(model: model, items: items)
            }
        }
        .frame(width: width, height: height)
        .presentationSizing(.fitted)
    }
    private var width: CGFloat {
        if case .connection = sheet { return 620 }
        if case .preview = sheet { return 680 }
        return 480
    }
    // Reserve the final content size while an object or prefix is loading.
    private var height: CGFloat? {
        switch sheet {
        case .connection: 420
        case .preview: 460
        case .info(_, let edit): edit ? 505 : 435
        case .copy: 505
        case .restore: 420
        case .delete: 355
        default: nil
        }
    }
}
struct ActionSheet<Content: View>: View {
    let title: String
    let action: String
    var enabled = true
    var destructive = false
    @ViewBuilder var content: () -> Content
    var perform: () async throws -> Void
    @State private var busy = false
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(title).font(.title2.weight(.semibold))
            content()
            if let error { Text(error).foregroundStyle(.red).textSelection(.enabled) }
            HStack {
                if busy { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).disabled(busy)
                Button(action, role: destructive ? .destructive : nil) {
                    busy = true
                    Task {
                        do { try await perform(); dismiss() }
                        catch { self.error = describeError(error); busy = false }
                    }
                }.keyboardShortcut(.defaultAction).disabled(!enabled || busy)
            }
        }.padding(20).interactiveDismissDisabled(busy)
    }
}

struct ConnectionForm: View {
    let model: BrowserModel
    @State var profile: Connection
    @State private var secret = ""
    @State private var testMessage = ""
    @State private var testing = false
    var body: some View {
        ActionSheet(title: model.profiles.contains(where: { $0.id == profile.id }) ? "Edit Connection" : "New Connection", action: "Save", enabled: !testing) {
            Form {
                TextField("Name", text: $profile.name)
                TextField("Region", text: $profile.region)
                TextField("Access Key ID", text: $profile.accessKeyID)
                SecureField("Secret Access Key", text: $secret, prompt: Text(model.profiles.contains { $0.id == profile.id } ? "Keep saved secret" : "Required"))
                TextField("Buckets", text: optional($profile.bucketFilter), prompt: Text("Optional, separated by commas"))
            }.formStyle(.grouped)
            HStack {
                Button("Test Connection") {
                    testing = true
                    Task {
                        do {
                            let value = secret.isEmpty ? try await model.store.secret(for: profile.id) : secret
                            try await S3Service(profile: profile, secret: value).test()
                            testMessage = "Connection succeeded."
                        } catch { testMessage = describeError(error, scoped: !profile.buckets.isEmpty) }
                        testing = false
                    }
                }.disabled(testing)
                if testing { ProgressView().controlSize(.small) }
                Text(testMessage).font(.callout)
            }
        } perform: {
            profile.name = profile.name.trimmingCharacters(in: .whitespacesAndNewlines)
            profile.region = profile.region.trimmingCharacters(in: .whitespacesAndNewlines)
            profile.accessKeyID = profile.accessKeyID.trimmingCharacters(in: .whitespacesAndNewlines)
            try await model.save(profile, secret: secret)
        }
    }
}
func optional(_ value: Binding<String?>) -> Binding<String> {
    Binding(get: { value.wrappedValue ?? "" }, set: { value.wrappedValue = $0.isEmpty ? nil : $0 })
}

struct NewBucketSheet: View {
    let model: BrowserModel
    let profile: Connection
    @State private var name = ""
    @FocusState private var editingName: Bool
    private var bucketName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        ActionSheet(title: "New Bucket", action: "Create", enabled: !bucketName.isEmpty) {
            TextField("Bucket Name", text: $name).textFieldStyle(.roundedBorder).focused($editingName)
            LabeledContent("Region", value: profile.region)
            if !profile.buckets.isEmpty {
                Text("The new bucket will be added to this connection’s bucket list.").font(.callout)
            }
        } perform: {
            try await model.createBucket(bucketName, in: profile)
        }
        .onAppear { editingName = true }
    }
}

struct NewFolderSheet: View {
    let model: BrowserModel
    @State private var name = ""
    var body: some View {
        ActionSheet(title: "New Folder", action: "Create", enabled: !name.isEmpty) {
            TextField("Name", text: $name).textFieldStyle(.roundedBorder)
        } perform: {
            guard let location = model.location else { throw SkeelError("Choose a bucket.") }
            guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !name.hasPrefix("/") else { throw SkeelError("Enter a relative name.") }
            try await model.service(location.connection).createFolder(location.bucket, key: location.prefix + name + (name.hasSuffix("/") ? "" : "/"))
            model.refresh()
        }
    }
}
struct DeleteSheet: View {
    let model: BrowserModel
    let items: [ObjectInfo]
    let location: Location
    @State private var keys = [String]()
    @State private var error: String?
    @State private var loading = true
    var body: some View {
        ActionSheet(title: "Delete Objects", action: "Delete", enabled: !loading && !keys.isEmpty, destructive: true) {
            if loading { ProgressView("Listing objects…") }
            else if let error { Text(error).foregroundStyle(.red) }
            else {
                Text("Delete \(keys.count) objects from this bucket?")
                List(keys, id: \.self) { Text($0) }.frame(height: 200)
            }
        } perform: {
            let service = try await model.service(location.connection)
            let confirmed = keys
            await model.manager.enqueue("Delete " + String(confirmed.count) + " objects", kind: .delete, source: location) { progress in
                try await service.delete(location.bucket, keys: confirmed)
                await progress(1)
            }
            model.queueOpen = true
        }.task {
            do { keys = try await model.service(location.connection).contents(items, bucket: location.bucket).map(\.key) }
            catch { self.error = describeError(error) }
            loading = false
        }
    }
}
