import SwiftUI
import NapoleonCore

/// Central application state. All UI observes this single @MainActor object;
/// heavy work is delegated to core actors and services.
@MainActor
@Observable
public final class AppState {
    // MARK: Published state

    public private(set) var systemInfo: SystemInfo?
    public private(set) var report: ScanReport?
    public private(set) var titles: [GameTitle] = []
    public private(set) var isScanning = false
    public private(set) var backends: [BackendInfo] = []
    public private(set) var recentLogs: [LogEntry] = []
    public var selectedTitleID: String?

    // Execution state (mirrors the ExecutionManager for observation).
    public private(set) var runningGames: [RunningGame] = []
    public private(set) var launchHistory: [LaunchRecord] = []

    // Runtime state (mirrors the RuntimeManager).

    public private(set) var rosettaAvailable = false
    public private(set) var victoryInstallation: VIctoryInstallation?


    /// Last launch attempt message (success or honest failure reason).
    @ObservationIgnored
    public private(set) var lastLaunchMessage: String?

    // MARK: Services

    public let execution = ExecutionManager()
    /// §7: the macOS half of the Xbox pipeline. Observation starts with the app
    /// so a connected pad is owned before any title launch.
    public let controllers = ControllerService()
    private let scanner = GameScanner()
    private let runtime = RuntimeManager.shared
    private let victory = VIctoryRuntimeManager.shared

    // MARK: Settings keys

    public static let gameDirectoryKey = "napoleon.gameDirectory"
    public static let scanOnLaunchKey = "napoleon.scanOnLaunch"
    public static let verboseLoggingKey = "napoleon.verboseLogging"
    public static let accentKey = "napoleon.accent"
    public static let winePathKey = RuntimeManager.winePathKey
    public static let gptkPathKey = RuntimeManager.gptkPathKey
    public static let victoryPathKey = VIctoryRuntimeManager.victoryPathKey

    public static func launchArgumentsKey(for executablePath: String) -> String {
        "napoleon.args." + executablePath
    }

    /// Where game builds live. Defined once in NapoleonCore so the app and the
    /// CLI cannot drift apart; this is a default, never a requirement, because
    /// the stored preference always wins and Settings can point anywhere.
    public static var defaultGameDirectory: URL { GameStorageLocations.defaultGameDirectory }

    public var gameDirectory: URL {
        if let raw = UserDefaults.standard.string(forKey: Self.gameDirectoryKey),
           !raw.isEmpty {
            return URL(filePath: raw, directoryHint: .isDirectory)
        }
        return Self.defaultGameDirectory
    }

    /// Owns the one-time startup work. It is deliberately an unstructured
    /// task: SwiftUI cancels a `.task` when its view is replaced during window
    /// restoration, and a cancelled bootstrap used to leave the app showing an
    /// empty, invalid library forever.
    private var bootstrapTask: Task<Void, Never>?

    public init(gamePaths: GamePathResolver = .default) {
        self.gamePaths = gamePaths
        backends = execution.backendInfos()
        libraryPreferences = GameLibraryPreferences()
    }

    private func bootstrapRuntimes() async {
        await victory.detect()
        controllers.begin()
        // §6A: the execution manager owns the backend catalogue and its own
        // awaitable initialization. Nothing else may refresh or duplicate it.
        await execution.prepare()
        // The app owns launch sessions, so it reconciles interrupted launches
        // here. Readiness itself was already decided by backend detection.
        await execution.reconcileHistory()
        backends = execution.backendInfos()
        // §15.59: reading the property alone left it `false` until a full
        // Wine/GPTK sweep ran, which made the UI report Rosetta as missing.
        rosettaAvailable = await runtime.detectRosetta()
        victoryInstallation = await victory.installation
    }

    // MARK: Lifecycle

    public func bootstrap() async {
        if let bootstrapTask {
            await bootstrapTask.value
            return
        }
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.performBootstrap()
        }
        bootstrapTask = task
        await task.value
    }

    private func performBootstrap() async {
        refreshHardware()
        await refreshLogs()
        await bootstrapRuntimes()
        await refreshGames()
        let scanOnLaunch = UserDefaults.standard.object(forKey: Self.scanOnLaunchKey) as? Bool ?? true
        if scanOnLaunch {
            await rescan()
        } else {
            await LogStore.shared.add(level: .info, category: "scanner",
                                      message: "Launch scan disabled (scanOnLaunch = false)")
        }
        let titles = titles.count
        await LogStore.shared.add(level: .info, category: "app",
                                  message: "Startup complete: \(titles) title(s), game directory \(gameDirectory.path), valid=\(isGameDirectoryValid)")
    }

    // MARK: Hardware (sampled only while a view displays it)

    public func refreshHardware() {
        systemInfo = HardwareService.systemInfo()
    }

    /// Sampling loop for views that show live state (memory + execution).
    /// Cancels when the view disappears — no idle polling.
    public func memorySamplingTask() -> Task<Void, Never> {
        Task { [weak self] in
            while !Task.isCancelled {
                self?.refreshHardware()
                await self?.syncExecution()
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
    }

    // MARK: Scanning

    public func rescan() async {
        guard !isScanning else { return }
        isScanning = true
        defer { isScanning = false }
        report = await scanner.scan(root: gameDirectory)
        titles = report?.titles ?? []
        selectedTitleID = nil
        await refreshLogs()
    }

    public func setGameDirectory(_ url: URL) async {
        let standardized = url.standardizedFileURL
        UserDefaults.standard.set(standardized.path, forKey: Self.gameDirectoryKey)
        await LogStore.shared.add(level: .info, category: "settings",
                                  message: "Game directory set to \(standardized.path)")
        await rescan()
    }

    // MARK: GDK environment (§15.56)

    /// Napoleon no longer manages an ordinary Wine runtime. What remains is
    /// detection: the Xbox GDK backend"'s external VIctory dependency, Rosetta
    /// translation, and the two execution backends actually registered.
    public func refreshRuntimes() async {
        await victory.detect(force: true)
        await execution.refreshBackends()
        backends = execution.backendInfos()
        rosettaAvailable = await runtime.detectRosetta()
        victoryInstallation = await victory.installation
        await refreshLogs()
    }

    public func setVictoryPath(_ path: String?) async {
        await victory.configurePath(path)
        victoryInstallation = await victory.installation
        await execution.refreshBackends()
        backends = execution.backendInfos()
        await refreshLogs()
    }

    /// The live GDK report the `napoleon gdk` CLI prints, built from the same
    /// detection pass, so the app and the CLI can never disagree.
    public func currentGDKReport() async -> XboxGDKReport {
        await victory.detect(force: false)
        victoryInstallation = await victory.installation
        return await XboxGDKReport.collect()
    }

    // MARK: Game library (§15.51)

    /// One shared library service. The CLI constructs the same service from
    /// the same types, so neither path can skip a validation step.
    public let library = GameLibraryService()
    
    public private(set) var games: [GameEntry] = []
    /// Inspections and plans computed for the library list. Keyed by entry ID
    /// so a refresh can be partial.
    public private(set) var gamePlans: [UUID: GameLaunchPlan] = [:]
    public private(set) var gameLibraryError: String?
    /// The newest schema migration this process performed (nil for none).
    public private(set) var gameLibraryMigration: String?

    public func refreshGames() async {
        do {
            games = try await library.games()
            gameLibraryError = nil
            switch await library.store.lastMigration {
            case .unchanged: gameLibraryMigration = nil
            case .upgraded(let from, let to):
                gameLibraryMigration = "Game library upgraded from schema \(from) to \(to)."
            case .unsupportedNewer(let version):
                gameLibraryMigration = "Game library was written by a newer Napoleon (schema \(version))."
            }
        } catch let error as GameLibraryError {
            games = []
            gamePlans = [:]
            gameLibraryError = error.errorDescription
            return
        } catch {
            games = []
            gamePlans = [:]
            gameLibraryError = error.localizedDescription
            return
        }
        var plans: [UUID: GameLaunchPlan] = [:]
        // §6B: plans are built from the execution manager authoritative,
        // refreshed catalogue — never from default backend state.
        await execution.prepare()
        let infos = execution.backendInfos()
        backends = infos
        for entry in games {
            plans[entry.id] = await library.plan(for: entry, backends: infos)
        }
        gamePlans = plans
        await refreshReadiness()
    }

    public func gamePlan(_ id: UUID) -> GameLaunchPlan? { gamePlans[id] }

    /// Surfaces a library failure without pretending the change applied.
    public func reportLibraryError(_ message: String) {
        gameLibraryError = message
    }

    /// Inspects a path chosen in the browser. Read-only: nothing is copied,
    /// moved or executed, and the file is only opened for its header.
    public func inspectExecutable(_ url: URL) -> ExecutableInspection {
        ExecutableInspector.inspect(url)
    }

    /// Adds a game the user chose explicitly. The backend is required: there
    /// is no "best guess" fallback anywhere in this path.
    @discardableResult
    public func addGame(executablePath: String,
                         displayName: String,
                         backend: GameBackendChoice,
                         runtimePreference: String?,
                         workingDirectory: String,
                         launchArguments: [String],
                         environmentOverrides: [String: String],
                         notes: String) async throws -> GameEntry {
        let entry = try await library.add(executablePath: executablePath,
                                          backend: backend,
                                          displayName: displayName,
                                          runtimePreference: runtimePreference,
                                          workingDirectory: workingDirectory,
                                          launchArguments: launchArguments,
                                          environmentOverrides: environmentOverrides,
                                          notes: notes)
        await LogStore.shared.add(level: .info, category: "library",
                                  message: "Added \(entry.displayName) (\(entry.backend.rawValue)) — nothing launched")
        await refreshGames()
        return entry
    }

    @discardableResult
    public func updateGame(_ id: UUID,
                            displayName: String? = nil,
                            backend: GameBackendChoice? = nil,
                            runtimePreference: String?? = nil,
                            workingDirectory: String? = nil,
                            launchArguments: [String]? = nil,
                            environmentOverrides: [String: String]? = nil,
                            notes: String? = nil) async throws -> GameEntry {
        let entry = try await library.configure(id,
                                                displayName: displayName,
                                                backend: backend,
                                                runtimePreference: runtimePreference,
                                                workingDirectory: workingDirectory,
                                                launchArguments: launchArguments,
                                                environmentOverrides: environmentOverrides,
                                                notes: notes)
        await refreshGames()
        return entry
    }

    /// Forgets the entry. The executable and its folder are untouched.
    public func removeGame(_ id: UUID) async throws {
        let removed = try await library.remove(id)
        await LogStore.shared.add(level: .info, category: "library",
                                  message: "Removed \(removed.displayName) from the library (the executable was not touched)")
        await refreshGames()
    }


    /// Launches a saved game. The plan was built by the shared service; this
    /// only records the outcome in the UI and never fabricates success.
    public func launchGame(_ id: UUID) async -> GameLaunchOutcome? {
        do {
            let outcome = try await library.launch.launch(id, execution: execution)
            lastLaunchMessage = await outcome.message
            await refreshGames()
            syncExecutionState()
            await refreshLogs()
            return outcome
        } catch {
            lastLaunchMessage = "Launch failed — \(error.localizedDescription)"
            syncExecutionState()
            await refreshLogs()
            return nil
        }
    }
    // MARK: Library dashboard (§15.52)

    /// Rows with their live plans and readiness reports. Built from one
    /// authority call so the per-game diagnostics cannot disagree with the
    /// global ones.
    public private(set) var gameReadiness: [UUID: LaunchReadinessReport] = [:]
    public private(set) var gameListRows: [GameListRow] = []

    /// Persisted view state, read back from UserDefaults at bootstrap.
    public var libraryPreferences: GameLibraryPreferences {
        didSet { libraryPreferences.write() }
    }

    /// True only while this process has not dismissed onboarding.
    public private(set) var showsOnboarding: Bool = OnboardingFlow.isFirstRun()
    public private(set) var onboardingStep: OnboardingFlow.Step = OnboardingFlow.completedStep()


    /// How game storage is classified. Reads the real file system in the app;
    /// models an absent drive in tests.
    public let gamePaths: GamePathResolver

    public func refreshReadiness() async {
        await execution.prepare()
        let infos = execution.backendInfos()
        backends = infos
        var readiness: [UUID: LaunchReadinessReport] = [:]
        var rows: [GameListRow] = []
        for entry in games {
            let info = infos.first { $0.id == entry.backend.backendID }
            let availability = GameBackendChoice.availability(info, for: entry.backend)
            // One classification per entry, shared by the report, the plan and
            // the list row, so "unavailable" can never show up as "missing".
            let storage = gamePaths.probe(entry.executableURL).state
            let item = LaunchDiagnostics.report(entry: entry,
                                                plan: gamePlans[entry.id],
                                                availability: availability,
                                                paths: gamePaths)
            readiness[entry.id] = item
            rows.append(GameListRow(entry: entry,
                                    plan: gamePlans[entry.id],
                                    readiness: item,
                                    storage: storage))
        }
        gameReadiness = readiness
        gameListRows = rows
    }

    public func readiness(for id: UUID) -> LaunchReadinessReport? { gameReadiness[id] }

    /// The rows the dashboard actually shows, after filter, search and sort.
    public var visibleGameRows: [GameListRow] {
        GameListQuery.apply(gameListRows,
                            filter: libraryPreferences.filter,
                            search: libraryPreferences.search,
                            sort: libraryPreferences.sortOrder)
    }

    /// How many rows each filter would show, so an empty tab can say it is
    /// empty instead of looking broken.
    public func countsByFilter() -> [GameFilter: Int] {
        let now = Date()
        var counts: [GameFilter: Int] = [:]
        for filter in GameFilter.allCases {
            counts[filter] = gameListRows.filter { $0.satisfies(filter, now: now) }.count
        }
        return counts
    }

    public func launchHistoryRows(for entry: GameEntry) -> [LaunchHistoryRow] {
        LaunchHistoryQuery.rows(for: entry, records: launchHistory)
    }

    public func launchHistorySummary(for entry: GameEntry) -> String {
        LaunchHistoryQuery.summary(for: entry, rows: launchHistoryRows(for: entry))
    }

    public func retreatOnboarding() {
        let all = OnboardingFlow.Step.allCases
        let previous = max(0, onboardingStep.index - 1)
        onboardingStep = all[previous]
        OnboardingFlow.record(onboardingStep)
    }

    public func advanceOnboarding() {
        let all = OnboardingFlow.Step.allCases
        let next = min(onboardingStep.index + 1, all.count - 1)
        onboardingStep = all[next]
        OnboardingFlow.record(onboardingStep)
    }

    public func completeOnboarding() {
        OnboardingFlow.markCompleted()
        showsOnboarding = false
        onboardingStep = .welcome
    }

    public func restartOnboarding() {
        OnboardingFlow.reset()
        showsOnboarding = true
        onboardingStep = .welcome
        OnboardingFlow.record(.welcome)
    }

    // MARK: Launching

    /// Launches a title with a chosen backend. Throws honest errors.
    public func launch(_ title: GameTitle, backendID: String? = nil, arguments: [String] = []) async throws {
        // §6C: readiness is awaited before it is read, and the catalogue read
        // here is the same one the execution boundary will use below.
        await execution.prepare()
        let infos = execution.backendInfos()
        backends = infos
        let verdict = title.verdict

        func status(_ id: String) -> BackendStatus? { infos.first { $0.id == id }?.status }

        let chosenID: String
        if let backendID {
            // An explicit selection is honoured or refused. Napoleon never
            // substitutes a different backend for the one the user chose.
            guard status(backendID) == .ready else {
                let stateLabel = infos.first { $0.id == backendID }?.status.label ?? "not initialised"
                let message = "Launch refused — the selected backend is " + stateLabel + "."
                lastLaunchMessage = message
                throw LaunchError.backendNotReady(backendID)
            }
            chosenID = backendID
        } else {
            guard let ready = verdict.candidateBackendIDs.first(where: { status($0) == .ready }) else {
                let message = "Launch refused — no ready backend for this title. Check the Runtime Manager."
                lastLaunchMessage = message
                throw LaunchError.backendNotReady(verdict.candidateBackendIDs.joined(separator: ", "))
            }
            chosenID = ready
        }

        guard let backend = execution.backend(withID: chosenID) else {
            throw LaunchError.noBackend(chosenID)
        }
        guard let exec = CompatibilityService.launchableExecutables(title.executables, backend: backend).first else {
            throw LaunchError.notLaunchable(title.name)
        }

        let storedArgs = arguments.isEmpty ? Self.storedArguments(for: exec.url.path) : arguments
        let request = LaunchRequest(
            titleName: title.name,
            file: exec,
            backendID: chosenID,
            arguments: storedArgs,
            environment: [:],
            workingDirectory: exec.url.deletingLastPathComponent(),
            prefixPath: nil)

        do {
            let game = try await execution.launch(request)
            lastLaunchMessage = "Launched \(title.name) via \(game.backendName) — pid \(game.pid)"
            syncExecutionState()
            await refreshLogs()
        } catch {
            lastLaunchMessage = "Launch failed — \(error.localizedDescription)"
            syncExecutionState()
            await refreshLogs()
            throw error
        }
    }

    public func stop(_ game: RunningGame) async {
        await execution.stop(game)
        lastLaunchMessage = "\(game.titleName): \(game.terminationReason ?? "stop requested")"
        syncExecutionState()
        await refreshLogs()
    }

    private func syncExecutionState() {
        runningGames = execution.running
        launchHistory = execution.history
    }

    /// Pulls the latest execution state (running list + outcomes).
    public func syncExecution() async {
        await execution.refreshRunning()
        syncExecutionState()
    }

    public func clearLaunchHistory() async {
        await execution.clearHistory()
        syncExecutionState()
    }

    public func exportHistoryText() async -> String {
        await execution.exportHistoryText()
    }

    public static func storedArguments(for executablePath: String) -> [String] {
        let key = launchArgumentsKey(for: executablePath)
        let raw = UserDefaults.standard.string(forKey: key) ?? ""
        return raw.isEmpty ? [] : raw.split(separator: " ").map(String.init)
    }

    public static func setStoredArguments(_ args: String, for executablePath: String) {
        UserDefaults.standard.set(args, forKey: launchArgumentsKey(for: executablePath))
    }

    // MARK: Diagnostics

    public func refreshLogs() async {
        recentLogs = await LogStore.shared.recent(120)
    }

    public var isGameDirectoryValid: Bool {
        report?.rootValid ?? false
    }

    /// How the configured game directory's storage looks right now. When this
    /// is a storage problem the empty library means "the drive is not here",
    /// not "there are no games".
    public var gameDirectoryStorage: GameFilesProbe {
        gamePaths.probe(gameDirectory)
    }

    /// True when the configured directory cannot be read because its volume is
    /// missing, moved or denied — as opposed to simply containing no games.
    public var gameDirectoryIsUnavailable: Bool {
        gameDirectoryStorage.state.isStorageProblem
    }

    /// Live launchability check for a title against the current backend set.
    public func isLaunchable(_ title: GameTitle) -> Bool {
        CompatibilityService.isLaunchable(title.verdict, backends: execution.backends)
    }
}