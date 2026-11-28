import SwiftUI
import SkeelCore

struct RestoreSheet: View {
    let model: BrowserModel
    let items: [ObjectInfo]
    @State private var scan: RestoreScan?
    @State private var counted = 0
    @State private var error: String?
    @State private var tier = RestoreTier.defaultTier
    @State private var days = 3
    private var deep: Bool { scan?.items.contains { $0.archive.deep } == true }
    private var requiresDays: Bool { scan?.items.contains { $0.archive.requiresDays } == true }
    var body: some View {
        ActionSheet(title: "Restore Objects", action: "Restore", enabled: scan?.items.isEmpty == false) {
            if let scan {
                Text("\(scan.items.count) archived objects (\(scan.bytes.formatted(.byteCount(style: .file)))) · \(scan.extensions) already restored · \(scan.restoring) already restoring · \(scan.skipped) skipped")
                Picker("Retrieval tier", selection: $tier) {
                    ForEach(RestoreTier.allCases, id: \.self) { option in
                        Text(option.rawValue + " · " + option.waitLabel(deep: deep)).tag(option)
                            .disabled(option == .expedited && deep)
                            .help(option == .expedited && deep ? "Expedited is unavailable for Deep Archive." : option.waitLabel(deep: deep))
                    }
                }.pickerStyle(.radioGroup)
                HStack {
                    Picker("Availability", selection: $days) {
                        ForEach(Array(Set([1,3,5,7,30,90,days])).sorted(), id: \.self) { Text("\($0) days").tag($0) }
                    }
                    Stepper("Days", value: $days, in: 1...90).labelsHidden()
                }.disabled(!requiresDays)
                let ready = Date.now.addingTimeInterval(tier.waitHours(deep: deep) * 3600)
                if requiresDays, let duration = RestoreDays(days) {
                    Text("Ready ≈ \(ready.formatted()) · available until ≈ \(duration.expiry(ready: ready).formatted(.iso8601.year().month().day())) (00:00 UTC)")
                        .font(.callout)
                } else { Text("Intelligent-Tiering restores return to Frequent Access and have no availability period.") }
                Text("Retrieval charges depend on the storage class, amount retrieved, and request tier. Expedited costs the most. Temporary restored copies incur Standard storage charges.")
                    .font(.caption).foregroundStyle(.secondary)
            } else if let error { Text(error).foregroundStyle(.red) }
            else { ProgressView("Scanning \(counted) objects…") }
        } perform: {
            guard let scan, let location = model.location, let duration = RestoreDays(days) else { throw SkeelError("Scan the selected objects first.") }
            let title = items.count == 1 ? items[0].key : "\(items.count) selected items"
            let batch = try await RestoreBatch(items: scan.items, service: model.service(location.connection), watcher: model.watcher,
                                               location: location, title: title, tier: tier, days: duration)
            if items.count == 1 && !items[0].isFolder {
                try await batch.run { _ in }
                model.refresh()
            } else {
                await model.manager.enqueue("Restore " + title, kind: .restore, objectCount: scan.items.count) { progress in try await batch.run(progress: progress) }
                model.queueOpen = true
            }
        }.task {
            guard let loc = model.location else { return }
            do { scan = try await model.service(loc.connection).scanForRestore(items, bucket: loc.bucket) { n in await MainActor.run { counted = n } } }
            catch { self.error = describeError(error) }
        }
    }
}
