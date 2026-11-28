import Foundation

public enum RestoreTier: String, Codable, CaseIterable, Sendable {
    case expedited = "Expedited", standard = "Standard", bulk = "Bulk"
    public static let defaultTier = Self.bulk
    public func waitHours(deep: Bool) -> Double {
        switch self { case .bulk: deep ? 48 : 12; case .standard: deep ? 12 : 5; case .expedited: 5 / 60.0 }
    }
    public func waitLabel(deep: Bool) -> String {
        switch self {
        case .expedited: "1–5 minutes"
        case .standard: deep ? "up to 12 hours" : "3–5 hours"
        case .bulk: deep ? "up to 48 hours" : "5–12 hours"
        }
    }
}

public struct RestoreDays: Equatable, Sendable {
    public let value: Int
    public init?(_ value: Int = 3) {
        guard (1...90).contains(value) else { return nil }
        self.value = value
    }
    public func expiry(ready: Date) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let end = ready.addingTimeInterval(Double(value) * 86400)
        let midnight = calendar.startOfDay(for: end)
        return midnight == end ? end : midnight.addingTimeInterval(86400)
    }
}

public enum ArchiveKind: String, Codable, Sendable {
    case flexible, deepArchive, itArchive, itDeepArchive, none
    public init(storageClass: String, status: String?) {
        switch (storageClass, status) {
        case ("GLACIER", _): self = .flexible
        case ("DEEP_ARCHIVE", _): self = .deepArchive
        case ("INTELLIGENT_TIERING", "ARCHIVE_ACCESS"): self = .itArchive
        case ("INTELLIGENT_TIERING", "DEEP_ARCHIVE_ACCESS"): self = .itDeepArchive
        default: self = .none
        }
    }
    public var deep: Bool { self == .deepArchive || self == .itDeepArchive }
    public var requiresDays: Bool { self == .flexible || self == .deepArchive }
    public var allowedTiers: [RestoreTier] { self == .none ? [] : deep ? [.standard,.bulk] : RestoreTier.allCases }
}

public enum RestoreState: Hashable, Sendable {
    case notArchived, archived, inProgress, restored(Date)
    public static func parse(_ header: String?, kind: ArchiveKind, now: Date = .now) -> Self {
        if let header {
            if header.contains("ongoing-request=\"true\"") { return .inProgress }
            if header.contains("ongoing-request=\"false\""), let range = header.range(of: "expiry-date=\""),
               let end = header[range.upperBound...].firstIndex(of: "\"") {
                let formatter = DateFormatter()
                formatter.locale = Locale(identifier: "en_US_POSIX")
                formatter.timeZone = .gmt
                formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
                if let expiry = formatter.date(from: String(header[range.upperBound..<end])), expiry > now { return .restored(expiry) }
            }
        }
        return kind == .none ? .notArchived : .archived
    }
}

public enum RestoreOutcome: Equatable, Sendable { case started, extended, alreadyInProgress }
