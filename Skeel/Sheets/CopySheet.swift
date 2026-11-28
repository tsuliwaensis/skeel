import SwiftUI
import SkeelCore

struct CopySheet: View {
    let model: BrowserModel
    let items: [ObjectInfo]
    let move: Bool
    @State private var connection = ""
    @State private var buckets = [String]()
    @State private var destination: Location?
    @State private var children = [Location: [Location]]()
    @State private var expanded = Set<Location>()
    @State private var newName = ""
    @State private var creating = false
    @State private var error: String?
    var body: some View {
        ActionSheet(title: move ? "Move To" : "Copy To", action: move ? "Move" : "Copy", enabled: destination != nil) {
            Picker("Connection", selection: $connection) {
                ForEach(model.profiles) { Text($0.name).tag($0.id) }
            }
            List(selection: $destination) {
                ForEach(buckets, id: \.self) { bucket in
                    tree(Location(connection, bucket), name: bucket, level: 0)
                }
            }.frame(height: 260)
            if let destination {
                Text(destination.bucket + "/" + destination.prefix).font(.caption).textSelection(.enabled)
                if creating {
                    HStack {
                        TextField("Folder name", text: $newName)
                        Button("Create") {
                            Task { do {
                                let key = destination.prefix + newName + "/"
                                try await model.service(connection).createFolder(destination.bucket, key: key)
                                try await expand(destination)
                                self.destination = Location(connection, destination.bucket, key)
                                creating = false
                                newName = ""
                            } catch { self.error = describeError(error) } }
                        }.disabled(newName.isEmpty || newName.contains("/"))
                    }
                } else { Button("New Folder…") { creating = true } }
            }
            if let error { Text(error).foregroundStyle(.red) }
        } perform: {
            guard let source = model.location, let destination else { throw SkeelError("Choose a destination.") }
            try await model.copy(items, from: source, to: destination, move: move)
        }.onAppear { connection = model.location?.connection ?? "" }
        .task(id: connection) {
            buckets = []; children = [:]; expanded = []; destination = nil
            guard !connection.isEmpty else { return }
            do { let names = try await model.service(connection).buckets(); try Task.checkCancellation(); buckets = names }
            catch { if !Task.isCancelled { self.error = describeError(error) } }
        }
    }
    private func expand(_ location: Location) async throws {
        let rows = try await model.service(location.connection).list(location.bucket, prefix: location.prefix)
        guard connection == location.connection else { return }
        children[location] = rows.filter(\.isFolder).map { Location(connection, location.bucket, $0.key) }
        expanded.insert(location)
    }
    private func tree(_ location: Location, name: String, level: Int) -> AnyView {
        AnyView(Group {
            HStack {
                Button {
                    if expanded.remove(location) == nil {
                        Task { do { try await expand(location) } catch { self.error = describeError(error) } }
                    }
                } label: { Image(systemName: expanded.contains(location) ? "chevron.down" : "chevron.right") }
                .buttonStyle(.plain).accessibilityLabel("Expand or collapse " + name)
                Label(name, systemImage: level == 0 ? "shippingbox" : "folder")
            }.padding(.leading, CGFloat(level * 15)).tag(location)
            if expanded.contains(location) {
                ForEach(children[location] ?? [], id: \.self) { child in
                    tree(child, name: String(child.prefix.dropFirst(location.prefix.count).dropLast()), level: level + 1)
                }
            }
        })
    }
}
