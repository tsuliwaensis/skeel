import SwiftUI
import SkeelCore

@main
struct SkeelApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = BrowserModel()
    var body: some Scene {
        Window("Skeel", id: "main") {
            BrowserView(model: model)
                .background(WindowAttachment(delegate: delegate))
                .frame(minWidth: 900, minHeight: 560)
                .focusedSceneValue(\.browser, model)
                .task { await model.start() }
        }
        .defaultSize(width: 1200, height: 780)
        .commands { BrowserCommands() }

        Settings { BrowserSettingsView() }
            .defaultSize(width: 600, height: 600)
            .windowResizability(.contentSize)

        Window("About Skeel", id: "about") { AboutView() }
            .windowResizability(.contentSize)
            .defaultPosition(.center)
            .defaultLaunchBehavior(.suppressed)
            .restorationBehavior(.disabled)
            .commandsRemoved()

        Window("License", id: "license") { LicenseView() }
            .defaultSize(width: 740, height: 560)
            .defaultPosition(.center)
            .defaultLaunchBehavior(.suppressed)
            .restorationBehavior(.disabled)
            .commandsRemoved()

        Window("Third-Party Notices", id: "notices") { ThirdPartyNoticesView() }
            .defaultSize(width: 740, height: 560)
            .defaultPosition(.center)
            .defaultLaunchBehavior(.suppressed)
            .restorationBehavior(.disabled)
            .commandsRemoved()
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var mainWindow: NSWindow?
    private var closeDelegate: MainWindowDelegate?

    func attach(_ window: NSWindow) {
        guard mainWindow !== window || window.delegate !== closeDelegate else { return }
        mainWindow = window
        let proxy = MainWindowDelegate(forwardingTo: window.delegate)
        closeDelegate = proxy
        window.delegate = proxy
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows { mainWindow?.makeKeyAndOrderFront(nil) }
        return true
    }
}

private final class MainWindowDelegate: NSObject, NSWindowDelegate {
    // Objective-C forwarding can query this immutable delegate reference without invoking a window action.
    private nonisolated(unsafe) let original: NSWindowDelegate?
    init(forwardingTo original: NSWindowDelegate?) { self.original = original }
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        sender.orderOut(nil)
        return false
    }
    override nonisolated func responds(to selector: Selector!) -> Bool {
        super.responds(to: selector) || original?.responds(to: selector) == true
    }
    override nonisolated func forwardingTarget(for selector: Selector!) -> Any? {
        original
    }
}

private struct WindowAttachment: NSViewRepresentable {
    let delegate: AppDelegate
    func makeNSView(context: Context) -> AttachmentView {
        let view = AttachmentView()
        view.attached = { delegate.attach($0) }
        return view
    }
    func updateNSView(_ nsView: AttachmentView, context: Context) {}
    final class AttachmentView: NSView {
        var attached: ((NSWindow) -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { attached?(window) }
        }
    }
}
extension FocusedValues {
    @Entry var browser: BrowserModel?
}
struct BrowserCommands: Commands {
    @Environment(\.openWindow) private var openWindow
    @FocusedValue(\.browser) private var model
    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button("About Skeel") { openWindow(id: "about") }
        }
        CommandGroup(replacing: .newItem) {
            Button("New Connection…") { model?.sheet = .connection(Connection()) }.keyboardShortcut("n")
            Button("New Folder…") { model?.sheet = .newFolder }.keyboardShortcut("n", modifiers: [.command,.shift]).disabled(!inBucket)
            Divider()
            Button("Upload Files…") { model?.uploadPanel(folders: false) }.keyboardShortcut("u").disabled(!inBucket)
            Button("Upload Folder…") { model?.uploadPanel(folders: true) }.disabled(!inBucket)
            Button("Get Info") { if let item = items.first { model?.sheet = .info(item, edit: false) } }
                .keyboardShortcut("i").disabled(items.count != 1 || items.first?.isFolder == true)
            Button("Restore…") { model?.sheet = .restore(items) }.disabled(!items.canRestore)
        }
        CommandGroup(after: .toolbar) {
            Menu("Sort By") {
                Picker("Sort By", selection: Binding(get: { model?.sortColumn ?? .name }, set: { model?.sortColumn = $0 })) {
                    ForEach(ObjectSortColumn.allCases, id: \.self) { column in
                        Text(column.rawValue).tag(column)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }
            .disabled(!inBucket)
            Divider()
            Button("Refresh") { model?.refresh() }.keyboardShortcut("r").disabled(model?.location == nil)
            Button("Transfers") { model?.queueOpen.toggle() }.keyboardShortcut("j")
        }
        CommandGroup(replacing: .help) {
            Button("License") { openWindow(id: "license") }
            Button("Third-Party Notices") { openWindow(id: "notices") }
        }
    }
    private var inBucket: Bool { model?.location?.bucket.isEmpty == false }
    private var items: [ObjectInfo] { model.map { $0.selection($0.selected) } ?? [] }
}
extension Array where Element == ObjectInfo {
    var canRestore: Bool { contains { $0.isFolder || $0.archive != .none || $0.restore == .inProgress } }
}
