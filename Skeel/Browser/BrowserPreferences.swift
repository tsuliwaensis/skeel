import Foundation
import SkeelCore

let rememberPreviousConnectionKey = "rememberPreviousConnection"

enum ObjectSortColumn: String, CaseIterable {
    case name = "Name", type = "Type", storage = "Storage Class", size = "Size", modified = "Modified"

    // These identifiers are also used by table customization and existing saved sorts.
    var id: String {
        switch self {
        case .name: "name"
        case .type: "type"
        case .storage: "storage"
        case .size: "size"
        case .modified: "modified"
        }
    }

    var comparator: KeyPathComparator<ObjectInfo> {
        switch self {
        case .name: .init(\.name, comparator: .localizedStandard)
        case .type: .init(\.contentType, comparator: .localizedStandard)
        case .storage: .init(\.storageClass, comparator: .localizedStandard)
        case .size: .init(\.size)
        case .modified: .init(\.modifiedSort)
        }
    }
}

extension BucketEntry {
    nonisolated var timestampSort: Date { timestamp ?? .distantPast }
}

// Key paths are process-local. Persist column identifiers and directions instead.
struct TableSortPreference<Row> {
    let key: String
    let columns: [(String, KeyPathComparator<Row>)]

    private struct ColumnOrder: Codable {
        let id: String
        let descending: Bool
    }

    func read(_ defaults: UserDefaults?) -> [KeyPathComparator<Row>] {
        let stored = defaults?.data(forKey: key).flatMap { try? JSONDecoder().decode([ColumnOrder].self, from: $0) } ?? []
        let order = stored.compactMap { entry -> KeyPathComparator<Row>? in
            guard var comparator = columns.first(where: { $0.0 == entry.id })?.1 else { return nil }
            comparator.order = entry.descending ? .reverse : .forward
            return comparator
        }
        return order.isEmpty ? [columns[0].1] : order
    }

    func write(_ sort: [KeyPathComparator<Row>], to defaults: UserDefaults?) {
        let stored = sort.compactMap { comparator -> ColumnOrder? in
            guard let column = columns.first(where: { $0.1.keyPath == comparator.keyPath }) else { return nil }
            return ColumnOrder(id: column.0, descending: comparator.order == .reverse)
        }
        defaults?.set(try? JSONEncoder().encode(stored), forKey: key)
    }
}

let objectSortPreference = TableSortPreference<ObjectInfo>(key: "objectSort", columns: ObjectSortColumn.allCases.map { ($0.id, $0.comparator) })
let bucketSortPreference = TableSortPreference<BucketEntry>(key: "bucketSort", columns: [
    ("name", .init(\.name, comparator: .localizedStandard)), ("modified", .init(\.timestampSort))
])
