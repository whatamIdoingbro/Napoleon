import Foundation

/// A launch-history row as the library shows it. Every value is either read
/// from the stored `LaunchRecord` or explicitly reported as unknown.
public struct LaunchHistoryRow: Identifiable, Sendable, Equatable {
    public let record: LaunchRecord

    public var id: UUID { record.id }

    public init(record: LaunchRecord) { self.record = record }

    /// The stored state, never reinterpreted.
    public var state: String { record.state }

    public var isRecordedSuccess: Bool { record.state == "exited" && (record.exitCode ?? 1) == 0 }

    /// A record written before §15.49 has no architecture field. That is
    /// unknown, not "probably Wine".
    public var architectureLabel: String {
        record.architecture.map { $0.rawValue } ?? "Unknown"
    }

    public var runtimeLabel: String {
        if let id = record.runtimeID { return id }
        return record.runtimeDescription.isEmpty ? "Unknown" : record.runtimeDescription
    }

    public var durationLabel: String {
        guard record.launchDuration > 0 else { return "—" }
        let seconds = Int(record.launchDuration.rounded())
        if seconds < 60 { return "\(seconds)s" }
        let minutes = seconds / 60
        return "\(minutes)m \(seconds % 60)s"
    }

    public var outcomeLabel: String {
        if let code = record.exitCode { return state + " (exit \(code))" }
        return state
    }

    /// Redacted summary lines, exactly as stored. The key set is shown; values
    /// marked by `LaunchEnvironmentRecord` stay marked.
    public var environmentLines: [String] {
        (record.environmentSummary ?? [:]).sorted { $0.key < $1.key }
            .map { $0.key + "=" + $0.value }
    }
}

/// History queries the library screen needs. It reads the existing store;
/// it never writes a record and never synthesises a success.
public enum LaunchHistoryQuery {
    /// The records belonging to one saved game, newest first.
    public static func rows(for entry: GameEntry,
                             records: [LaunchRecord],
                             limit: Int = 10) -> [LaunchHistoryRow] {
        let matching = records.filter { record in
            record.executablePath == entry.executablePath
                || (record.gameName == entry.displayName && record.backendID == entry.backend.backendID)
        }
        return matching.sorted { $0.date > $1.date }.prefix(limit).map(LaunchHistoryRow.init)
    }

    /// Records that match no saved game, so a user can find them and knows
    /// why they are not attached to an entry.
    public static func orphaned(records: [LaunchRecord], entries: [GameEntry]) -> [LaunchHistoryRow] {
        let paths = Set(entries.map { $0.executablePath })
        return records.filter { !paths.contains($0.executablePath) }
            .sorted { $0.date > $1.date }
            .map(LaunchHistoryRow.init)
    }

    /// The honest summary for a title: what really happened, or that nothing
    /// did. A failed preparation is not a failed launch, and a title that has
    /// never been attempted says so.
    public static func summary(for entry: GameEntry, rows: [LaunchHistoryRow]) -> String {
        if rows.isEmpty {
            return entry.lastLaunch == nil ? "Never launched from Napoleon."
                : "No launch history is available; the last recorded result reads \(entry.lastLaunch!.state)."
        }
        let successes = rows.filter { $0.isRecordedSuccess }.count
        let latest = rows.first!
        return "\(rows.count) recorded launch\(rows.count == 1 ? "" : "es") · \(successes) exited cleanly · last: \(latest.outcomeLabel)"
    }
}
