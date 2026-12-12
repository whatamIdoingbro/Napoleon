import SwiftUI
import NapoleonCore

/// The Xbox GDK status strip shown above the game library.
///
/// §15.56 removed the ordinary Wine runtime manager, so this replaces the old
/// runtime diagnostics section with something that reflects what Napoleon is
/// now: a GDK-focused project. Every line is read from the real detected
/// `VIctoryInstallation`; nothing is inferred, and nothing here can install
/// or repair anything.
struct RuntimeDiagnosticsSection: View {
    @Environment(AppState.self) private var state

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if let installation = state.victoryInstallation {
                installed(installation)
            } else {
                notInstalled
            }
            footnote
        }
        .padding(18)
        .background(Theme.card)
        .clipShape(RoundedRectangle(cornerRadius: 14))
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "gamecontroller")
                .foregroundStyle(Theme.accent)
            Text("Xbox GDK backend")
                .font(.headline)
            Spacer()
            statusBadge
        }
    }

    private var statusBadge: some View {
        let runnable = state.victoryInstallation?.isRunnable == true
        let installed = state.victoryInstallation != nil
        return Text(installed ? (runnable ? "AVAILABLE" : "INCOMPLETE") : "NOT INSTALLED")
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(installed ? (runnable ? Theme.statusGreen.opacity(0.16) : Theme.statusYellow.opacity(0.16))
                                  : Theme.textSecondary.opacity(0.16))
            .foregroundStyle(installed ? (runnable ? Theme.statusGreen : Theme.statusYellow) : Theme.textSecondary)
            .clipShape(Capsule())
    }

    private func installed(_ installation: VIctoryInstallation) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            detailRow("Checkout", installation.rootPath)
            if let version = installation.wineVersion {
                detailRow("VIctory Wine", version + " · " + installation.wineArchitecture)
            } else {
                detailRow("VIctory Wine", "version query did not answer")
            }
            detailRow("D3DMetal", installation.d3dmetalPath.map { URL(filePath: $0).lastPathComponent } ?? "not found")
            detailRow("victory.exe", URL(filePath: installation.victoryExePath).lastPathComponent)
            if !installation.missingRequired.isEmpty {
                ForEach(installation.missingRequired) { component in
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(Theme.statusYellow)
                            .font(.caption)
                        Text("\(component.name): \(component.detail)")
                            .font(.caption)
                            .foregroundStyle(Theme.textSecondary)
                    }
                }
            }
        }
    }

    private var notInstalled: some View {
        Text("VIctory was not detected. Xbox GDK execution is provided by the separate VIctory project (github.com/halfwave50/VIctory-macOS); Napoleon never installs, downloads or builds it, and provides no ordinary Wine runtime of its own.")
            .font(.caption)
            .foregroundStyle(Theme.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var footnote: some View {
        VStack(alignment: .leading, spacing: 4) {
            Divider().opacity(0.4)
            Text("Experimental and incomplete. GTA VI initialization and rendering failures are not yet resolved; a detected backend does not mean a title will run.")
                .font(.caption2)
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            if !state.rosettaAvailable {
                Text("Rosetta 2 is not installed. Every x86-64 component of the GDK stack needs it.")
                    .font(.caption2)
                    .foregroundStyle(Theme.statusYellow)
            }
        }
    }

    private func detailRow(_ label: String, _ value: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(label)
                .font(.caption.weight(.medium))
                .frame(width: 96, alignment: .leading)
            Text(value)
                .font(.caption)
                .foregroundStyle(Theme.textSecondary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }
}