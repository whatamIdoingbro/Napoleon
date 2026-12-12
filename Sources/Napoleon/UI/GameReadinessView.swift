import SwiftUI
import NapoleonCore

/// Everything Napoleon can verify about one saved game before a launch, plus
/// its own launch history. The checks are independent and each one states its
/// status in words; nothing here is inferred from the executable's name.
struct GameReadinessView: View {
    @Environment(AppState.self) private var state
    let entry: GameEntry
    let report: LaunchReadinessReport?
    let history: [LaunchHistoryRow]
    let historySummary: String
    let onClose: () -> Void
    let onConfigure: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header
            readinessSection
            configurationSection
            historySection
            Spacer(minLength: 0)
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            GameMonogram(name: entry.displayName, backend: entry.backend, height: 44)
                .frame(width: 64)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 4) {
                Text(entry.displayName)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                Text(entry.backend.displayName)
                    .font(.caption)
                    .foregroundStyle(Theme.textSecondary)
                Text(entry.executablePath)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(Theme.textTertiary)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            }
            Spacer()
            Button("Configure", action: onConfigure)
                .controlSize(.small)
            Button("Done", action: onClose)
                .controlSize(.small)
        }
    }

    // MARK: Readiness

    private var readinessSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("Launch readiness")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.textPrimary)
                StatusBadge(text: ReadinessStyle.label(report),
                            color: ReadinessStyle.color(report))
                Spacer()
                Button { Task { await state.refreshGames() } } label: {
                    Label("Re-check", systemImage: "arrow.clockwise")
                }
                .controlSize(.small)
            }
            if let report {
                Text(report.headline)
                    .font(.callout)
                    .foregroundStyle(ReadinessStyle.color(report))
                    .fixedSize(horizontal: false, vertical: true)
                ForEach(report.checks) { check in
                    checkRow(check)
                }
            } else {
                Text("No readiness report has been built yet. Re-check to build one.")
                    .font(.callout)
                    .foregroundStyle(Theme.textSecondary)
            }
        }
    }

    private func checkRow(_ check: ReadinessCheck) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon(check.status))
                .font(.system(size: 11))
                .foregroundStyle(color(check.status))
                .frame(width: 14)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(check.title)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Theme.textPrimary)
                    Text(check.scope.label)
                        .font(.system(size: 9))
                        .foregroundStyle(Theme.textTertiary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Theme.cardElevated)
                        .clipShape(Capsule())
                    Text(check.status.label)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(color(check.status))
                }
                Text(check.detail)
                    .font(.caption)
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
        .padding(.vertical, 3)
    }

    private func icon(_ status: ReadinessCheck.Status) -> String {
        switch status {
        case .passed: return "checkmark.circle.fill"
        case .warning: return "exclamationmark.circle.fill"
        case .failed: return "xmark.circle.fill"
        case .unknown: return "questionmark.circle"
        case .notApplicable: return "minus.circle"
        }
    }

    private func color(_ status: ReadinessCheck.Status) -> Color {
        switch status {
        case .passed: return Theme.statusGreen
        case .warning: return Theme.statusYellow
        case .failed: return Theme.statusRed
        case .unknown: return Theme.textSecondary
        case .notApplicable: return Theme.textTertiary
        }
    }

    // MARK: Configuration

    private var configurationSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Saved configuration")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Theme.textPrimary)
            fact("Backend", entry.backend.displayName)
            fact("Runtime preference",
                 entry.runtimePreference ?? (entry.backend.usesWineRuntime
                                              ? "Follows the global runtime selection"
                                              : "Not applicable — a GDK launch never uses a Wine runtime"))
            fact("Working directory", entry.resolvedWorkingDirectory)
            if !entry.launchArguments.isEmpty {
                fact("Arguments", entry.launchArguments.joined(separator: " "))
            }
            let redacted = entry.redactedEnvironment
            if !redacted.isEmpty {
                fact("Environment", redacted.sorted { $0.key < $1.key }
                     .map { $0.key + "=" + $0.value }.joined(separator: ", "))
            }
            if !entry.notes.isEmpty {
                fact("Notes", entry.notes)
            }
            fact("Last recorded result", entry.lastLaunch.map { $0.state } ?? "None — never launched from Napoleon")
        }
    }

    private func fact(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label)
                .font(.caption)
                .foregroundStyle(Theme.textTertiary)
                .frame(width: 130, alignment: .leading)
            Text(value)
                .font(.caption)
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
    }

    // MARK: History

    private var historySection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Launch history")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Theme.textPrimary)
            Text(historySummary)
                .font(.caption)
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            if history.isEmpty {
                Text("Nothing has been attempted for this title, so there is no outcome to report. Napoleon will not show a placeholder success.")
                    .font(.caption)
                    .foregroundStyle(Theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ForEach(history) { row in
                    historyRow(row)
                }
            }
        }
    }

    private func historyRow(_ row: LaunchHistoryRow) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                Text(row.record.date.formatted(date: .abbreviated, time: .standard))
                    .font(.caption)
                    .foregroundStyle(Theme.textSecondary)
                StatusBadge(text: row.outcomeLabel,
                            color: row.isRecordedSuccess ? Theme.statusGreen : Theme.statusYellow)
                Text(row.durationLabel)
                    .font(.caption2)
                    .foregroundStyle(Theme.textTertiary)
                Spacer()
                Text(row.architectureLabel)
                    .font(.caption2)
                    .foregroundStyle(Theme.textTertiary)
            }
            Text(row.runtimeLabel + " · " + row.record.backendName)
                .font(.caption2)
                .foregroundStyle(Theme.textTertiary)
                .lineLimit(detailLineLimit)
            if let error = row.record.errorText, !error.isEmpty {
                Text(error)
                    .font(.caption2)
                    .foregroundStyle(Theme.statusRed)
                    .lineLimit(detailLineLimit)
            }
            if !row.environmentLines.isEmpty {
                Text("Environment (redacted): " + row.environmentLines.joined(separator: ", "))
                    .font(.caption2)
                    .foregroundStyle(Theme.textTertiary)
                    .lineLimit(detailLineLimit)
            }
        }
        .padding(.vertical, 3)
    }

    private var detailLineLimit: Int { 2 }
}
