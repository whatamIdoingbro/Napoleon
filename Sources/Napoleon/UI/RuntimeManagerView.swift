import SwiftUI
import AppKit
import NapoleonCore

/// Xbox GDK backend diagnostics.
///
/// Napoleon no longer manages an ordinary Wine runtime, prefixes or installers.
/// Everything shown here is read from the real, detected VIctory checkout; a
/// value that could not be determined is reported as unknown rather than as a
/// convenient success. Nothing on this screen can install or repair VIctory.
struct RuntimeManagerView: View {
    @Environment(AppState.self) private var state

    @State private var report: XboxGDKReport?
    @State private var isRefreshing = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                checkoutSection
                runtimeSection
                prefixSection
                rosettaSection
                componentSection
                gateSection
                footnoteSection
            }
            .padding(28)
        }
        .background(Theme.background)
        .task { await reload() }
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Xbox GDK backend")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                Text("Execution is provided by the external VIctory project. Napoleon orchestrates, validates and reports; VIctory owns the runtime.")
                    .font(.caption)
                    .foregroundStyle(Theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if isRefreshing { ProgressView().controlSize(.small) }
            Button("Refresh") { Task { await reload() } }
                .disabled(isRefreshing)
        }
    }

    // MARK: - Checkout

    private var checkoutSection: some View {
        card("VIctory checkout") {
            row("Path", report?.rootPath ?? "not detected")
            row("Launcher", report?.launcherScriptPath ?? "not detected")
            row("State", stateLabel)
            HStack(spacing: 8) {
                Button("Choose checkout…") { chooseCheckout() }
                Button("Clear saved path") {
                    Task {
                        await state.setVictoryPath(nil)
                        await reload()
                    }
                }
                Spacer()
            }
            .padding(.top, 4)
            Text("The saved path is a preference. Detection still validates every required component before this backend reports availability.")
                .font(.caption2)
                .foregroundStyle(Theme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var checkoutHint: String {
        guard let report else { return "Collecting the current installation…" }
        switch report.state {
        case .available:
            return "Every required component validated on disk."
        case .incomplete:
            return "Present but not runnable: "
                + report.unsatisfiedComponents.map(\.name).joined(separator: ", ")
        case .notInstalled:
            return "VIctory was not found. Install it separately and select its checkout above."
        }
    }

    private var stateLabel: String {
        guard let report else { return "checking…" }
        switch report.state {
        case .available: return "AVAILABLE"
        case .incomplete: return "INCOMPLETE"
        case .notInstalled: return "NOT INSTALLED"
        }
    }

    private var stateColor: Color {
        guard let report else { return Theme.statusGray }
        switch report.state {
        case .available: return Theme.statusGreen
        case .incomplete: return Theme.statusYellow
        case .notInstalled: return Theme.statusRed
        }
    }

    // MARK: - Runtime

    private var runtimeSection: some View {
        card("Runtime components") {
            row("VIctory Wine", report?.winePath ?? "not detected")
            row("Wine version", report?.wineVersion ?? "version query did not answer")
            row("Wine architecture", report?.wineArchitecture ?? "unknown")
            row("victory.exe", report?.victoryExePath ?? "not detected")
            row("D3DMetal", report?.d3dmetalPath ?? "not detected")
            row("D3DMetal version", report?.d3dmetalVersion ?? "unknown")
        }
    }

    // MARK: - Prefix

    private var prefixSection: some View {
        card("Wine prefix") {
            row("Prefix", report?.winePrefixPath ?? "not detected")
            row("Patch stamp", {
                guard let report, let stamp = report.patchStampPresent else { return "unknown" }
                return stamp ? "present" : "MISSING"
            }())
            Text("VIctory owns its prefix. Napoleon never creates, deletes or repairs it; the prefix is reported so a launch failure can be attributed correctly.")
                .font(.caption2)
                .foregroundStyle(Theme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Rosetta

    private var rosettaSection: some View {
        card("Rosetta 2") {
            row("Availability", report?.rosettaAvailable == true ? "available" : "NOT installed")
            Text("Every x86-64 component of the GDK stack requires Rosetta 2 on Apple silicon.")
                .font(.caption2)
                .foregroundStyle(Theme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Components

    private var componentSection: some View {
        card("Validated components") {
            if let components = report?.components, !components.isEmpty {
                ForEach(components, id: \.id) { component in
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: component.state == "ok" ? "checkmark.circle.fill" : "xmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(component.state == "ok" ? Theme.statusGreen : Theme.statusYellow)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(component.name)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(Theme.textPrimary)
                            Text(component.detail)
                                .font(.caption2)
                                .foregroundStyle(Theme.textTertiary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer()
                    }
                }
            } else {
                Text("No components were validated because no checkout was detected.")
                    .font(.caption)
                    .foregroundStyle(Theme.textSecondary)
            }
        }
    }

    // MARK: - Gate

    private var gateSection: some View {
        card("Launch gate") {
            HStack(spacing: 8) {
                Circle().fill(stateColor).frame(width: 7, height: 7)
                Text(stateLabel)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(stateColor)
                Spacer()
            }
            Text(checkoutHint)
                .font(.caption)
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Text("Napoleon refuses to start an Xbox GDK title unless this report is AVAILABLE. It never substitutes another backend when Xbox GDK was selected.")
                .font(.caption2)
                .foregroundStyle(Theme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Footnote

    private var footnoteSection: some View {
        Text("This screen reports what was detected. It does not claim that a title will render, initialize or accept input.")
            .font(.caption2)
            .foregroundStyle(Theme.textTertiary)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: - Actions

    private func reload() async {
        isRefreshing = true
        await state.refreshRuntimes()
        report = await state.currentGDKReport()
        isRefreshing = false
    }

    private func chooseCheckout() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = false
        panel.message = "Choose the VIctory checkout directory."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            await state.setVictoryPath(url.path)
            await reload()
        }
    }

    // MARK: - Small builders

    private func card<Content: View>(_ title: String,
                                     @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
            content()
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card)
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(label)
                .font(.caption.weight(.medium))
                .foregroundStyle(Theme.textSecondary)
                .frame(width: 128, alignment: .leading)
            Text(value)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(Theme.textPrimary)
                .lineLimit(2)
                .truncationMode(.middle)
                .textSelection(.enabled)
            Spacer(minLength: 0)
        }
    }
}