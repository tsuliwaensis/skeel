import SwiftUI
import SkeelCore

struct BrowserView: View {
    @Bindable var model: BrowserModel
    @AppStorage("sidebarWidth") private var sidebarWidth = 230.0
    @State private var typedPrefix = ""
    @State private var lastTyped = Date.distantPast
    @State private var columns: NavigationSplitViewVisibility = .all
    @State private var selectedBucket: String?
    private var sidebarFont = BrowserFont(.sidebar)
    private var sidebarHeaderFont = BrowserFont(.sidebarHeaders)
    private var columnHeaderFont = BrowserFont(.columnHeaders)
    private var mainFont = BrowserFont(.mainWindow)
    @AppStorage("tableColumns") private var customization = TableColumnCustomization<ObjectInfo>()
    private var inBucket: Bool { model.location?.bucket.isEmpty == false }

    var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            List(selection: $model.sidebarLocation) {
                Section {
                    ForEach(model.profiles) { profile in
                        sidebarRow(profile.name, symbol: "externaldrive.connected.to.line.below")
                            .tag(Location(profile.id))
                            .contextMenu { connectionActions(profile) }
                    }
                } header: { sidebarHeader("Connections") }
                if let location = model.location, !model.buckets.isEmpty {
                    Section {
                        ForEach(model.buckets) { bucket in
                            let root = Location(location.connection, bucket.name)
                            sidebarRow(bucket.name, symbol: "shippingbox").tag(root)
                                .simultaneousGesture(TapGesture().onEnded {
                                    if model.sidebarLocation == root, model.location != root { model.navigate(root) }
                                })
                        }
                    } header: { sidebarHeader("Buckets") }
                }
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: sidebarWidth, max: 400)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                if (180...400).contains(width) { sidebarWidth = width }
            }
            .safeAreaInset(edge: .bottom, alignment: .leading) {
                let connection = inBucket ? nil : model.currentProfile
                HStack(spacing: 4) {
                    Button { model.sheet = .connection(Connection()) } label: {
                        Label("New Connection", systemImage: "plus").frame(width: 24, height: 24)
                    }
                    .help("New Connection")
                    Button { if let connection { model.sheet = .remove(connection) } } label: {
                        Label("Delete Connection…", systemImage: "minus").frame(width: 24, height: 24)
                    }
                    .help("Delete Selected Connection…")
                    .disabled(connection == nil)
                }
                .buttonStyle(.borderless)
                .labelStyle(.iconOnly)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
            }
            .font(sidebarFont.font)
        } detail: {
            VStack(spacing: 0) {
                if inBucket {
                    HStack(spacing: 6) {
                        objectActions(model.selection(model.selected), inToolbar: true)
                        Spacer(minLength: 0)
                    }
                    .labelStyle(ObjectToolbarLabelStyle())
                    .buttonStyle(.borderless)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 3)
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel("Object actions")
                    Divider()
                    objectTable
                }
                else if let location = model.location { bucketBrowser(location) }
                else {
                    ContentUnavailableView {
                        Label("Select a connection", systemImage: "externaldrive.connected.to.line.below")
                    } actions: { Button("New Connection…") { model.sheet = .connection(Connection()) } }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                if model.queueOpen { Divider(); TransferQueueView(model: model).frame(maxHeight: 220) }
            }
            .font(mainFont.font)
            .navigationTitle("Skeel")
            .navigationSubtitle(model.location.map { location in
                location.bucket.isEmpty ? model.profiles.first { $0.id == location.connection }?.name ?? "" :
                    location.bucket + (location.prefix.isEmpty ? "" : "/" + location.prefix)
            } ?? "")
            .toolbar {
                ToolbarItemGroup {
                    Button { model.goBack() } label: { Label("Back", systemImage: "chevron.left") }.disabled(model.back.isEmpty)
                    Button { model.goForward() } label: { Label("Forward", systemImage: "chevron.right") }.disabled(model.forward.isEmpty)
                    if inBucket {
                        Button { model.uploadPanel(folders: false) } label: { Label("Upload Files", systemImage: "square.and.arrow.up") }
                        Button { model.sheet = .newFolder } label: { Label("New Folder", systemImage: "folder.badge.plus") }
                    } else if let profile = model.currentProfile {
                        Button { model.sheet = .newBucket(profile) } label: { Label("New Bucket…", systemImage: "plus") }
                            .help("New Bucket…")
                        connectionActions(profile)
                    }
                    Button { model.refresh() } label: { Label("Refresh", systemImage: "arrow.clockwise") }.disabled(model.location == nil)
                    Button { model.queueOpen.toggle() } label: { Label("Transfers", systemImage: "arrow.up.arrow.down.circle") }
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if let text = model.banner {
                    Text(text).padding(10).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8)).padding()
                        .task(id: text) { try? await Task.sleep(for: .seconds(3)); if !Task.isCancelled { model.banner = nil } }
                }
            }
        }
        .sheet(item: $model.sheet, onDismiss: {
            if let next = model.sheetAfterDismissal {
                model.sheetAfterDismissal = nil
                model.sheet = next
            }
        }) { sheet in SheetHost(model: model, sheet: sheet) }
        .alert("Skeel", isPresented: Binding(get: { model.message != nil }, set: { if !$0 { model.message = nil } })) {
            Button("OK") { model.message = nil }
        } message: { Text(model.message ?? "") }
    }

    private func sidebarRow(_ name: String, symbol: String) -> some View {
        // A sidebar Label can substitute its own text style for a plain title.
        Label {
            HStack { Text(verbatim: name).font(sidebarFont.font).lineLimit(1) }
        } icon: { Image(systemName: symbol) }
    }

    private func sidebarHeader(_ title: LocalizedStringKey) -> some View {
        HStack { Text(title).font(sidebarHeaderFont.font).lineLimit(1) }
    }

    private func bucketBrowser(_ location: Location) -> some View {
        let buckets = model.loading ? [] : model.visibleBuckets
        return Table(buckets, selection: $selectedBucket, sortOrder: $model.bucketSort) {
            TableColumn(Text("Bucket Name").font(columnHeaderFont.font), value: \.name) { bucket in
                Label {
                    Text(verbatim: bucket.name).font(mainFont.font)
                } icon: { Image(systemName: "shippingbox") }
            }
            TableColumn(Text("Last Modified").font(columnHeaderFont.font), value: \.timestampSort) { bucket in
                if let date = bucket.timestamp {
                    ModifiedTimestamp(date: date).font(mainFont.font).help("Bucket timestamp reported by S3: " + date.formatted())
                } else { Text("—").font(mainFont.font).help("Bucket timestamp unavailable") }
            }
        }
        .background(TableHeaderHeight(font: columnHeaderFont.nativeFont))
        .accessibilityIdentifier("bucketList")
        .contextMenu(forSelectionType: String.self) { _ in } primaryAction: { ids in
            if let name = ids.first { model.navigate(Location(location.connection, name)) }
        }
        .onKeyPress(.return) {
            guard let name = selectedBucket, buckets.contains(where: { $0.name == name }) else { return .ignored }
            model.navigate(Location(location.connection, name))
            return .handled
        }
        .onChange(of: location.connection) { selectedBucket = nil }
        .onDisappear { selectedBucket = nil }
        .overlay {
            if model.loading { ProgressView("Loading buckets…") }
            else if buckets.isEmpty {
                ContentUnavailableView(model.buckets.isEmpty ? "No buckets" : "No matching buckets", systemImage: "shippingbox")
            }
        }
        .searchable(text: $model.filter, placement: .toolbar, prompt: "Filter buckets")
    }

    private var objectTable: some View {
        let rows = model.rows
        return Table(rows, selection: $model.selected, sortOrder: $model.sort, columnCustomization: $customization) {
            TableColumn(Text("Name").font(columnHeaderFont.font), sortUsing: ObjectSortColumn.name.comparator) { row in
                HStack(spacing: 5) {
                    if row.isFolder {
                        Button { model.toggle(row) } label: {
                            Image(systemName: model.expanded.contains(row.key) ? "chevron.down" : "chevron.right")
                        }.accessibilityLabel("Expand or collapse " + row.name).buttonStyle(.plain)
                    }
                    FilePromiseIcon(row: row, model: model).frame(width: 16, height: 16)
                    if model.renamingKey == row.key {
                        InlineRenameField(name: row.name, font: mainFont.nativeFont) { model.finishRename(row, name: $0) } cancel: {
                            if model.renamingKey == row.key { model.renamingKey = nil }
                        }.id(row.key)
                    } else {
                        Text(row.name).lineLimit(1)
                    }
                }.font(mainFont.font).padding(.leading, indentation(row))
            }.width(min: 150, ideal: 300).customizationID("name")
            TableColumn(Text("Type").font(columnHeaderFont.font), sortUsing: ObjectSortColumn.type.comparator) { Text($0.contentType).font(mainFont.font) }.customizationID("type")
            TableColumn(Text("Storage Class").font(columnHeaderFont.font), sortUsing: ObjectSortColumn.storage.comparator) { row in storage(row).font(mainFont.font) }.customizationID("storage")
            TableColumn(Text("Size").font(columnHeaderFont.font), sortUsing: ObjectSortColumn.size.comparator) { row in
                if row.isFolder {
                    Button(model.folderSizes[row.key].map(bytes) ?? "—") { model.folderSize(row) }.buttonStyle(.plain).font(mainFont.font).help("Calculate folder size")
                } else { Text(bytes(row.size)).font(mainFont.font) }
            }.customizationID("size")
            TableColumn(Text("Modified").font(columnHeaderFont.font), sortUsing: ObjectSortColumn.modified.comparator) { row in
                if let date = row.modified { ModifiedTimestamp(date: date).font(mainFont.font) }
            }.customizationID("modified")
        }
        .background(TableHeaderHeight(font: columnHeaderFont.nativeFont))
        .contextMenu(forSelectionType: String.self) { ids in objectActions(model.selection(ids)) }
            primaryAction: { ids in if model.renamingKey == nil, let row = model.selection(ids).first, ids.count == 1 { model.open(row) } }
        .searchable(text: $model.filter, placement: .toolbar, prompt: "Filter objects")
        .onChange(of: model.sortColumn, initial: true) { _, column in
            if customization[visibility: column.id] == .hidden { customization[visibility: column.id] = .visible }
        }
        .onChange(of: model.renamingKey) { _, key in
            if key != nil, customization[visibility: "name"] == .hidden { customization[visibility: "name"] = .visible }
        }
        .onChange(of: model.selected) { _, selection in
            if let key = model.renamingKey, selection != [key] { model.renamingKey = nil }
        }
        .onDeleteCommand {
            if model.renamingKey == nil { ObjectAction.delete.perform(on: model.selection(model.selected), in: model) }
        }
        .onKeyPress(.return) {
            guard model.renamingKey == nil, model.selected.count == 1, let row = model.selection(model.selected).first else { return .ignored }
            model.open(row)
            return .handled
        }
        .onKeyPress(characters: .alphanumerics) { key in
            guard model.renamingKey == nil else { return .ignored }
            if key.modifiers == .control {
                switch key.characters.lowercased() {
                case "a": model.selected = Set(rows.map(\.key)); return .handled
                case "i":
                    if let row = model.selection(model.selected).first, model.selected.count == 1, !row.isFolder {
                        model.sheet = .info(row, edit: false)
                        return .handled
                    }
                default: break
                }
            }
            guard key.modifiers.subtracting(.shift).isEmpty else { return .ignored }
            let now = Date.now
            if now.timeIntervalSince(lastTyped) > 0.8 { typedPrefix = "" }
            typedPrefix += key.characters.lowercased()
            lastTyped = now
            if let match = rows.first(where: { $0.name.lowercased().hasPrefix(typedPrefix) }) {
                model.selected = [match.key]
                return .handled
            }
            return .ignored
        }
        .dropDestination(for: URL.self) { urls, _ in model.upload(urls); return !urls.isEmpty }
        .overlay {
            if model.loading { ProgressView("Loading objects…") }
            else if rows.isEmpty { ContentUnavailableView(model.filter.isEmpty ? "Empty folder" : "No matching objects", systemImage: "folder") }
        }
    }

    private func indentation(_ row: ObjectInfo) -> CGFloat {
        let relative = row.key.dropFirst(model.location?.prefix.count ?? 0)
        return CGFloat(max(0, relative.split(separator: "/").count - 1)) * 15
    }
    private func bytes(_ n: Int) -> String { ByteCountFormatter.string(fromByteCount: Int64(n), countStyle: .file) }
    @ViewBuilder private func storage(_ row: ObjectInfo) -> some View {
        switch row.restore {
        case .inProgress:
            if let group = model.pendingRestore(for: row.key), let estimate = group.estimatedReady(for: row.key) {
                TimelineView(.everyMinute) { _ in
                    Label(restoreCountdown(until: estimate, at: .now, tier: group.tier), systemImage: "clock")
                }
                .help("Restoring (\(group.tier.rawValue)) · Estimated ready \(estimate.formatted())")
            } else {
                Label("Restoring · ETA unknown", systemImage: "clock")
            }
        case .restored(let date): Label("Restored until " + date.formatted(date: .abbreviated, time: .omitted), systemImage: "checkmark")
        case .archived: Label(row.storageClass, systemImage: "snowflake")
        case .notArchived: Text(row.isFolder ? "—" : row.storageClass)
        }
    }
    @ViewBuilder private func connectionActions(_ profile: Connection) -> some View {
        Button { model.sheet = .connection(profile) } label: { Label("Edit Connection…", systemImage: "pencil") }
            .help("Edit Connection…")
        Button(role: .destructive) { model.sheet = .remove(profile) } label: { Label("Delete Connection…", systemImage: "trash") }
            .help("Delete Connection…")
    }

    @ViewBuilder private func objectActions(_ items: [ObjectInfo], inToolbar: Bool = false) -> some View {
        ForEach(ObjectAction.allCases, id: \.self) { action in
            let available = action.isAvailable(for: items)
            if available || (inToolbar && items.isEmpty && action.visibleWithoutSelection) {
                if action == .delete && !inToolbar { Divider() }
                Button(role: action == .delete ? .destructive : nil) {
                    action.perform(on: items, in: model)
                } label: {
                    Label(action.rawValue, systemImage: action.symbol)
                }
                .accessibilityLabel(action.rawValue)
                .help(action.rawValue)
                .disabled(!available)
            }
        }
    }
}

nonisolated func restoreCountdown(until estimate: Date, at now: Date, tier: RestoreTier) -> String {
    let remaining = estimate.timeIntervalSince(now)
    guard remaining > 0 else { return "Restoring · Estimate passed" }
    let duration = Duration.seconds(ceil(remaining / 60) * 60)
    return "≈ " + duration.formatted(.units(allowed: [.hours, .minutes], width: .narrow)) + " left · " + tier.rawValue
}

private struct ModifiedTimestamp: View {
    let date: Date
    @State private var now = Date.now

    var body: some View {
        let recent = date.addingTimeInterval(-60)..<date.addingTimeInterval(60)
        Group {
            if recent.contains(now) {
                Text("Just now")
            } else {
                Text(date, format: .relative(presentation: .numeric))
            }
        }
        .help(date.formatted())
        .task(id: date) {
            now = .now
            for boundary in [recent.lowerBound, recent.upperBound] {
                let delay = boundary.timeIntervalSinceNow
                guard delay > 0 else { continue }
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                now = .now
            }
        }
    }
}

private struct InlineRenameField: NSViewRepresentable {
    let name: String
    let font: NSFont
    let submit: (String) -> Void
    let cancel: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(field: self) }

    func makeNSView(context: Context) -> NameField {
        let field = NameField(string: name)
        field.delegate = context.coordinator
        field.setAccessibilityLabel("Object name")
        field.setAccessibilityIdentifier("inlineRename")
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }

    func updateNSView(_ nsView: NameField, context: Context) {
        context.coordinator.field = self
        nsView.font = font
    }

    final class NameField: NSTextField {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            // Let the table finish installing the cell before taking keyboard focus.
            guard window != nil else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.window?.makeFirstResponder(self)
            }
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var field: InlineRenameField

        init(field: InlineRenameField) { self.field = field }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
            switch command {
            case #selector(NSResponder.insertNewline(_:)): field.submit(textView.string)
            case #selector(NSResponder.cancelOperation(_:)): field.cancel()
            default: return false
            }
            return true
        }

        func controlTextDidEndEditing(_ notification: Notification) {
            guard let nameField = notification.object as? NameField else { return }
            DispatchQueue.main.async { [weak self, weak nameField] in
                guard let nameField, nameField.window != nil, nameField.currentEditor() == nil else { return }
                self?.field.cancel()
            }
        }
    }
}

private struct ObjectToolbarLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.icon
            .frame(width: 28, height: 28)
            .contentShape(Rectangle())
    }
}

extension ObjectInfo {
    nonisolated var modifiedSort: Date { modified ?? .distantPast }
}
