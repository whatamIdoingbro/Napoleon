import SwiftUI
import AppKit
import UniformTypeIdentifiers
import NapoleonCore

/// Adds one game: browse for a Windows executable, read what it really is,
/// choose the backend explicitly, and save a launch profile.
///
/// The picker never decides anything on its own. Selecting a file only fills
/// `selection` with the path that was chosen; whether it can be added, which
/// backend runs it and whether a runtime exists are all shown as separate
/// facts.
struct AddGameView: View {
    @Environment(AppState.self) private var state
    @Environment(\.dismiss) private var dismiss

    @State private var isBrowsing = false
    @State private var selectedPath: String?
    @State private var inspection: ExecutableInspection?
    @State private var name = ""
    @State private var backend: GameBackendChoice?
    @State private var workingDirectory = ""
    @State private var argumentsText = ""
    @State private var environmentText = ""
    @State private var notes = ""
    @State private var errorMessage: String?
    @State private var isSaving = false
    /// Kept so the security-scoped access can be released exactly once,
    /// whether the sheet is cancelled or the game is saved.
    @State private var scopedURL: URL?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider().overlay(Theme.border)
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    executableSection
                    if let inspection {
                        inspectionSection(inspection)
                        backendSection(inspection)
                        settingsSection(inspection)
                    }
                    if let errorMessage {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(Theme.statusRed)
                            Text(errorMessage)
                                .font(.callout)
                                .foregroundStyle(Theme.statusRed)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Theme.statusRed.opacity(0.08))
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                }
                .padding(24)
            }
            Divider().overlay(Theme.border)
            footer
        }
        .frame(minWidth: 720, minHeight: 620)
        .background(Theme.background)
        .fileImporter(isPresented: $isBrowsing,
                      allowedContentTypes: Self.allowedTypes,
                      allowsMultipleSelection: false) { result in
            handlePickerResult(result)
        }
        .onDisappear { releaseScopedAccess() }
    }

    /// Windows executables are not a registered content type in the way media
    /// files are, so the browser offers `.exe` plus a plain `.data` fallback:
    /// a game shipped without the extension must still be selectable.
    static var allowedTypes: [UTType] {
        var types: [UTType] = []
        if let exe = UTType(filenameExtension: "exe") { types.append(exe) }
        if let com = UTType(filenameExtension: "com") { types.append(com) }
        types.append(.data)
        types.append(.executable)
        return types
    }

    // MARK: Header / footer

    private var header: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Add a game")
                    .font(.system(size: 20, weight: .semibold, design: .rounded))
                    .foregroundStyle(Theme.textPrimary)
                Text("Choose a Windows executable, confirm what it is, and pick how Napoleon should run it.")
                    .font(.callout)
                    .foregroundStyle(Theme.textSecondary)
            }
            Spacer()
            Button("Cancel") { dismiss() }
                .keyboardShortcut(.cancelAction)
        }
        .padding(20)
    }

    private var footer: some View {
        HStack {
            if let inspection, let backend {
                Text("Adding this saves a launch profile. Nothing is launched now.")
                    .font(.caption)
                    .foregroundStyle(Theme.textTertiary)
            } else {
                Text("No file was copied or moved.")
                    .font(.caption)
                    .foregroundStyle(Theme.textTertiary)
            }
            Spacer()
            Button(isSaving ? "Saving…" : "Add to Library") { Task { await save() } }
                .buttonStyle(.borderedProminent)
                .disabled(!canSave || isSaving)
                .keyboardShortcut(.defaultAction)
        }
        .padding(20)
    }

    // MARK: Executable

    private var executableSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("Executable")
            HStack(spacing: 10) {
                Button { isBrowsing = true } label: {
                    Label(selectedPath == nil ? "Browse…" : "Choose Another…", systemImage: "folder")
                }
                if selectedPath == nil {
                    Text("No file selected. Napoleon never guesses a path.")
                        .font(.caption)
                        .foregroundStyle(Theme.textTertiary)
                }
                Spacer()
            }
            if let path = selectedPath {
                VStack(alignment: .leading, spacing: 3) {
                    Text(path)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(Theme.textPrimary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    if let inspection {
                        Text("\(inspection.fileSizeLabel) · filename \(inspection.fileName)")
                            .font(.caption)
                            .foregroundStyle(Theme.textTertiary)
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.cardElevated)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
    }

    // MARK: Inspection

    private func inspectionSection(_ inspection: ExecutableInspection) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                sectionTitle("What the file is")
                Spacer()
                StatusBadge(text: inspection.problem == nil ? "Windows image" : "Not usable",
                            color: inspection.problem == nil ? Theme.statusGreen : Theme.statusRed)
            }
            VStack(alignment: .leading, spacing: 8) {
                KeyValueRow(key: "Format", value: inspection.formatLabel)
                KeyValueRow(key: "Architecture", value: inspection.architectureLabel)
                if let machine = inspection.machine {
                    KeyValueRow(key: "PE machine", value: String(format: "0x%04X", machine))
                }
                KeyValueRow(key: "Subsystem", value: inspection.subsystemLabel)
                KeyValueRow(key: "Size", value: inspection.fileSizeLabel)
            }
            if let problem = inspection.problem {
                Text(problem.message)
                    .font(.caption)
                    .foregroundStyle(Theme.statusRed)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("A valid PE header means the file is a Windows image. It does not mean a runtime can run it: that is decided by the backend below.")
                    .font(.caption)
                    .foregroundStyle(Theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !inspection.consoleEvidence.isEmpty {
                Text("Console/GDK markers found: \(inspection.consoleEvidence.joined(separator: ", ")). This is evidence, not a classification — you choose the backend.")
                    .font(.caption)
                    .foregroundStyle(Theme.statusYellow)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: Backend

    private func backendSection(_ inspection: ExecutableInspection) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("How should Napoleon run it?")
            ForEach(GameBackendChoice.allCases, id: \.rawValue) { choice in
                backendRow(choice, inspection: inspection)
            }
        }
    }

    private func backendRow(_ choice: GameBackendChoice,
                             inspection: ExecutableInspection) -> some View {
        let availability = GameBackendChoice.availability(
            state.backends.first { $0.id == choice.backendID }, for: choice)
        let isChosen = backend == choice
        return Button {
            backend = choice
            if !choice.usesWineRuntime {

            } else {
                }
        } label: {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 8) {
                    Image(systemName: isChosen ? "largecircle.fill.circle" : "circle")
                        .foregroundStyle(isChosen ? Theme.accent : Theme.textTertiary)
                    Text(choice.displayName)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(Theme.textPrimary)
                    Spacer()
                    StatusBadge(text: availability.readiness.label,
                                color: Self.color(for: availability.readiness))
                }
                Text(choice.summary)
                    .font(.caption)
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let legacy = availability.legacyDependency {
                    Text("Depends on \(legacy)")
                        .font(.caption2)
                        .foregroundStyle(Theme.statusYellow)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if isChosen {
                    ForEach(availability.details, id: \.self) { detail in
                        Text("• \(detail)")
                            .font(.caption2)
                            .foregroundStyle(Theme.textTertiary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(13)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isChosen ? Theme.accent.opacity(0.08) : Theme.cardElevated)
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                     .strokeBorder(isChosen ? Theme.accent.opacity(0.5) : Color.clear))
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    // MARK: Settings

    private func settingsSection(_ inspection: ExecutableInspection) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("Launch settings")
            labeled("Name") {
                TextField("Game name", text: $name)
                    .textFieldStyle(.roundedBorder)
            }
            labeled("Working directory") {
                TextField("Default: the executable\u{2019}s folder", text: $workingDirectory)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12, design: .monospaced))
            }
            labeled("Launch arguments") {
                TextField("e.g. -windowed 1280x720", text: $argumentsText)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12, design: .monospaced))
            }
            labeled("Environment overrides") {
                TextField("NAME=VALUE, one per line", text: $environmentText, axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12, design: .monospaced))
                    .lineLimit(2...4)
            }
            labeled("Notes") {
                TextField("Shown with this game", text: $notes, axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .lineLimit(1...3)
            }
            if backend == .xboxGDK {
                Text("This title is handed to the Xbox GDK backend, which runs it inside VIctory. The runtime, its Wine and its prefix belong to VIctory; nothing about them is stored here.")
                    .font(.caption)
                    .foregroundStyle(Theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: Actions

    private func handlePickerResult(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else {
                // A dismissed or empty selection is not a game and must not
                // leave a half-built entry behind.
                _ = ExecutableInspector.resultAfterCancellation()
                return
            }
            releaseScopedAccess()
            // Decide access first, then inspect: an external volume needs the
            // scope for as long as we read the header, and the URL is the one
            // the user chose (no copying, no rewriting).
            let needsScope = url.startAccessingSecurityScopedResource()
            scopedURL = needsScope ? url : nil
            selectedPath = url.path
            let inspection = state.inspectExecutable(url)
            self.inspection = inspection
            if name.isEmpty {
                name = (inspection.fileName as NSString).deletingPathExtension
            }
            if backend == nil { backend = inspection.isWindowsExecutable ? .xboxGDK : .native }
        case .failure(let error):
            errorMessage = "The file could not be chosen: \(error.localizedDescription)"
        }
    }

    private func releaseScopedAccess() {
        if let scopedURL {
            scopedURL.stopAccessingSecurityScopedResource()
            self.scopedURL = nil
        }
    }


    private var canSave: Bool {
        guard let inspection, let backend else { return false }
        if inspection.problem != nil { return false }
        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return false }
        if backend == .xboxGDK && !inspection.isWindowsExecutable { return false }
        return true
    }

    private func save() async {
        guard let inspection, let backend else { return }
        isSaving = true
        errorMessage = nil
        defer { isSaving = false }
        do {
            // §15.56: no runtime preference is stored; the backend owns its runtime.
            let parsed = GameSettingsParser.parse(environmentText)
            try await state.addGame(executablePath: inspection.path,
                                    displayName: name,
                                    backend: backend,
                                    runtimePreference: nil,
                                    workingDirectory: workingDirectory,
                                    launchArguments: ArgumentSplitter.split(argumentsText),
                                    environmentOverrides: parsed,
                                    notes: notes)
            releaseScopedAccess()
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: Small helpers

    private func sectionTitle(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(Theme.textSecondary)
            .textCase(.uppercase)
    }

    private func labeled<Content: View>(_ label: String,
                                        @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.caption)
                .foregroundStyle(Theme.textSecondary)
            content()
        }
    }

    static func color(for readiness: BackendAvailability.Readiness) -> Color {
        switch readiness {
        case .available: return Theme.statusGreen
        case .validated: return Theme.statusGreen
        case .installed: return Theme.statusYellow
        case .experimental: return Theme.statusYellow
        case .legacyDependent: return Theme.statusYellow
        case .unavailable: return Theme.statusRed
        }
    }
}

/// `NAME=VALUE` lines, as typed in the environment field.
enum GameSettingsParser {
    static func parse(_ text: String) -> [String: String] {
        var result: [String: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { continue }
            if let pair = EnvironmentPair.parse(trimmed) {
                result.merge(pair) { _, new in new }
            }
        }
        return result
    }
}