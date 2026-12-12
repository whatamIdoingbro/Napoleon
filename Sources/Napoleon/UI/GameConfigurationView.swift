import SwiftUI
import AppKit
import NapoleonCore

/// Edits one saved game: name, backend, the runtime that should run it, the
/// working directory, arguments and environment. Every Wine control is hidden
/// for an Xbox GDK title, with the reason stated, because that backend does
/// not take a Wine runtime.
struct GameConfigurationView: View {
    @Environment(AppState.self) private var state
    let entry: GameEntry
    let onClose: () -> Void

    @State private var name: String
    @State private var backend: GameBackendChoice
    @State private var workingDirectory: String
    @State private var argumentsText: String
    @State private var environmentText: String
    @State private var notes: String
    @State private var errorMessage: String?
    @State private var savedMessage: String?
    @State private var isSaving = false

    init(entry: GameEntry, onClose: @escaping () -> Void) {
        self.entry = entry
        self.onClose = onClose
        _name = State(initialValue: entry.displayName)
        _backend = State(initialValue: entry.backend)
        _workingDirectory = State(initialValue: entry.workingDirectory)
        _argumentsText = State(initialValue: entry.launchArguments.joined(separator: " "))
        _environmentText = State(initialValue: entry.environmentOverrides
            .sorted { $0.key < $1.key }
            .map { $0.key + "=" + $0.value }
            .joined(separator: "\n"))
        _notes = State(initialValue: entry.notes)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Configure " + entry.displayName)
                        .font(.system(size: 16, weight: .semibold, design: .rounded))
                        .foregroundStyle(Theme.textPrimary)
                    Spacer()
                    Button("Close", action: onClose)
                        .keyboardShortcut(.cancelAction)
                }
                Text(entry.executablePath)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(Theme.textSecondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 12) {
                    StatusBadge(text: entry.detectedFormat + " · " + entry.detectedArchitecture,
                                color: Theme.accent)
                    Text("Detected when added; re-read on every launch attempt.")
                        .font(.caption2)
                        .foregroundStyle(Theme.textTertiary)
                    Spacer()
                    Button {
                        NSWorkspace.shared.selectFile(entry.executablePath, inFileViewerRootedAtPath: "")
                    } label: {
                        Label("Reveal in Finder", systemImage: "folder")
                    }
                    .controlSize(.small)
                }
            }
            .padding(20)

            Divider().overlay(Theme.border)

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    field("Name") {
                        TextField("Name", text: $name)
                            .textFieldStyle(.roundedBorder)
                    }
                    backendSection
                    runtimeSection
                    field("Working directory") {
                        TextField("Default: the executable\u{2019}s folder", text: $workingDirectory)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12, design: .monospaced))
                    }
                    field("Launch arguments") {
                        TextField("e.g. -windowed 1280x720", text: $argumentsText)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12, design: .monospaced))
                    }
                    field("Environment overrides") {
                        TextField("NAME=VALUE, one per line", text: $environmentText, axis: .vertical)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12, design: .monospaced))
                            .lineLimit(3...6)
                    }
                    field("Notes") {
                        TextField("Shown with this game", text: $notes, axis: .vertical)
                            .textFieldStyle(.roundedBorder)
                            .lineLimit(1...4)
                    }
                    if let plan = state.gamePlan(entry.id) {
                        launchConditions(plan)
                    }
                    if let errorMessage {
                        Text(errorMessage)
                            .font(.callout)
                            .foregroundStyle(Theme.statusRed)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let savedMessage {
                        Text(savedMessage)
                            .font(.caption)
                            .foregroundStyle(Theme.statusGreen)
                    }
                }
                .padding(24)
            }

            Divider().overlay(Theme.border)

            HStack {
                Text("Saving changes does not launch the game.")
                    .font(.caption)
                    .foregroundStyle(Theme.textTertiary)
                Spacer()
                Button(isSaving ? "Saving…" : "Save changes") { Task { await save() } }
                    .buttonStyle(.borderedProminent)
                    .disabled(isSaving || name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(20)
        }
        .frame(minWidth: 660, minHeight: 560)
        .background(Theme.background)
    }

    // MARK: Backend

    private var backendSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Backend")
                .font(.caption)
                .foregroundStyle(Theme.textSecondary)
            Picker("Backend", selection: $backend) {
                ForEach(GameBackendChoice.allCases, id: \.rawValue) { choice in
                    Text(choice.displayName).tag(choice)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)

            let availability = GameBackendChoice.availability(
                state.backends.first { $0.id == backend.backendID }, for: backend)
            HStack(spacing: 6) {
                StatusBadge(text: availability.readiness.label,
                            color: AddGameView.color(for: availability.readiness))
                Text(availability.backendName)
                    .font(.caption)
                    .foregroundStyle(Theme.textTertiary)
            }
            ForEach(availability.details, id: \.self) { detail in
                Text("• " + detail)
                    .font(.caption2)
                    .foregroundStyle(Theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: Runtime

    // MARK: Backend note

    /// §15.56 removed the ordinary Wine runtime authority. A game is bound to
    /// exactly one backend and that backend owns its own runtime, so there is
    /// no runtime picker here: the only thing a user can choose is the backend.
    @ViewBuilder
    private var runtimeSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Runtime")
                .font(.caption)
                .foregroundStyle(Theme.textSecondary)
            Text(backend.usesWineRuntime
                 ? "Xbox GDK titles run inside the VIctory runtime, which owns its own Wine, D3DMetal and prefix. Napoleon does not select or manage those; it validates them and refuses the launch when they are not available."
                 : "Not applicable. A native macOS title is executed directly and no compatibility runtime is involved.")
                .font(.caption)
                .foregroundStyle(Theme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Conditions

    private func launchConditions(_ plan: GameLaunchPlan) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("What a launch would do now")
                .font(.caption)
                .foregroundStyle(Theme.textSecondary)
            if let blocker = plan.blocker {
                Text(blocker.message)
                    .font(.caption)
                    .foregroundStyle(Theme.statusRed)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("All conditions are met; the launch can be prepared.")
                    .font(.caption)
                    .foregroundStyle(Theme.statusGreen)
            }
            ForEach(plan.conditions, id: \.self) { condition in
                Text("• " + condition)
                    .font(.caption2)
                    .foregroundStyle(Theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.cardElevated)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func field<Content: View>(_ label: String,
                                      @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.caption)
                .foregroundStyle(Theme.textSecondary)
            content()
        }
    }

    // MARK: Actions


    private func save() async {
        isSaving = true
        errorMessage = nil
        savedMessage = nil
        defer { isSaving = false }

        do {
            try await state.updateGame(entry.id,
                                       displayName: name,
                                       backend: backend,
                                       runtimePreference: .some(nil),
                                       workingDirectory: workingDirectory,
                                       launchArguments: ArgumentSplitter.split(argumentsText),
                                       environmentOverrides: GameSettingsParser.parse(environmentText),
                                       notes: notes)
            savedMessage = "Saved. Nothing was launched."
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}