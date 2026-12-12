import Foundation

/// How the library list is ordered. Every order is deterministic: ties fall
/// back to a stable key, so two refreshes of the same data never disagree.
public enum GameSortOrder: String, Sendable, CaseIterable, Identifiable {
    case alphabetical
    case recentlyAdded
    case recentlyModified
    case lastLaunched

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .alphabetical: return "Alphabetical"
        case .recentlyAdded: return "Recently added"
        case .recentlyModified: return "Recently modified"
        case .lastLaunched: return "Last launched"
        }
    }
}

/// A filter over real state, never over a guess. `ready` reuses the readiness
/// checks, so a title cannot look ready here and unready on its own page.
public enum GameFilter: String, Sendable, CaseIterable, Identifiable {
    case all
    case native
    case xboxGDK
    case missingExecutable
    case runtimeUnavailable
    case readyForLaunch
    case experimental
    case recentlyAdded

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .all: return "All"
        case .native: return "Native macOS"
        case .xboxGDK: return "Xbox GDK"
        case .missingExecutable: return "Missing executable"
        case .runtimeUnavailable: return "Runtime unavailable"
        case .readyForLaunch: return "Ready for launch"
        case .experimental: return "Experimental"
        case .recentlyAdded: return "Recently added"
        }
    }

    /// How many days back "recently added" reaches. Stated once so the UI
    /// can explain the same number it filters by.
    public static let recentWindowDays = 7

    public static func isRecent(_ date: Date, now: Date = Date()) -> Bool {
        date > now.addingTimeInterval(-Double(recentWindowDays) * 86_400)
    }
}

/// A game library row with everything the list needs, computed once.
public struct GameListRow: Identifiable, Sendable, Equatable {
    public let entry: GameEntry
    public let plan: GameLaunchPlan?
    public let readiness: LaunchReadinessReport?
    /// Where the entry's files are right now. Defaults to the real file system
    /// so existing call sites keep working; tests inject an absent drive.
    public let storage: GameFilesState

    public var id: UUID { entry.id }

    public init(entry: GameEntry,
                plan: GameLaunchPlan?,
                readiness: LaunchReadinessReport?,
                storage: GameFilesState? = nil) {
        self.entry = entry
        self.plan = plan
        self.readiness = readiness
        self.storage = storage
            ?? GamePathResolver.describe(entry.executableURL).state
    }

    /// True only when the entry's drive is reachable and the file is missing
    /// from it. An unplugged drive is not a deleted game.
    public var isExecutableMissing: Bool {
        storage == .missing
    }

    /// True only when the readiness report says every applicable check passed.
    public var isReady: Bool { readiness?.isReady ?? false }

    public var statusText: String {
        if storage.isStorageProblem { return storage.label }
        if let readiness { return readiness.headline }
        if let blocker = plan?.blocker { return blocker.message }
        return "No plan has been built yet."
    }

    public func satisfies(_ filter: GameFilter, now: Date = Date()) -> Bool {
        switch filter {
        case .all: return true
        case .native: return entry.backend == .native
        case .xboxGDK: return entry.backend == .xboxGDK
        case .missingExecutable:
            return isExecutableMissing
        case .runtimeUnavailable:
            guard let plan else { return false }
            switch plan.blocker {
            case .backendUnavailable: return true
            default: return false
            }
        case .readyForLaunch:
            return isReady
        case .experimental:
            // Only a backend that really reports itself experimental, or a
            // real warning in the report, counts.
            if plan?.backendAvailability.readiness == .experimental { return true }
            return readiness?.checks.contains { $0.status == .warning } ?? false
        case .recentlyAdded:
            return GameFilter.isRecent(entry.createdAt, now: now)
        }
    }
}

/// Filtering, searching and sorting in one place, so the UI and any test
/// cannot disagree about what the list shows.
public enum GameListQuery {
    public static func apply(_ rows: [GameListRow],
                             filter: GameFilter = .all,
                             search: String = "",
                             sort: GameSortOrder = .alphabetical,
                             now: Date = Date()) -> [GameListRow] {
        let needle = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let filtered = rows.filter { row in
            row.satisfies(filter, now: now) && matchesSearch(row, needle: needle)
        }
        return filtered.sorted { compare($0, $1, sort: sort) }
    }

    /// Title or executable file name, case- and diacritic-insensitive.
    public static func matchesSearch(_ row: GameListRow, needle: String) -> Bool {
        guard !needle.isEmpty else { return true }
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        if row.entry.displayName.range(of: needle, options: options) != nil { return true }
        if row.entry.executableFileName.range(of: needle, options: options) != nil { return true }
        return false
    }

    static func compare(_ first: GameListRow, _ second: GameListRow, sort: GameSortOrder) -> Bool {
        func byName() -> Bool {
            let ordering = first.entry.displayName.localizedStandardCompare(second.entry.displayName)
            if ordering != .orderedSame { return ordering == .orderedAscending }
            return first.entry.id.uuidString < second.entry.id.uuidString
        }
        switch sort {
        case .alphabetical:
            return byName()
        case .recentlyAdded:
            if first.entry.createdAt != second.entry.createdAt {
                return first.entry.createdAt > second.entry.createdAt
            }
            return byName()
        case .recentlyModified:
            if first.entry.modifiedAt != second.entry.modifiedAt {
                return first.entry.modifiedAt > second.entry.modifiedAt
            }
            return byName()
        case .lastLaunched:
            // Entries that have never been launched sort last, not first:
            // "never" is not "just now".
            let a = first.entry.lastLaunch?.date
            let b = second.entry.lastLaunch?.date
            switch (a, b) {
            case let (x?, y?) where x != y: return x > y
            case (_?, nil): return true
            case (nil, _?): return false
            default: return byName()
            }
        }
    }
}
