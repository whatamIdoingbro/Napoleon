import Foundation

/// The outcome of asking the launch service to start a saved game. A refusal
/// is a value, not an exception the UI has to translate: every case says
/// whether a process was actually created.
/// Consumed on the main actor only: it carries the live `RunningGame`.
public enum GameLaunchOutcome {
    /// A process was created and is monitored by the execution engine.
    case started(GameLaunchPlan, RunningGame)
    /// Nothing was started, and this is exactly why.
    case refused(GameLaunchBlocker, GameLaunchPlan)

    /// True only when a process really exists. A prepared configuration is
    /// never reported as a launch.
    public var didStartProcess: Bool {
        if case .started = self { return true }
        return false
    }

    @MainActor
    public var message: String {
        switch self {
        case .started(let plan, let game):
            return "Launched \(plan.displayName) via \(game.backendName) — pid \(game.pid)"
        case .refused(let blocker, _):
            return blocker.message
        }
    }
}

extension GameLaunchService {
    /// Builds the exact request the execution engine will run. Separated from
    /// `launch` so tests can assert the request without any process existing:
    /// arguments, working directory and environment are preserved verbatim.
    public func request(for entry: GameEntry,
                         plan: GameLaunchPlan) async -> LaunchRequest {
        let url = entry.executableURL
        let attributes = try? FileManager.default.attributesOfItem(atPath: entry.executablePath)
        let size = (attributes?[.size] as? NSNumber)?.int64Value ?? 0
        let file = DiscoveredFile(
            id: entry.id.uuidString,
            name: entry.executableFileName,
            relativePath: entry.executableFileName,
            url: url,
            size: size,
            category: .executable,
            format: ExecutableFormat(rawValue: entry.detectedFormat) ?? .unknown,
            peAnalysis: PEAnalyzer.analyzeFile(at: url))
        return LaunchRequest(
            titleName: entry.displayName,
            file: file,
            backendID: entry.backend.backendID,
            arguments: entry.launchArguments,
            environment: entry.environmentOverrides,
            workingDirectory: URL(filePath: entry.resolvedWorkingDirectory, directoryHint: .isDirectory),
            prefixPath: nil)
    }

    /// Loads the entry, verifies the executable again, validates the backend,
    /// resolves the runtime through the authority, then hands the request to
    /// the one execution engine. A refusal is recorded on the entry so the
    /// user can see it later, and no other backend or runtime is ever tried
    /// as a substitute.
    public func launch(_ id: UUID,
                       execution: ExecutionManager,
                       profileName: String? = nil) async throws -> GameLaunchOutcome {
        // Everything below happens on the main actor: `ExecutionManager` owns
        // the backend catalogue and the running list, and reading them from
        // another actor would be a data race.
        guard let entry = try await store.entry(id) else {
            throw GameLibraryError.entryNotFound(id.uuidString)
        }
        // §6B: the plan is built from refreshed backends, never from the
        // defaults a freshly constructed backend reports.
        await execution.prepare()
        let plan = await self.plan(for: entry, backends: execution.backendInfos())
        if let blocker = plan.blocker {
            await record(entry: entry, plan: plan, state: "refused", game: nil,
                         failure: blocker.message)
            return .refused(blocker, plan)
        }
        let request = await self.request(for: entry, plan: plan)
        do {
            let game = try await execution.launch(request, profileName: profileName)
            await record(entry: entry, plan: plan, state: "running", game: game, failure: nil)
            return .started(plan, game)
        } catch let error as LaunchError {
            let blocker = Self.blocker(for: error)
            await record(entry: entry, plan: plan, state: "failed", game: nil,
                         failure: blocker.message)
            return .refused(blocker, plan)
        }
    }

    /// Writes the attempt back onto the entry. Recording failure never masks
    /// the original outcome, so a read-only library file cannot turn a
    /// launch into a different result.
    private func record(entry: GameEntry,
                         plan: GameLaunchPlan,
                         state: String,
                         game: RunningGame?,
                         failure: String?) async {
        // The process identity is copied on the main actor, where it lives.
        let pid = await MainActor.run { game?.pid }
        let runtimeDescription = await MainActor.run {
            game?.runtimeDescription ?? "No compatibility runtime involved"
        }
        let summary = GameLaunchSummary(
            state: state,
            pid: pid,
            exitCode: nil,
            runtimeID: nil,
            runtimeDescription: runtimeDescription,
            backendID: entry.backend.backendID,
            failureReason: failure)
        try? await store.recordLaunch(entry.id, summary: summary)
    }

    /// Maps the execution engine typed error onto the library vocabulary
    /// without losing the reason.
    static func blocker(for error: LaunchError) -> GameLaunchBlocker {
        switch error {
        case .runtimeMissing(let detail):
            // §15.56: Napoleon no longer resolves a Wine runtime, so this can only
            // describe a backend-side environment problem. It is reported as one.
            return .executableNotLaunchable(detail)
        case .backendNotReady(let backend):
            return .backendUnavailable(value: BackendAvailability(
                backendID: backend,
                backendName: backend,
                readiness: .unavailable,
                details: ["The backend cannot run this executable right now."],
                legacyDependency: nil))
        case .notLaunchable(let name):
            return .executableNotLaunchable(name)
        case .alreadyRunning(let name):
            return .invalidConfiguration(name + " is already running.")
        default:
            return .invalidConfiguration(error.errorDescription ?? String(describing: error))
        }
    }
}