import AppKit
import SwiftUI

enum BrowserFontArea: String {
    case sidebar, sidebarHeaders, mainWindow, columnHeaders

    var title: String {
        switch self {
        case .sidebar: "Sidebar"
        case .sidebarHeaders: "Sidebar Headers"
        case .mainWindow: "Main Window"
        case .columnHeaders: "Column Headers"
        }
    }
}

struct BrowserFont: DynamicProperty {
    private let area: BrowserFontArea
    @AppStorage private var savedFamily: String?
    @AppStorage private var savedSize: Double?
    @AppStorage("sidebarFontFamily") private var sidebarFamily = ""
    @AppStorage("sidebarFontSize") private var sidebarSize = NSFont.systemFontSize

    init(_ area: BrowserFontArea) {
        self.area = area
        _savedFamily = AppStorage(area.rawValue + "FontFamily")
        _savedSize = AppStorage(area.rawValue + "FontSize")
    }

    var family: String {
        get { savedFamily ?? (area == .sidebarHeaders ? sidebarFamily : "") }
        nonmutating set { savedFamily = newValue }
    }

    var size: Double {
        get {
            if let savedSize { return savedSize }
            switch area {
            case .sidebarHeaders: return sidebarSize
            case .columnHeaders: return NSFont.smallSystemFontSize
            default: return NSFont.systemFontSize
            }
        }
        nonmutating set { savedSize = newValue }
    }

    var nativeFont: NSFont {
        let points = min(max(size, 8), 72)
        if !family.isEmpty,
           let font = NSFont(descriptor: NSFontDescriptor(fontAttributes: [.family: family]), size: points) {
            return font
        }
        return NSFont.systemFont(ofSize: points, weight: area == .sidebarHeaders ? .semibold : .regular)
    }

    var font: Font { Font(nativeFont) }
}

struct BrowserSettingsView: View {
    @AppStorage(rememberPreviousConnectionKey) private var rememberPreviousConnection = false
    private static let families = NSFontManager.shared.availableFontFamilies
        .filter { !$0.hasPrefix(".") }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }

    var body: some View {
        Form {
            Section("Startup") {
                Toggle("Remember previous connection", isOn: $rememberPreviousConnection)
                    .toggleStyle(.checkbox)
            }
            FontControls(area: .sidebar, families: Self.families)
            FontControls(area: .sidebarHeaders, families: Self.families)
            FontControls(area: .mainWindow, families: Self.families)
            FontControls(area: .columnHeaders, families: Self.families)
        }
        .formStyle(.grouped)
        .frame(minWidth: 560, idealWidth: 600, minHeight: 640, idealHeight: 680)
    }
}

private struct FontControls: View {
    let area: BrowserFontArea
    let families: [String]
    private var preference: BrowserFont

    init(area: BrowserFontArea, families: [String]) {
        self.area = area
        self.families = families
        preference = BrowserFont(area)
    }

    var body: some View {
        Section(area.title) {
            Picker("Font", selection: Binding(get: { preference.family }, set: { preference.family = $0 })) {
                Text("System Font").tag("")
                Divider()
                ForEach(families, id: \.self) { Text($0).tag($0) }
            }
            .accessibilityIdentifier(area.rawValue + "FontFamily")
            LabeledContent("Size") {
                Stepper(value: Binding(get: { preference.size }, set: { preference.size = $0 }), in: 8...72) {
                    Text("\(Int(preference.size)) pt").monospacedDigit()
                }
                .accessibilityLabel(area.title + " font size")
                .accessibilityIdentifier(area.rawValue + "FontSize")
            }
        }
    }
}
