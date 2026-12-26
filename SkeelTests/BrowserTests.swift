import AppKit
import SwiftUI
import Testing
import SkeelCore
@testable import Skeel

@MainActor @Test func launchRestoresOnlyAnOptedInSavedConnection() throws {
    let suite = "skeel-startup-" + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let profile = Connection(id: "studio", name: "Studio")
    let previous = Location(profile.id, "archive", "photos/")
    let model = BrowserModel(profiles: [profile], preferences: defaults)
    defaults.set(try JSONEncoder().encode(previous), forKey: "location")
    #expect(model.launchLocation == nil)
    defaults.set(true, forKey: rememberPreviousConnectionKey)
    #expect(model.launchLocation == previous)
    #expect(BrowserModel(profiles: [], preferences: defaults).launchLocation == nil)
    defaults.set(false, forKey: rememberPreviousConnectionKey)
    #expect(model.launchLocation == nil)
    defaults.removeObject(forKey: "location")
    defaults.set(true, forKey: rememberPreviousConnectionKey)
    #expect(model.launchLocation == nil)
}

@MainActor @Test func filteringBucketsPreservesTheSidebarListingAndSortOrder() {
    let model = BrowserModel(preferences: nil)
    let names = ["studio-backup", "photos", "studio-media"]
    model.buckets = names.map { BucketEntry(name: $0) }
    model.bucketSort = [KeyPathComparator(\BucketEntry.name, order: .reverse)]
    model.filter = "TuDiO"
    #expect(model.visibleBuckets.map(\.name) == ["studio-media", "studio-backup"])
    model.filter = "missing"
    #expect(model.visibleBuckets.isEmpty)
    #expect(model.buckets.map(\.name) == names)
    model.filter = ""
    #expect(model.visibleBuckets.map(\.name) == ["studio-media", "studio-backup", "photos"])
}

@MainActor @Test func tableSortsSurviveRelaunch() throws {
    let suite = "skeel-preferences-" + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let model = BrowserModel(preferences: defaults)
    model.sort = [KeyPathComparator(\ObjectInfo.size, order: .reverse), KeyPathComparator(\.name)]
    model.bucketSort = [KeyPathComparator(\BucketEntry.timestampSort, order: .reverse)]

    let relaunched = BrowserModel(preferences: defaults)
    #expect(relaunched.bucketSort.first?.keyPath == \BucketEntry.timestampSort)
    #expect(relaunched.bucketSort.first?.order == .reverse)
    #expect(relaunched.sort.map(\.keyPath) == [\ObjectInfo.size, \ObjectInfo.name])
    #expect(relaunched.sort.first?.order == .reverse)
    relaunched.location = Location("alpha", "test")
    relaunched.children[""] = [ObjectInfo(key: "big", size: 100), ObjectInfo(key: "dir/"), ObjectInfo(key: "small", size: 5)]
    relaunched.expanded = ["dir/"]
    relaunched.children["dir/"] = [ObjectInfo(key: "dir/file", size: 50), ObjectInfo(key: "dir/sub/")]
    #expect(relaunched.rows.map(\.key) == ["dir/", "dir/sub/", "dir/file", "big", "small"])
}

@MainActor @Test func restoredSortMarksTheNativeHeader() async throws {
    let suite = "skeel-header-" + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let previous = BrowserModel(preferences: defaults)
    previous.sort = [KeyPathComparator(\ObjectInfo.size, order: .reverse)]
    previous.bucketSort = [KeyPathComparator(\BucketEntry.timestampSort, order: .reverse)]
    defaults.set(32.0, forKey: "mainWindowFontSize")
    defaults.set("Menlo", forKey: "mainWindowFontFamily")
    defaults.set("Georgia", forKey: "columnHeadersFontFamily")
    defaults.set(36.0, forKey: "columnHeadersFontSize")
    let model = BrowserModel(preferences: defaults)
    model.location = Location("test", "bucket")
    model.children[""] = [ObjectInfo(key: "example", size: 1)]
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 600),
                          styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let host = NSHostingView(rootView: BrowserView(model: model).defaultAppStorage(defaults))
    window.contentView = host
    window.orderFront(nil)
    func findTable(in view: NSView, columns: Int) -> NSTableView? {
        if let table = view as? NSTableView, table.tableColumns.count == columns { return table }
        return view.subviews.lazy.compactMap { findTable(in: $0, columns: columns) }.first
    }
    try await Task.sleep(for: .milliseconds(250))
    let table = try #require(findTable(in: host, columns: 5))
    func checkHeaders(_ table: NSTableView, family: String, points: CGFloat) throws {
        let header = try #require(table.headerView)
        let selectedFont = try #require(NSFont(descriptor: NSFontDescriptor(fontAttributes: [.family: family]), size: points))
        for column in table.tableColumns {
            let title = column.headerCell.attributedStringValue
            let font = try #require(title.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
            #expect(font.fontName == selectedFont.fontName)
            #expect(font.pointSize == points)
            #expect(header.bounds.height >= ceil(font.ascender - font.descender))
        }
        #expect(header.convert(header.bounds, to: nil).minY >= table.convert(table.rect(ofRow: 0), to: nil).maxY)
    }
    try checkHeaders(table, family: "Georgia", points: 36)
    let size = try #require(table.tableColumns.first { $0.title == "Size" })
    #expect(size.headerCell.accessibilitySortDirection() == .descending)
    #expect(table.rect(ofRow: 0).height >= 32)
    model.sortColumn = .type
    try await Task.sleep(for: .milliseconds(150))
    let type = try #require(table.tableColumns.first { $0.title == "Type" })
    #expect(type.headerCell.accessibilitySortDirection() == .ascending)
    try checkHeaders(table, family: "Georgia", points: 36)
    model.sort[0].order = .reverse
    try await Task.sleep(for: .milliseconds(150))
    #expect(type.headerCell.accessibilitySortDirection() == .descending)
    try checkHeaders(table, family: "Georgia", points: 36)
    model.location = Location("test")
    model.buckets = [BucketEntry(name: "example", timestamp: .now)]
    try await Task.sleep(for: .milliseconds(150))
    let buckets = try #require(findTable(in: host, columns: 2))
    try checkHeaders(buckets, family: "Georgia", points: 36)
    let largeHeaderHeight = try #require(buckets.headerView).bounds.height
    defaults.set("Menlo", forKey: "columnHeadersFontFamily")
    defaults.set(24.0, forKey: "columnHeadersFontSize")
    try await Task.sleep(for: .milliseconds(200))
    try checkHeaders(buckets, family: "Menlo", points: 24)
    #expect(try #require(buckets.headerView).bounds.height < largeHeaderHeight)
    let modified = try #require(buckets.tableColumns.first { $0.title == "Last Modified" })
    #expect(modified.headerCell.accessibilitySortDirection() == .descending)
    #expect(buckets.rect(ofRow: 0).height >= 32)
    model.filter = "missing"
    try await Task.sleep(for: .milliseconds(150))
    #expect(buckets.numberOfRows == 0)
    model.filter = "AMP"
    try await Task.sleep(for: .milliseconds(150))
    #expect(buckets.numberOfRows == 1)
}

@MainActor @Test func sidebarDrawsTheSelectedItemAndHeaderFontsIndependently() async throws {
    let suite = "skeel-sidebar-" + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set("Georgia", forKey: "sidebarFontFamily")
    defaults.set("Georgia", forKey: "sidebarHeadersFontFamily")
    defaults.set(18.0, forKey: "sidebarFontSize")
    defaults.set(18.0, forKey: "sidebarHeadersFontSize")
    let model = BrowserModel(profiles: [Connection(id: "test", name: "Test Connection")], preferences: defaults)
    model.location = Location("test")
    model.buckets = [BucketEntry(name: "example-bucket")]
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 620),
                          styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let host = NSHostingView(rootView: BrowserView(model: model).defaultAppStorage(defaults))
    window.contentView = host
    window.orderFront(nil)
    func sidebar(in view: NSView) -> NSTableView? {
        if let table = view as? NSTableView, table.numberOfRows == 4 { return table }
        return view.subviews.lazy.compactMap { sidebar(in: $0) }.first
    }
    func rowImages() async throws -> [Data] {
        try await Task.sleep(for: .milliseconds(250))
        let table = try #require(sidebar(in: host))
        return try (0..<4).map { row in
            let cell = try #require(table.view(atColumn: 0, row: row, makeIfNecessary: true))
            let image = try #require(cell.bitmapImageRepForCachingDisplay(in: cell.bounds))
            cell.cacheDisplay(in: cell.bounds, to: image)
            return try #require(image.representation(using: .png, properties: [:]))
        }
    }
    let original = try await rowImages()
    defaults.set("Menlo", forKey: "sidebarFontFamily")
    let itemChange = try await rowImages()
    #expect(itemChange[1] != original[1] && itemChange[3] != original[3])
    #expect(itemChange[0] == original[0] && itemChange[2] == original[2])
    defaults.set("Menlo", forKey: "sidebarHeadersFontFamily")
    let headerChange = try await rowImages()
    #expect(headerChange[0] != itemChange[0] && headerChange[2] != itemChange[2])
    #expect(headerChange[1] == itemChange[1] && headerChange[3] == itemChange[3])
}

@MainActor @Test func settingsPersistsStartupChoiceAndIndependentFontSizes() async throws {
    let suite = "skeel-fonts-" + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set(18.0, forKey: "mainWindowFontSize")
    defaults.set(14.0, forKey: "sidebarFontSize")
    defaults.set(12.0, forKey: "sidebarHeadersFontSize")
    defaults.set(16.0, forKey: "columnHeadersFontSize")
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 680),
                          styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    func steppers(in view: NSView) -> [NSStepper] {
        if let stepper = view as? NSStepper { return [stepper] }
        return view.subviews.flatMap { steppers(in: $0) }
    }
    func startupCheckbox(in element: AnyObject) -> AnyObject? {
        if element.accessibilityRole?() == .checkBox,
           element.accessibilityLabel?() == "Remember previous connection" { return element }
        let children = element.accessibilityChildren?() ?? []
        return children.lazy.compactMap { startupCheckbox(in: $0 as AnyObject) }.first
    }
    for opening in 1...2 {
        let host = NSHostingView(rootView: BrowserSettingsView().defaultAppStorage(defaults))
        window.contentView = host
        window.orderFront(nil)
        try await Task.sleep(for: .milliseconds(200))
        let checkbox = try #require(startupCheckbox(in: host))
        #expect(defaults.bool(forKey: rememberPreviousConnectionKey) == (opening == 2))
        #expect(checkbox.accessibilityPerformPress?() == true)
        #expect(defaults.bool(forKey: rememberPreviousConnectionKey) == (opening == 1))
        let controls = steppers(in: host)
        try #require(controls.count == 4)
        #expect(host.fittingSize.width >= 560 && host.fittingSize.height >= 640)
        for control in controls {
            #expect(host.bounds.contains(control.convert(control.bounds, to: host)))
            control.doubleValue += control.increment
            _ = control.sendAction(control.action, to: control.target)
        }
        #expect(defaults.double(forKey: "mainWindowFontSize") == Double(18 + opening))
        #expect(defaults.double(forKey: "sidebarFontSize") == Double(14 + opening))
        #expect(defaults.double(forKey: "sidebarHeadersFontSize") == Double(12 + opening))
        #expect(defaults.double(forKey: "columnHeadersFontSize") == Double(16 + opening))
    }
}

@MainActor @Test(arguments: ObjectAction.allCases) func toolbarActionHasAnIcon(_ action: ObjectAction) {
    #expect(NSImage(systemSymbolName: action.symbol, accessibilityDescription: nil) != nil)
}

@MainActor @Test func copyURLPreservesClipboardWhenObjectIsPrivate() throws {
    let model = BrowserModel()
    let item = ObjectInfo(key: "folder/report.txt")
    let clipboard = NSPasteboard.withUniqueName()
    defer { clipboard.releaseGlobally() }
    clipboard.setString("previous contents", forType: .string)
    try model.copyVerifiedURL(nil, for: item, to: clipboard)
    #expect(model.message == "“folder/report.txt” is not publicly accessible.")
    #expect(clipboard.string(forType: .string) == "previous contents")
    let url = try #require(URL(string: "https://example.s3.us-east-2.amazonaws.com/folder/report.txt"))
    try model.copyVerifiedURL(url, for: item, to: clipboard)
    #expect(clipboard.string(forType: .string) == url.absoluteString)
    #expect(model.banner == "URL copied")
}

@MainActor @Test func inlineRenameTakesKeyboardFocus() async throws {
    let model = BrowserModel()
    model.location = Location("fixture", "bucket")
    let item = ObjectInfo(key: "Notes.txt")
    model.children[""] = [item]
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 560),
                          styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = NSHostingView(rootView: BrowserView(model: model))
    window.makeKeyAndOrderFront(nil)
    defer { window.close() }

    func beginRename() async throws -> NSTextView {
        ObjectAction.rename.perform(on: [item], in: model)
        for _ in 0..<100 {
            if let editor = window.firstResponder as? NSTextView, editor.isFieldEditor,
               editor.string == item.name { return editor }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw SkeelError("Rename did not focus the object's name.")
    }

    let editor = try await beginRename()
    #expect(editor.selectedRange() == NSRange(location: 0, length: item.name.utf16.count))
    editor.insertText("Other.txt", replacementRange: editor.selectedRange())
    #expect(editor.string == "Other.txt")
    editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
    #expect(model.renamingKey == nil && model.message == nil && model.sheet == nil)
    #expect(model.selected == [item.key])
    // Allow the table to replace its editor before invoking Rename again.
    for _ in 0..<100 where window.firstResponder === editor { try await Task.sleep(for: .milliseconds(20)) }
    let secondEditor = try await beginRename()
    secondEditor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
    #expect(model.renamingKey == nil && model.message == nil && model.sheet == nil)
    #expect(model.transfers.isEmpty)
}

@MainActor @Test func closingAndReopeningMainWindow() {
    let delegate = AppDelegate()
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 560),
                          styleMask: [.titled, .closable], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer {
        window.delegate = nil
        window.close()
    }
    delegate.attach(window)
    window.orderFront(nil)
    window.performClose(nil)
    #expect(!window.isVisible)
    #expect(!delegate.applicationShouldTerminateAfterLastWindowClosed(NSApp))
    #expect(delegate.applicationShouldHandleReopen(NSApp, hasVisibleWindows: false))
    #expect(window.isVisible)
}

@MainActor @Test func availableActionsFollowTheEffectiveSelection() {
    let file = ObjectInfo(key: "one.txt")
    let second = ObjectInfo(key: "two.txt")
    let archive = ObjectInfo(key: "cold.txt", storageClass: "GLACIER")
    let folder = ObjectInfo(key: "folder/")
    let batch: Set<ObjectAction> = [.download, .copy, .move, .delete]
    func actions(_ rows: [ObjectInfo]) -> Set<ObjectAction> {
        Set(ObjectAction.allCases.filter { $0.isAvailable(for: rows) })
    }
    #expect(actions([]).isEmpty)
    #expect(actions([file, second]) == batch)
    #expect(actions([file, archive]) == batch.union([.restore]))
    #expect(actions([folder]) == batch.union([.openFolder, .folderSize, .rename, .restore]))
    #expect(actions([file]) == batch.union([.preview, .info, .headers, .storageClass, .browser, .copyURL, .presign, .rename]))
}

@MainActor @Test func largeListingAndLazyDisclosure() throws {
    let model = BrowserModel()
    model.location = Location("fixture","bucket")
    let folder = ObjectInfo(key: "nested/")
    let originals = (0..<10_000).map { ObjectInfo(key: "File \($0).txt", size: $0) }
    model.children[""] = originals + [folder]
    let host = NSHostingView(rootView: BrowserView(model: model))
    host.frame = NSRect(x: 0, y: 0, width: 1200, height: 780)
    host.layoutSubtreeIfNeeded()
    #expect(model.rows.count == 10_001)
    #expect(model.children["nested/"] == nil)
    model.children["nested/"] = [ObjectInfo(key: "nested/Child")]
    model.toggle(folder)
    #expect(model.rows.count == 10_002)
    #expect(model.selection(["nested/", "nested/Child"]) == [folder])
    model.filter = "cHiLd"
    #expect(model.rows.map(\.key) == ["nested/Child"])
    model.toggle(folder)
    #expect(model.rows.isEmpty)
}

@Test func restoreCountdownUpdatesUntilTheEstimatePasses() {
    let start = Date.now
    let estimate = start.addingTimeInterval(3660)
    #expect(restoreCountdown(until: estimate, at: start, tier: .standard).contains("1h 1m"))
    #expect(restoreCountdown(until: estimate, at: estimate.addingTimeInterval(-1), tier: .standard).contains("1m left"))
    #expect(restoreCountdown(until: estimate, at: estimate, tier: .standard) == "Restoring · Estimate passed")
}

@MainActor @Test func nativeWindowAndAssetRender() async throws {
    let fixture = Connection(name: "Studio Storage", accessKeyID: "fixture")
    let model = BrowserModel(profiles: [fixture])
    let location = Location(fixture.id, "studio-archive", "Projects/")
    model.location = location
    model.buckets = [BucketEntry(name: "deliverables"), BucketEntry(name: "studio-archive")]
    var photo = ObjectInfo(key: "Projects/Coast.tiff", size: 28_619_311, storageClass: "GLACIER", restore: .inProgress)
    let dir = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let watcher = RestoreWatcher(directory: dir)
    try await watcher.record(id: UUID(), location: location, title: photo.name, tier: .expedited, item: photo)
    model.pendingRestores = try await watcher.pending()
    photo.contentType = "image/tiff"
    var notes = ObjectInfo(key: "Projects/Field notes.txt", size: 924)
    notes.contentType = "text/plain"
    model.children[location.prefix] = [ObjectInfo(key: "Projects/Audio/"), ObjectInfo(key: "Projects/Photography/"), photo, notes]
    let app = Bundle.main
    #expect(app.bundleIdentifier == "com.rhpt.skeel")
    #expect(app.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String == "0.0.1")
    #expect(app.url(forResource: "AppIcon", withExtension: "icns") != nil)
    let host = NSHostingView(rootView: BrowserView(model: model))
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 780),
                          styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.title = "Skeel"
    window.contentView = host
    defer { window.close() }
    for appearance in [NSAppearance.Name.aqua, .darkAqua] {
        window.appearance = NSAppearance(named: appearance)
        window.displayIfNeeded()
        host.layoutSubtreeIfNeeded()
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        let image = try #require(rep.representation(using: .png, properties: [:]))
        #expect(image.count > 10_000)
        if let output = ProcessInfo.processInfo.environment["SKEEL_RENDER_DIRECTORY"] {
            let dir = URL(fileURLWithPath: output)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try image.write(to: dir.appending(path: appearance == .aqua ? "skeel-browser.png" : "skeel-browser-dark.png"))
        }
    }
}
