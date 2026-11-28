import SkeelCore
import SwiftUI

struct StorageClassSheet: View {
    let model: BrowserModel
    let item: ObjectInfo
    let location: Location
    @State private var destination: ObjectStorageClass?
    @State private var preserveMetadata = true
    @State private var preserveTags = true

    var body: some View {
        ActionSheet(title: "Change Storage Class", action: "Change",
                    enabled: destination != nil && item.restore != .archived && item.restore != .inProgress) {
            Form {
                LabeledContent("Object", value: item.key).textSelection(.enabled)
                LabeledContent("Current class", value: ObjectStorageClass(rawValue: item.storageClass)?.name ?? item.storageClass)
                Picker("New class", selection: $destination) {
                    Text("Choose a storage class").tag(nil as ObjectStorageClass?)
                    ForEach(ObjectStorageClass.destinations(from: item.storageClass), id: \.self) { option in
                        Text(option.name).tag(Optional(option))
                    }
                }
                Toggle("Preserve metadata", isOn: $preserveMetadata)
                    .help("Clear to remove user metadata and reset content headers to S3 defaults.")
                Toggle("Preserve tags", isOn: $preserveTags)
                    .help("Clear to remove all object tags.")
            }
            if !preserveMetadata { Text("User metadata will be removed and content headers reset.").font(.callout) }
            if !preserveTags { Text("All object tags will be removed.").font(.callout) }
            if item.restore == .archived {
                HStack {
                    Text("Restore this object before changing its storage class.")
                    Button("Restore…") { model.sheet = .restore([item]) }
                }
            } else if item.restore == .inProgress {
                Text("You can change the storage class when the restore finishes.")
            }
        } perform: {
            guard let destination else { return }
            let service = try await model.service(location.connection)
            await model.manager.enqueue("Change storage class of " + item.key + " to " + destination.name,
                kind: .storageClass, source: location, selection: [item]) { [preserveMetadata, preserveTags, item, location] progress in
                try await service.changeStorageClass(location.bucket, item: item, to: destination,
                    preserveMetadata: preserveMetadata, preserveTags: preserveTags, progress: progress)
            }
            model.queueOpen = true
        }
    }
}
