import SwiftUI
import AppKit
import NapoleonCore

struct SettingsView: View {
    @Environment(AppState.self) private var state
    @AppStorage(AppState.scanOnLaunchKey) private var scanOnLaunch = true
    @AppStorage(AppState.verboseLoggingKey) private var verboseLogging = false
    @AppStorage(AppState.accentKey) private var accent = "cyan"
    @State private var gdk: XboxGDKReport?

    var body: some View {
        Form {
            Section("Library") {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Sort, filter and search preferences are kept between launches.")
                        .font(.caption)
                        .foregroundStyle(Theme.textTertiary)
                    HStack(spacing: 10) {
                        Button("Show onboarding again") { state.restartOnboarding() }
                        Button("Reset library view") { GameLibraryPreferences.clear() }
                        Spacer()
                    }
                }
            }
            Section("Game directory") {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(state.gameDirectory.path)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(Theme.textSecondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Button("Change…") { chooseDirectory() }
                    }
                    HStack(spacing: 6) {
                        Circle()
                            .fill(state.isGameDirectoryValid ? Theme.statusGreen : Theme.statusYellow)
                            .frame(width: 6, height: 6)
                        Text((state.report?.rootValid ?? false)
                             ? "Accessible and readable"
                             : "Not yet validated (run a scan)")
                            .font(.caption)
                            .foregroundStyle(Theme.textTertiary)
                        Spacer()
                        if state.isScanning {
                            ProgressView()
                                .controlSize(.mini)
                        }
                    }
                }
            }

            Section("Appearance") {
                Picker("Accent color", selection: $accent) {
                    Text("Cyan").tag("cyan")
                    Text("Indigo").tag("indigo")
                    Text("Violet").tag("violet")
                    Text("Green").tag("green")
                }
                .pickerStyle(.segmented)
            }

            Section("VIctory") {
                VStack(alignment: .leading, spacing: 8) {
                    Text("VIctory checkout")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(Theme.textSecondary)
                    HStack {
                        Text(UserDefaults.standard.string(forKey: AppState.victoryPathKey)?.isEmpty == false
                             ? UserDefaults.standard.string(forKey: AppState.victoryPathKey)!
                             : "Automatic detection")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(Theme.textSecondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Button("Choose…") { chooseVictoryDirectory() }
                        Button("Clear") { Task { await state.setVictoryPath(nil); gdk = await state.currentGDKReport() } }
                    }
                    HStack(spacing: 6) {
                        Circle()
                            .fill(gdk?.isAvailable == true ? Theme.statusGreen
                                  : (gdk == nil ? Theme.statusGray : Theme.statusYellow))
                            .frame(width: 6, height: 6)
                        Text(gdkLabel)
                            .font(.caption)
                            .foregroundStyle(Theme.textTertiary)
                        Spacer()
                        Button("Refresh") {
                            Task {
                                await state.refreshRuntimes()
                                gdk = await state.currentGDKReport()
                            }
                        }
                        .controlSize(.small)
                    }
                }
                Text("Napoleon launches Xbox GDK titles through VIctory. Ordinary Wine is not managed by Napoleon and is not a supported runtime here.")
                    .font(.caption)
                    .foregroundStyle(Theme.textTertiary)
            }

            Section("Startup") {
                Toggle("Scan game directory on launch", isOn: $scanOnLaunch)
            }

            Section("Diagnostics") {
                Toggle("Verbose logging", isOn: $verboseLogging)
                Text("All logging goes through OSLog (subsystem: com.sanketh.napoleon). View entries in Console.app or the in-app Diagnostics pane.")
                    .font(.caption)
                    .foregroundStyle(Theme.textTertiary)
            }

            Section("About") {
                KeyValueRow(key: "Application", value: "Napoleon")
                KeyValueRow(key: "Version", value: AppInfo.version)
                KeyValueRow(key: "Architecture", value: "arm64 (Apple Silicon native)")
            }
        }
        .task { gdk = await state.currentGDKReport() }
        .formStyle(.grouped)
        .frame(width: 520, height: 480)
    }

    private func chooseVictoryDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = false
        panel.message = "Choose the VIctory checkout directory."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            await state.setVictoryPath(url.path)
            gdk = await state.currentGDKReport()
        }
    }

    private var gdkLabel: String {
        guard let gdk else { return "Checking VIctory…" }
        switch gdk.state {
        case .available:    return "Available — required VIctory components validated"
        case .incomplete:   return "Incomplete — " + gdk.unsatisfiedComponents.map(\.name).joined(separator: ", ")
        case .notInstalled: return "Not installed — VIctory was not detected"
        }
    }

    private func chooseDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.directoryURL = state.gameDirectory
        panel.message = "Choose the directory containing your games."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await state.setGameDirectory(url) }
    }
}