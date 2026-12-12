import SwiftUI
import NapoleonCore

/// First-run onboarding. It is skippable at every step, its dismissal is
/// persisted through the existing preferences, and it can be replayed from
/// Settings — dismissal is never a one-way door.
struct OnboardingView: View {
    @Environment(AppState.self) private var state
    let onFinish: () -> Void

    private var step: OnboardingFlow.Step { state.onboardingStep }

    var body: some View {
        VStack(spacing: 0) {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(24)
            Divider()
            footer
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
        }
        .frame(width: 560, height: 460)
        .background(Theme.card)
    }

    // MARK: Step content

    @ViewBuilder
    private var content: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Text("Step \(step.index + 1) of \(OnboardingFlow.Step.allCases.count)")
                    .font(.caption2)
                    .foregroundStyle(Theme.textTertiary)
                Spacer()
                ForEach(OnboardingFlow.Step.allCases) { item in
                    Capsule()
                        .fill(item.index <= step.index ? Theme.accent : Theme.cardElevated)
                        .frame(width: 18, height: 3)
                }
            }
            Text(step.title)
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
            switch step {
            case .welcome: welcome
            case .runtime: runtime
            case .backends: backends
            case .addGame: addGame
            case .completion: completion
            }
        }
    }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 10) {
            bullet("Napoleon catalogs Windows executables on this Mac and explains, per title, what a launch would need.", "folder")
            bullet("It never copies, moves or modifies game files, and it never runs a game to find out whether it works.", "lock.shield")
            bullet("Every status you see comes from a check that actually ran. When something cannot be verified, Napoleon says so instead of guessing.", "questionmark.circle")
            Divider().padding(.vertical, 4)
            Text("You can skip this tour at any time; it does not change any settings.")
                .font(.caption)
                .foregroundStyle(Theme.textTertiary)
        }
    }

    /// The one thing a new user must understand about §15.56: Napoleon no longer
    /// installs or manages an ordinary Wine runtime, so this is not a missing
    /// download they should go and fetch.
    private var runtime: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "info.circle")
                    .foregroundStyle(Theme.statusYellow)
                Text("Ordinary Wine installation is not supported by Napoleon.")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(Theme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("Napoleon used to install and build its own Wine runtime. That project has been discontinued: the code is gone from the app, not hidden behind a switch. There is no Wine installer to find, and Napoleon will never download or build one for you.")
                .font(.caption)
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Divider().opacity(0.4)
            bullet("Native macOS applications are still managed here, launched directly by the system.", "macwindow")
            bullet("Xbox GDK compatibility is a separate backend, provided by the external VIctory project rather than by Napoleon.", "gamecontroller")
            bullet("An Xbox GDK title needs its own complete environment. Napoleon detects it and reports what is missing; it never installs it.", "magnifyingglass")
            bullet("GTA VI support is experimental and incomplete. A detected backend does not mean the game will start.", "exclamationmark.triangle")
        }
    }

    private var backends: some View {
        VStack(alignment: .leading, spacing: 12) {
            backendCard(GameBackendChoice.xboxGDK,
                        "Xbox console titles need the VIctory project's own stack: its patched Wine, its loader host and D3DMetal. Napoleon prepares the request and reports real status; it claims no independent compatibility, and a GDK title never receives a Wine runtime.")
            backendCard(GameBackendChoice.native,
                        "Native macOS applications run directly. No compatibility layer, no translation, and nothing to configure.")
            Text("You choose the backend when you add a game. Napoleon never infers it from a file name.")
                .font(.caption)
                .foregroundStyle(Theme.textTertiary)
        }
    }

    private var addGame: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Adding a game stores its path and settings in Napoleon's library — nothing else.")
                .font(.callout)
                .foregroundStyle(Theme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            bullet("You pick the executable in a file browser; Napoleon never guesses a path.", "cursorarrow.click")
            bullet("Before saving, Napoleon reads the header and shows the facts it found.", "doc.text.magnifyingglass")
            bullet("Removing an entry later forgets it; the executable is never deleted.", "trash")
            Text("You can do this later from Library → Add Game…")
                .font(.caption)
                .foregroundStyle(Theme.textTertiary)
                .padding(.top, 2)
        }
    }

    private var completion: some View {
        VStack(alignment: .leading, spacing: 10) {
            bullet("Library — your saved games, with search, filters and readiness.", "square.grid.2x2")
            bullet("Runtime Manager — what is installed, validated and selected.", "wrench.and.screwdriver")
            bullet("Diagnostics — hardware, logs and launch history.", "waveform.path.ecg")
            Text("Napoleon will not launch anything until you ask it to.")
                .font(.caption)
                .foregroundStyle(Theme.textTertiary)
                .padding(.top, 4)
        }
    }

    private func bullet(_ text: String, _ icon: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 11))
                .foregroundStyle(Theme.accent)
                .frame(width: 16)
            Text(text)
                .font(.callout)
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func backendCard(_ choice: GameBackendChoice, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(choice.displayName)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary)
                    StatusBadge(text: choice.usesWineRuntime ? "Wine runtime" : "VIctory stack",
                                color: choice.usesWineRuntime ? Theme.accent : Theme.statusYellow)
                }
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.cardElevated)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: 10) {
            Button("Skip") { onFinish() }
                .controlSize(.small)
                .help("Close the tour. Nothing is changed.")
            Spacer()
            if step != .welcome {
                Button("Back") { state.retreatOnboarding() }
                .controlSize(.small)
            }
            if step == .completion {
                Button("Start using Napoleon") { onFinish() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
            } else {
                Button("Continue") { state.advanceOnboarding() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
            }
        }
    }
}
