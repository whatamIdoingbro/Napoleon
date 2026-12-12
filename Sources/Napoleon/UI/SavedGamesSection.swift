import SwiftUI
import NapoleonCore

/// The library dashboard: the games the user added, filtered, searched and
/// sorted by real state. Every row's status comes from the same plan and
/// readiness report the detail view shows.
struct SavedGamesSection: View {
    @Environment(AppState.self) private var state
    @State private var isAdding = false
    @State private var configuringID: UUID?
    @State private var inspectingID: UUID?
    @State private var pendingRemoval: GameEntry?
    @State private var busyID: UUID?
    @State private var layout: LibraryLayout = .grid

    enum LibraryLayout: String { case grid, list }

    private var preferences: GameLibraryPreferences { state.libraryPreferences }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if let error = state.gameLibraryError {
                errorBanner(error)
            }
            if !state.games.isEmpty {
                controls
            }
            if state.games.isEmpty {
                emptyState
            } else if let configuringID,
                      let entry = state.games.first(where: { $0.id == configuringID }) {
                GameConfigurationView(entry: entry,
                                       onClose: { self.configuringID = nil })
            } else {
                libraryContent
            }
            if let inspectingID, let entry = state.games.first(where: { $0.id == inspectingID }) {
                GameReadinessView(entry: entry,
                                  report: state.readiness(for: entry.id),
                                  history: state.launchHistoryRows(for: entry),
                                  historySummary: state.launchHistorySummary(for: entry),
                                  onClose: { self.inspectingID = nil },
                                  onConfigure: { self.inspectingID = nil; configuringID = entry.id })
            }
            if let migration = state.gameLibraryMigration {
                Text(migration)
                    .font(.caption2)
                    .foregroundStyle(Theme.textTertiary)
            }
        }
        .sheet(isPresented: $isAdding) { AddGameView() }
        .alert("Remove this game from the library?",
               isPresented: Binding(get: { pendingRemoval != nil },
                                    set: { if !$0 { pendingRemoval = nil } }),
               presenting: pendingRemoval) { entry in
            Button("Remove", role: .destructive) { Task { await remove(entry) } }
            Button("Cancel", role: .cancel) { pendingRemoval = nil }
        } message: { entry in
            Text("\"\(entry.displayName)\" will be forgotten. The executable at \(entry.executablePath) is not deleted, and its folder is not modified.")
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 8) {
            Text("My games")
                .font(.headline)
                .foregroundStyle(Theme.textPrimary)
            Text("\(state.games.count)")
                .font(.caption)
                .foregroundStyle(Theme.textTertiary)
            Spacer()
            Picker("Layout", selection: Binding(get: { layout }, set: { layout = $0 })) {
                Image(systemName: "square.grid.2x2").tag(LibraryLayout.grid)
                Image(systemName: "list.bullet").tag(LibraryLayout.list)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 84)
            Button { configuringID = nil; isAdding = true } label: {
                Label("Add Game…", systemImage: "plus")
            }
            .buttonStyle(.borderedProminent)
        }
    }

    private func errorBanner(_ error: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(Theme.statusRed)
            Text(error)
                .font(.callout)
                .foregroundStyle(Theme.statusRed)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button("Retry") { Task { await state.refreshGames() } }
                .controlSize(.small)
        }
        .padding(12)
        .background(Theme.statusRed.opacity(0.08))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    // MARK: Search / sort / filter

    private var controls: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.textTertiary)
                    TextField("Search by title or executable",
                              text: Binding(get: { preferences.search },
                                            set: { state.libraryPreferences.search = $0 }))
                        .textFieldStyle(.plain)
                        .font(.callout)
                    if !preferences.search.isEmpty {
                        Button { state.libraryPreferences.search = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                        }
                        .buttonStyle(.borderless)
                        .help("Clear the search")
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(Theme.cardElevated)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .frame(maxWidth: 320)

                Menu {
                    ForEach(GameSortOrder.allCases) { order in
                        Button {
                            state.libraryPreferences.sortOrder = order
                        } label: {
                            Label(order.label,
                                  systemImage: preferences.sortOrder == order ? "checkmark" : "arrow.up.arrow.down")
                        }
                    }
                } label: {
                    Label(preferences.sortOrder.label, systemImage: "arrow.up.arrow.down")
                        .font(.callout)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                Spacer()
                Text(visibleCountLabel)
                    .font(.caption)
                    .foregroundStyle(Theme.textTertiary)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(GameFilter.allCases) { filter in
                        filterChip(filter)
                    }
                }
                .padding(.vertical, 1)
            }
        }
    }

    private func filterChip(_ filter: GameFilter) -> some View {
        let selected = preferences.filter == filter
        let count = state.countsByFilter()[filter] ?? 0
        return Button {
            state.libraryPreferences.filter = filter
        } label: {
            HStack(spacing: 4) {
                Text(filter.label)
                Text("\(count)")
                    .foregroundStyle(selected ? Theme.textPrimary.opacity(0.7) : Theme.textTertiary)
            }
            .font(.caption)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(selected ? Theme.accent.opacity(0.20) : Theme.cardElevated)
            .foregroundStyle(selected ? Theme.textPrimary : Theme.textSecondary)
            .clipShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(filterHelp(filter))
    }

    private func filterHelp(_ filter: GameFilter) -> String {
        switch filter {
        case .all: return "Every saved game."
        case .native: return "Titles configured to run natively on macOS."
        case .xboxGDK: return "Titles configured for the Xbox GDK backend."
        case .missingExecutable: return "The executable is not where it was when you added it."
        case .runtimeUnavailable: return "The backend or the runtime this title needs is not available now."
        case .readyForLaunch: return "Every applicable readiness check passed."
        case .experimental: return "The backend reports itself experimental, or a readiness check produced a warning."
        case .recentlyAdded: return "Added in the last \(GameFilter.recentWindowDays) days."
        }
    }

    private var visibleCountLabel: String {
        let visible = state.visibleGameRows.count
        if visible == state.games.count { return "\(visible) game\(visible == 1 ? "" : "s")" }
        return "\(visible) of \(state.games.count) shown"
    }

    // MARK: Content

    @ViewBuilder
    private var libraryContent: some View {
        let rows = state.visibleGameRows
        if rows.isEmpty {
            filteredEmptyState
        } else if layout == .grid {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 240, maximum: 320), spacing: 14)], spacing: 14) {
                ForEach(rows) { row in
                    GameGridCard(row: row,
                                 isBusy: busyID == row.id,
                                 onOpen: { inspectingID = row.id },
                                 onConfigure: { configuringID = row.id },
                                 onRemove: { pendingRemoval = row.entry },
                                 onLaunch: { Task { await launch(row.entry) } })
                }
            }
        } else {
            VStack(spacing: 8) {
                ForEach(rows) { row in
                    GameListRowView(row: row,
                                    isBusy: busyID == row.id,
                                    onOpen: { inspectingID = row.id },
                                    onConfigure: { configuringID = row.id },
                                    onRemove: { pendingRemoval = row.entry },
                                    onLaunch: { Task { await launch(row.entry) } })
                }
            }
        }
    }

    private var filteredEmptyState: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(emptyFilterTitle)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(Theme.textPrimary)
            Text(emptyFilterDetail)
                .font(.callout)
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("Show all games") {
                state.libraryPreferences.filter = .all
                state.libraryPreferences.search = ""
            }
            .padding(.top, 2)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }

    private var emptyFilterTitle: String {
        if !preferences.search.isEmpty { return "No game matches \"\(preferences.search)\"" }
        return preferences.filter == .all ? "No games to show" : "No game is \"\(preferences.filter.label)\""
    }

    private var emptyFilterDetail: String {
        if !preferences.search.isEmpty { return "Search looks at the title and the executable file name only." }
        return "This filter reflects what Napoleon can verify right now; nothing is hidden to look complete."
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("No games added yet")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(Theme.textPrimary)
            Text("Browse for a Windows executable to add it. Napoleon reads its header, but never copies, moves or runs it while you add it.")
                .font(.callout)
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Button { isAdding = true } label: {
                Label("Browse for an executable…", systemImage: "folder")
            }
            .padding(.top, 2)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }

    // MARK: Actions

    private func launch(_ entry: GameEntry) async {
        busyID = entry.id
        defer { busyID = nil }
        _ = await state.launchGame(entry.id)
    }

    private func remove(_ entry: GameEntry) async {
        pendingRemoval = nil
        do {
            try await state.removeGame(entry.id)
        } catch {
            state.reportLibraryError(error.localizedDescription)
        }
    }
}

// MARK: - Artwork

/// Fallback artwork derived from the title itself: the initials, a stable
/// accent per name, and the backend as the badge. No asset is invented and no
/// image is looked up on disk, so two different titles never look identical
/// by accident.
struct GameMonogram: View {
    let name: String
    let backend: GameBackendChoice
    var height: CGFloat = 92

    static func initials(_ name: String) -> String {
        let words = name.split(whereSeparator: { $0 == " " || $0 == "-" || $0 == "_" || $0 == "." })
            .filter { !$0.isEmpty }
        let letters: [Character] = words.prefix(2).compactMap { $0.first }.map { Character($0.uppercased()) }
        if letters.isEmpty {
            return name.isEmpty ? "?" : String(name.uppercased().first!)
        }
        return String(letters)
    }

    /// A stable hue from a stable hash, so the same title keeps its colour.
    static func hue(_ name: String) -> Double {
        var hash: UInt64 = 1469598103934665603
        for byte in name.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 1099511628211
        }
        return Double(hash % 360) / 360.0
    }

    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(hue: Self.hue(name), saturation: 0.45, brightness: 0.55),
                                    Color(hue: Self.hue(name), saturation: 0.60, brightness: 0.32)],
                           startPoint: .topLeading,
                           endPoint: .bottomTrailing)
            Text(Self.initials(name))
                .font(.system(size: height * 0.38, weight: .semibold, design: .rounded))
                .foregroundStyle(.white.opacity(0.92))
            VStack {
                Spacer()
                HStack {
                    Text(backend.shortName)
                        .font(.system(size: 9, weight: .semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.black.opacity(0.35))
                        .foregroundStyle(.white.opacity(0.9))
                        .clipShape(Capsule())
                    Spacer()
                }
            }
            .padding(8)
        }
        .frame(height: height)
        .frame(maxWidth: .infinity)
        .clipped()
    }
}

/// The badge colour for a readiness headline.
enum ReadinessStyle {
    static func color(_ report: LaunchReadinessReport?) -> Color {
        guard let report else { return Theme.textTertiary }
        if report.blocking.contains(where: { $0.status == .failed }) { return Theme.statusRed }
        if report.checks.contains(where: { $0.status == .warning }) { return Theme.statusYellow }
        if report.checks.contains(where: { $0.status == .unknown }) { return Theme.textSecondary }
        return report.isReady ? Theme.statusGreen : Theme.textTertiary
    }

    /// When the entry's own storage is the problem, the badge names the drive
    /// rather than reporting a claim about a game it cannot read.
    static func label(for row: GameListRow) -> String {
        row.storage.isStorageProblem ? row.storage.label : label(row.readiness)
    }

    static func color(for row: GameListRow) -> Color {
        row.storage.isStorageProblem ? Theme.statusYellow : color(row.readiness)
    }

    static func label(_ report: LaunchReadinessReport?) -> String {
        guard let report else { return "Not checked" }
        if report.blocking.contains(where: { $0.status == .failed }) { return "Blocked" }
        if report.checks.contains(where: { $0.status == .warning }) { return "Warning" }
        if report.checks.contains(where: { $0.status == .unknown }) { return "Unverified" }
        return report.isReady ? "Ready" : "Unknown"
    }
}

// MARK: - Grid card

struct GameGridCard: View {
    let row: GameListRow
    let isBusy: Bool
    let onOpen: () -> Void
    let onConfigure: () -> Void
    let onRemove: () -> Void
    let onLaunch: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: onOpen) {
                GameMonogram(name: row.entry.displayName, backend: row.entry.backend)
            }
            .buttonStyle(.plain)
            VStack(alignment: .leading, spacing: 6) {
                Text(row.entry.displayName)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(row.entry.detectedFormat + " · " + row.entry.detectedArchitecture)
                    .font(.caption2)
                    .foregroundStyle(Theme.textTertiary)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    StatusBadge(text: ReadinessStyle.label(for: row),
                                color: ReadinessStyle.color(for: row))
                    Spacer()
                    Text(row.plan?.runtimeSource.label ?? "—")
                        .font(.caption2)
                        .foregroundStyle(Theme.textTertiary)
                }
                Text(row.statusText)
                    .font(.caption)
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 6) {
                    Button("Details", action: onOpen).controlSize(.small)
                    Button("Configure", action: onConfigure).controlSize(.small)
                    Spacer()
                    Button(action: onLaunch) {
                        if isBusy { ProgressView().controlSize(.mini) }
                        else { Image(systemName: "play.fill").font(.system(size: 10)) }
                    }
                    .controlSize(.small)
                    .disabled(isBusy || row.plan?.isPreparable != true)
                    .help(row.plan?.isPreparable == true ? "Prepare and launch" : "A launch cannot be prepared right now")
                    Menu {
                        Button("Configure…", action: onConfigure)
                        Button("Remove from library…", action: onRemove)
                    } label: {
                        Image(systemName: "ellipsis")
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .frame(width: 22)
                }
            }
            .padding(12)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }
}

// MARK: - List row

struct GameListRowView: View {
    let row: GameListRow
    let isBusy: Bool
    let onOpen: () -> Void
    let onConfigure: () -> Void
    let onRemove: () -> Void
    let onLaunch: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            GameMonogram(name: row.entry.displayName, backend: row.entry.backend, height: 54)
                .frame(width: 76)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(row.entry.displayName)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary)
                    StatusBadge(text: ReadinessStyle.label(for: row),
                                color: ReadinessStyle.color(for: row))
                }
                Text(row.entry.executablePath)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(Theme.textTertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(row.statusText)
                    .font(.caption)
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(2)
            }
            Spacer()
            Button("Details", action: onOpen).controlSize(.small)
            Button("Configure", action: onConfigure).controlSize(.small)
            Button(action: onLaunch) {
                if isBusy { ProgressView().controlSize(.mini) }
                else { Text("Launch") }
            }
            .controlSize(.small)
            .buttonStyle(.borderedProminent)
            .disabled(isBusy || row.plan?.isPreparable != true)
            Button(action: onRemove) {
                Image(systemName: "trash")
            }
            .buttonStyle(.borderless)
            .controlSize(.small)
            .help("Remove from the library (the executable is kept)")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }
}
