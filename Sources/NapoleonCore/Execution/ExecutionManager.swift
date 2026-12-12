import Foundation
import Darwin
import Combine

/// Owns the game execution lifecycle:
/// validate → select backend → prepare environment → launch → verify process
/// creation → monitor → record → produce diagnostics.
/// Prevents duplicate launches; never blocks the UI.
@MainActor
public final class ExecutionManager: ObservableObject {
    public private(set) var backends: [any LaunchBackend]
    public private(set) var history: [LaunchRecord] = []

    @Published public private(set) var running: [RunningGame] = []

    private let historyStore: LaunchHistoryStore
    private let monitor = ProcessMonitor.shared
    private var monitorTask: Task<Void, Never>?
    private let logsDirectory: URL

    // MARK: Initialization barrier (§6A)

    /// Where initialization stands. This is the only readiness authority in
    /// the process: callers ask the manager, they never infer readiness from a
    /// freshly constructed backend or from history having been loaded.
    public enum Readiness: Equatable, Sendable {
        /// Nothing has been asked of this manager yet.
        case idle
        /// Initialization is running; concurrent callers join it.
        case initializing
        /// Every backend was refreshed at least once and detection has answered.
        case ready
        /// Initialization could not complete. The reason is the associated value.
        case failed(String)
    }

    public private(set) var readiness: Readiness = .idle

    /// Backends whose last refresh produced an honest non-ready status. These
    /// are diagnostics, not failures of initialization: a backend that cannot
    /// find its runtime is correctly unavailable.
    public private(set) var refreshProblems: [String] = []

    /// The backends this manager has refreshed at least once. A backend cannot
    /// report Ready until it appears here.
    private var refreshedBackends: Set<String> = []

    /// When detection last completed, for diagnostics only.
    public private(set) var lastRefresh: Date?

    /// The single in-flight initialization. Concurrent callers await this task
    /// instead of re-running runtime detection; it is cleared only after the
    /// state it produces has been published.
    private var initialization: Task<Void, Never>?

    /// - Parameter historyDirectory: override used by tests so launch records
    ///   never leak into the user real Application Support history.
    /// - Parameter backends: test seam; production passes nil and receives the
    ///   one authoritative catalogue from `makeCatalogue()`.
    public init(historyDirectory: URL? = nil,
                backends: [any LaunchBackend]? = nil) {
        historyStore = LaunchHistoryStore(directory: historyDirectory)
        // §15.56: the ordinary Wine and Game Porting Toolkit backends are gone.
        // Xbox GDK is served by its own backend and is never routed through Wine.
        // The catalogue is fixed at initialization: one authority, no copies.
        self.backends = backends ?? Self.makeCatalogue()
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?.appending(path: "Napoleon/Logs", directoryHint: .isDirectory)
        logsDirectory = base ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support/Napoleon/Logs")
        // No unstructured task here: readiness begins at `.idle` and only
        // `prepare()` can advance it. A caller that forgets to prepare gets a
        // deterministic refusal instead of a race.
    }

    // MARK: Backend access

    /// The one catalogue definition in the project. The application instance
    /// and any catalogue-only caller (the CLI) build from this, so the two
    /// cannot drift apart.
    public static func makeCatalogue() -> [any LaunchBackend] {
        [NativeMacBackend(), XboxGDKBackend()]
    }

    public func backend(withID id: String) -> (any LaunchBackend)? {
        backends.first { $0.info.id == id }
    }

    /// The authoritative backend catalogue. A backend that has not been
    /// refreshed by this manager is downgraded to Unavailable here, so a stale
    /// or freshly constructed backend can never be reported as Ready.
    public func backendInfos() -> [BackendInfo] {
        backends.map { backend in
            let info = backend.info
            guard info.status == .ready, !refreshedBackends.contains(info.id) else {
                return info
            }
            return BackendInfo(id: info.id,
                               name: info.name,
                               status: .unavailable,
                               formats: info.formats,
                               note: "Not refreshed yet in this execution manager.")
        }
    }

    /// Awaitable readiness barrier. Idempotent once ready, safe for concurrent
    /// callers (they share one initialization), and never uses a sleep.
    public func prepare() async {
        if readiness == .ready { return }
        if let initialization {
            await initialization.value
            return
        }
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.runInitialization()
        }
        initialization = task
        await task.value
    }

    private func runInitialization() async {
        readiness = .initializing
        await refreshBackends()
        // Readiness is decided by backend detection alone. History is a
        // separate concern that the application reconciles explicitly, so an
        // unreadable or slow history store can never change backend state.
        lastRefresh = Date()
        readiness = .ready
        initialization = nil
        let summary = backendInfos().map { $0.id + "=" + $0.status.label }.joined(separator: ", ")
        await LogStore.shared.add(level: .info, category: "execution",
                                  message: "Backend initialization complete — " + summary)
    }

    /// Reconciles launches that were interrupted, and reloads the history.
    /// Deliberately separate from `prepare()`: history is never a readiness
    /// input, and a catalogue-only caller (the CLI) leaves it untouched.
    public func reconcileHistory() async {
        await historyStore.reconcileInterruptedLaunches()
        history = await historyStore.all()
    }

    /// Refreshes all backends (runtime detection/validation). Explicit refresh
    /// remains available; it is also the body of the barrier.
    public func refreshBackends() async {
        var problems: [String] = []
        for backend in backends {
            await backend.refresh()
            refreshedBackends.insert(backend.info.id)
            if backend.info.status != .ready {
                let note = backend.info.note.isEmpty ? "" : " — " + backend.info.note
                problems.append(backend.info.name + ": " + backend.info.status.label + note)
            }
        }
        refreshProblems = problems
        lastRefresh = Date()
    }

    /// Backends that can run this executable, in preference order.
    public func availableBackends(for file: DiscoveredFile) -> [any LaunchBackend] {
        backends.filter { $0.canLaunch(file) }
    }

    // MARK: Launch

    /// The selection a backend receives. §15.56 removed the runtime authority,
    /// so this is a pure function of which backend was asked to launch: no
    /// runtime is searched for, and none can be substituted.
    public func resolveSelection(for request: LaunchRequest) async throws -> RuntimeSelection {
        switch request.backendID {
        case XboxGDKBackend.backendID:
            return RuntimeSelection.xboxGDK()
        case NativeMacBackend.backendID:
            return RuntimeSelection.native()
        default:
            // No other backend is registered. This is a programming error, not
            // a runtime problem, and it is reported as one.
            throw LaunchError.noBackend(request.backendID)
        }
    }

    /// Launches a game using the requested backend. Throws honest errors and
    /// records the failed attempt in history.
    public func launch(_ request: LaunchRequest, profileName: String? = nil) async throws -> RunningGame {
        // 0) Readiness barrier (§6D). The execution boundary never runs against
        //    a backend this manager has not refreshed, even if the caller
        //    forgot to prepare it.
        await prepare()

        // 1) Duplicate prevention.
        if let existing = running.first(where: { $0.executableURL == request.file.url && $0.isAlive }) {
            throw LaunchError.alreadyRunning(existing.titleName)
        }

        // 2) Backend validation.
        guard let backend = backend(withID: request.backendID) else {
            throw LaunchError.noBackend(request.backendID)
        }
        // §15.59: do NOT veto an explicitly requested backend with the
        // catalogue heuristic. "This image carries no console marker" is a
        // hint for choosing a backend, never proof that the user choice is
        // wrong: GTA VI own executable carries no such marker and was
        // therefore unlaunchable through Napoleon even though the backend can
        // run it. The backend re-validates the image at the point of launch,
        // where a real refusal is recorded with a real reason.
        // (availableBackends(for:) still uses canLaunch for discovery.)
        // The catalogue view, not the backend itself, decides readiness: a
        // backend that has never been refreshed is refused here.
        let readinessInfo = backendInfos().first { $0.id == request.backendID }
        guard readinessInfo?.status == .ready else {
            let name = readinessInfo?.name ?? request.backendID
            let stateLabel = readinessInfo?.status.label ?? "not initialised"
            let note = readinessInfo?.note ?? ""
            let reason = "Backend " + name + " is " + stateLabel
                + (note.isEmpty ? "" : " — " + note)
            let record = Self.record(for: request, backend: backend, selection: nil, error: reason)
            await historyStore.add(record)
            history = await historyStore.all()
            await LogStore.shared.add(level: .error, category: "execution",
                                      message: "Launch refused for " + request.titleName + ": " + reason)
            throw LaunchError.backendNotReady(request.backendID)
        }

        // 3) The selection is decided once, before anything is spawned, and is
        //    handed to the backend, which may not choose a different one.
        let selection: RuntimeSelection
        do {
            selection = try await resolveSelection(for: request)
        } catch {
            let record = Self.record(for: request, backend: backend, selection: nil,
                                     error: error.localizedDescription)
            await historyStore.add(record)
            history = await historyStore.all()
            await LogStore.shared.add(level: .error, category: "execution",
                                      message: "Launch refused for \(request.titleName): \(error.localizedDescription)")
            throw error
        }

        // 4) Pre-launch history entry (so failures are recorded too).
        var record = Self.record(for: request, backend: backend, selection: selection, error: nil)

        do {
            let game = try await backend.launch(request, selection: selection)
            running.append(game)
            // The history row's identity must be the RunningGame's identity,
            // because the monitor later finishes the record by session ID.
            record.id = game.id
            record.pid = game.pid
            record.runtimeDescription = game.runtimeDescription
            record.launchCondition = game.launchCondition
            record.graphicsStrategyID = game.launchCondition.graphics.id
            record.environmentSummary = game.launchCondition.environment
            record.state = RunningGameState.running.rawValue
            await historyStore.add(record)
            history = await historyStore.all()
            ensureMonitor()
            await LogStore.shared.add(level: .info, category: "execution",
                                      message: "Launched \(request.titleName) via \(game.backendName) — pid \(game.pid)")
            return game
        } catch {
            record.state = RunningGameState.failedToStart.rawValue
            record.errorText = error.localizedDescription
            await historyStore.add(record)
            history = await historyStore.all()
            await LogStore.shared.add(level: .error, category: "execution",
                                      message: "Launch failed for \(request.titleName): \(error.localizedDescription)")
            throw error
        }
    }

    /// One record shape for every outcome: refused, failed, or running. The
    /// launch metadata is copied from the resolved selection exactly once.
    static func record(for request: LaunchRequest,
                       backend: any LaunchBackend,
                       selection: RuntimeSelection?,
                       error: String?) -> LaunchRecord {
        var record = LaunchRecord(
            date: Date(),
            gameName: request.titleName,
            executablePath: request.file.url.path,
            backendID: request.backendID,
            backendName: backend.info.name,
            runtimeDescription: selection.map { sel in sel.architecture.label + " — no managed runtime" }
                ?? "No runtime selected",
            arguments: request.arguments,
            workingDirectory: request.workingDirectory.path,
            pid: 0,
            launchDuration: 0,
            exitCode: nil,
            terminationReason: nil,
            errorText: error,
            state: error == nil ? RunningGameState.launching.rawValue
                                : RunningGameState.failedToStart.rawValue)
        if let selection { LaunchMetadataFactory.apply(selection, to: &record) }
        return record
    }

    // MARK: Stop

    public func stop(_ game: RunningGame) async {
        guard let backend = backend(withID: game.backendID) else { return }
        await backend.stop(game)
        await recordOutcome(for: game)
        await refreshRunning()
    }

    private func recordOutcome(for game: RunningGame) async {
        await historyStore.finish(
            sessionID: game.id,
            exitCode: game.exitCode,
            terminationReason: game.terminationReason,
            state: game.state.rawValue,
            duration: game.runDuration)
        history = await historyStore.all()
    }

    // MARK: Monitoring

    /// Samples all running games every 2 seconds. The loop exists only while
    /// something is running — zero idle cost.
    private func ensureMonitor() {
        guard monitorTask == nil else { return }
        monitorTask = Task { [weak self] in
            while let self, !Task.isCancelled, !self.running.isEmpty {
                await self.sampleAll()
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
            self?.monitorTask = nil
        }
    }

    private func sampleAll() async {
        for game in running {
            // Detect exits (process handles poll directly; bundles via isAlive).
            game.pollExit()
            game.pollStage()
            game.recordBundleExit()
            if game.isAlive, let stats = await monitor.sample(pid: game.pid) {
                game.updateStats(stats)
            }
        }
        await refreshRunning()
    }

    /// Removes finished games from the visible list and persists their outcomes.
    public func refreshRunning() async {
        // Record exit states before removing anything from the list.
        for game in running {
            game.pollExit()
            game.recordBundleExit()
        }
        let finished = running.filter { !$0.isAlive }
        for game in finished {
            game.pollStage()
            await recordOutcome(for: game)
            await monitor.forget(pid: game.pid)
            if let backend = backend(withID: game.backendID) {
                await backend.gameDidEnd(game)
            }
        }
        if !finished.isEmpty {
            let finishedIDs = Set(finished.map(\.id))
            running.removeAll { finishedIDs.contains($0.id) }
            await LogStore.shared.add(
                level: .info,
                category: "execution",
                message: finished.map { "\($0.titleName): \($0.terminationReason ?? "finished")" }.joined(separator: "; "))
        }
    }

    /// Cancels and joins the monitor task. Used by tests and shutdown paths
    /// to guarantee no background task outlives its owner.
    public func shutdownMonitor() async {
        monitorTask?.cancel()
        let task = monitorTask
        monitorTask = nil
        if let task { _ = await task.result }
        for game in running {
            await recordOutcome(for: game)
        }
        running = []
    }

    // MARK: Diagnostics


    public func clearHistory() async {
        await historyStore.clear()
        history = []
    }

    public func exportHistoryText() async -> String {
        await historyStore.exportText()
    }
}