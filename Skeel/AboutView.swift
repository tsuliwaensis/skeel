import SwiftUI

struct AboutView: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(spacing: 16) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable().frame(width: 88, height: 88)
                .accessibilityHidden(true)
            VStack(spacing: 4) {
                Text("Skeel").font(.largeTitle.bold())
                if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
                   let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String {
                    Text("Version \(version) (\(build))").foregroundStyle(.secondary)
                }
            }
            VStack(spacing: 6) {
                if let copyright = Bundle.main.object(forInfoDictionaryKey: "NSHumanReadableCopyright") as? String {
                    Text(verbatim: copyright)
                }
                HStack(spacing: 0) {
                    Text(verbatim: "Released under the ")
                    Button("Apache License, Version 2.0") { openWindow(id: "license") }
                        .buttonStyle(.link)
                }
                HStack(spacing: 0) {
                    Text(verbatim: "Based on ")
                    Link("BucketDock", destination: URL(string: "https://github.com/bucketdock/bucketdock")!)
                }
                Button("Third-Party Notices") { openWindow(id: "notices") }
                    .buttonStyle(.link)
            }
            .fixedSize()
        }
        .padding(32)
        .frame(minWidth: 460, minHeight: 310)
    }
}

struct LicenseView: View {
    var body: some View {
        BundledDocumentView(resource: "LICENSE", missingMessage: "Unable to read the bundled LICENSE file")
    }
}

struct ThirdPartyNoticesView: View {
    var body: some View {
        BundledDocumentView(resource: "THIRD_PARTY_NOTICES", missingMessage: "Unable to read the bundled THIRD_PARTY_NOTICES file")
    }
}

private struct BundledDocumentView: View {
    @Environment(\.dismiss) private var dismiss
    let missingMessage: String
    private let text: String?

    init(resource: String, missingMessage: String) {
        self.missingMessage = missingMessage
        self.text = Bundle.main.url(forResource: resource, withExtension: nil)
            .flatMap { try? String(contentsOf: $0, encoding: .utf8) }
    }

    var body: some View {
        VStack(spacing: 0) {
            if let text {
                ScrollView {
                    Text(verbatim: text)
                        .font(.system(.body, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(20)
                }
            } else {
                ContentUnavailableView(missingMessage, systemImage: "doc.text")
            }
            Divider()
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }.padding(12)
        }
        .frame(minWidth: 480, minHeight: 320)
    }
}
