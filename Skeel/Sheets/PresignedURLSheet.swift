import AppKit
import SkeelCore
import SwiftUI

struct PresignedURLSheet: View {
    let model: BrowserModel
    let item: ObjectInfo
    let location: Location
    @Environment(\.dismiss) private var dismiss
    @State private var days = 3
    @State private var restore: RestoreState?
    @State private var url: URL?
    @State private var error: String?
    @State private var signing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(restore == .archived ? "Restore this object?" : "Create Sharing Link")
                .font(.title2.weight(.semibold))
            Text(item.key).textSelection(.enabled)
            if let url {
                Text(url.absoluteString).lineLimit(3).truncationMode(.middle)
                    .textSelection(.enabled).accessibilityIdentifier("presignedURL")
                HStack {
                    Spacer()
                    Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
                    Button("Copy Link") {
                        let pasteboard = NSPasteboard.general
                        pasteboard.clearContents()
                        if pasteboard.setString(url.absoluteString, forType: .string) {
                            model.banner = "Sharing Link copied"
                            dismiss()
                        } else { error = "Could not copy the sharing link to the clipboard." }
                    }.keyboardShortcut(.defaultAction)
                }
            } else if restore == .archived {
                Text("This object must be restored before you can create a sharing link. Open the Restore dialog?")
                HStack {
                    Spacer()
                    Button("No") { dismiss() }.keyboardShortcut(.cancelAction)
                    Button("Yes") {
                        model.sheetAfterDismissal = .restore([item])
                        dismiss()
                    }.keyboardShortcut(.defaultAction)
                }
            } else if restore == .inProgress {
                Text("Restoration is in progress. You can create a sharing link when it finishes.")
                HStack { Spacer(); Button("OK") { dismiss() }.keyboardShortcut(.defaultAction) }
            } else {
                if let restore {
                    Picker("Expires in", selection: $days) {
                        ForEach([1, 3, 5, 7], id: \.self) { days in
                            Text(days == 1 ? "1 day" : "\(days) days").tag(days)
                        }
                    }
                    .accessibilityLabel("Expires in")
                    .accessibilityIdentifier("presignedURLLifetime")
                    .disabled(signing)
                    if case .restored(let expiry) = restore {
                        Text("Restored copy available until \(expiry.formatted()).").font(.callout)
                    }
                } else if error == nil {
                    ProgressView("Checking restore status…")
                }
                HStack {
                    Spacer()
                    Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).disabled(signing)
                    Button("Create Link") { Task { await createURL() } }
                        .keyboardShortcut(.defaultAction).disabled(restore == nil || signing)
                }
            }
            if let error { Text(error).foregroundStyle(.red).textSelection(.enabled) }
        }
        .padding(20)
        .interactiveDismissDisabled(signing)
        .task {
            do {
                let service = try await model.service(location.connection)
                restore = try await service.head(location.bucket, item.key).restore
            } catch { self.error = describeError(error) }
        }
    }

    private func createURL() async {
        guard !signing else { return }
        if case .restored(let expiry) = restore, expiry <= .now {
            restore = .archived
            return
        }
        signing = true
        defer { signing = false }
        error = nil
        do {
            let service = try await model.service(location.connection)
            url = try await service.presign(location.bucket, item.key, expiration: TimeInterval(days * 86_400))
        } catch { self.error = describeError(error) }
    }
}
