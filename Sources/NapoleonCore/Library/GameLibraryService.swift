import Foundation

/// The only entry point to Napoleon's game library. The SwiftUI screens and
/// the `napoleon game` CLI both call these methods, so neither can bypass a
/// validation step the other performs: inspection happens once, here, and the
/// launch plan is built by one service.
public struct GameLibraryService: Sendable {
    public let store: GameLibraryStore
    public let launch: GameLaunchService

    public init(store: GameLibraryStore = GameLibraryStore(),
                launch: GameLaunchService? = nil) {
        self.store = store
        self.launch = launch ?? GameLaunchService(store: store)
    }

    /// Names the real cause. A drive that is simply not connected must never be
    /// reported as a file that was moved or deleted.
    static func explain(_ problem: ExecutableInspectionProblem,
                         path: String,
                         paths: GamePathResolver) -> String {
        let storage = paths.probe(URL(fileURLWithPath: path))
        guard storage.state.isStorageProblem else { return problem.message }
        return problem.message + " " + storage.state.detail(volumeName: storage.volumeName, path: path)
    }

    // MARK: Reading

    public func games() async throws -> [GameEntry] {
        try await store.all()
    }

    public func game(_ id: UUID) async throws -> GameEntry {
        guard let entry = try await store.entry(id) else {
            throw GameLibraryError.entryNotFound(id.uuidString)
        }
        return entry
    }

    /// Looks an entry up by full ID as printed by `napoleon game list`.
    public func game(idString: String) async throws -> GameEntry {
        guard let id = UUID(uuidString: idString) else {
            throw GameLibraryError.entryNotFound(idString)
        }
        return try await game(id)
    }

    // MARK: Inspecting a candidate

    /// Inspects a path exactly as chosen by the picker. Returns the facts, and
    /// nothing else: whether it is a "game" is the user's decision.
    public nonisolated func inspect(_ path: String) -> ExecutableInspection {
        ExecutableInspector.inspect(URL(filePath: path))
    }

    // MARK: Writing

    /// Adds a game from a path and an explicit backend. The inspection is
    /// repeated here (never trusted from the caller) so an entry can only be
    /// saved for a file that is readable right now.
    @discardableResult
    public func add(executablePath: String,
                    backend: GameBackendChoice,
                    displayName: String? = nil,
                    runtimePreference: String? = nil,
                    workingDirectory: String = "",
                    launchArguments: [String] = [],
                    environmentOverrides: [String: String] = [:],
                    notes: String = "") async throws -> GameEntry {
        let inspection = inspect(executablePath)
        if let problem = inspection.launchProblem(for: backend) {
            throw GameLibraryError.invalidExecutable(
                Self.explain(problem, path: executablePath, paths: launch.paths)
                + (problem == .notAWindowsExecutable && backend == .xboxGDK
                   ? " The Xbox GDK backend only accepts Windows PE images." : ""))
        }
        let name = Self.displayName(displayName, inspection: inspection)
        var entry = GameEntry(displayName: name,
                              inspection: inspection,
                              backend: backend,
                              runtimePreference: backend.usesWineRuntime ? runtimePreference : nil,
                              workingDirectory: workingDirectory,
                              launchArguments: launchArguments,
                              environmentOverrides: environmentOverrides,
                              notes: notes)
        try Self.validate(entry)
        entry = try await store.add(entry)
        return entry
    }

    /// Edits one entry. Only the fields passed are changed; everything else is
    /// carried over exactly as it was stored.
    @discardableResult
    public func configure(_ id: UUID,
                          displayName: String? = nil,
                          backend: GameBackendChoice? = nil,
                          runtimePreference: String?? = nil,
                          workingDirectory: String? = nil,
                          launchArguments: [String]? = nil,
                          environmentOverrides: [String: String]? = nil,
                          notes: String? = nil) async throws -> GameEntry {
        try await store.update(id) { entry in
            var copy = entry
            if let displayName {
                let trimmed = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
                copy.displayName = trimmed
            }
            if let backend {
                copy.backend = backend
                if !backend.usesWineRuntime { copy.runtimePreference = nil }
            }
            if let runtimePreference { copy.runtimePreference = runtimePreference }
            if let workingDirectory { copy.workingDirectory = workingDirectory }
            if let launchArguments { copy.launchArguments = launchArguments }
            if let environmentOverrides { copy.environmentOverrides = environmentOverrides }
            if let notes { copy.notes = notes }
            try GameLibraryService.validate(copy)
            return copy
        }
    }

    /// Registers a game whose files are not readable *right now* — typically
    /// because its external volume is disconnected. This is the only sanctioned
    /// way to store an entry without a live inspection, and it is deliberately
    /// narrow: it may only be used when the path's storage is unavailable for a
    /// reason that is not "there is no such file" (see
    /// `GameFilesState.isStorageProblem`). PE facts are recorded as unknown
    /// rather than guessed, and a later `revalidate` fills them in.
    @discardableResult
    public func register(executablePath: String,
                         backend: GameBackendChoice,
                         displayName: String,
                         workingDirectory: String = "",
                         launchArguments: [String] = [],
                         environmentOverrides: [String: String] = [:],
                         notes: String = "") async throws -> GameEntry {
        guard executablePath.hasPrefix("/") else {
            throw GameLibraryError.invalidExecutable("the path is not absolute: " + executablePath)
        }
        let storage = launch.paths.probe(URL(fileURLWithPath: executablePath))
        guard storage.state.isStorageProblem else {
            // The storage is there, so the ordinary rule applies: only a file
            // that exists and inspects cleanly may be added.
            throw GameLibraryError.invalidExecutable(
                "This path's storage is available, so add it normally instead — "
                + storage.state.label + ".")
        }
        let url = URL(filePath: executablePath)
        // Unknown stays unknown: nothing here pretends to have inspected a
        // file it could not read.
        var entry = GameEntry(id: UUID(),
                              displayName: displayName,
                              executablePath: executablePath,
                              executableFileName: url.lastPathComponent,
                              peMachine: nil,
                              detectedFormat: "unknown",
                              detectedArchitecture: "Unknown",
                              peFormat: nil,
                              windowsArchs: [],
                              backend: backend,
                              runtimePreference: nil,
                              workingDirectory: workingDirectory,
                              launchArguments: launchArguments,
                              environmentOverrides: environmentOverrides,
                              notes: notes)
        try Self.validate(entry)
        entry = try await store.add(entry)
        return entry
    }

    /// Re-inspects the executable and refreshes the recorded PE facts. Fails
    /// (leaving the entry untouched) when the file is gone.
    public func revalidate(_ id: UUID) async throws -> GameEntry {
        let current = try await game(id)
        let inspection = inspect(current.executablePath)
        if let problem = inspection.problem {
            throw GameLibraryError.invalidExecutable(problem.message)
        }
        return try await store.update(id) { entry in
            var copy = entry
            copy.executableFileName = inspection.fileName
            copy.peMachine = inspection.machine
            copy.detectedFormat = inspection.format.rawValue
            copy.detectedArchitecture = inspection.architectureLabel
            copy.peFormat = inspection.peFormat
            copy.windowsArchs = inspection.windowsArchs
            return copy
        }
    }

    /// Forgets the entry. The executable and its folder are never touched.
    public func remove(_ id: UUID) async throws -> GameEntry {
        try await store.remove(id)
    }

    // MARK: Planning

    public func plan(for entry: GameEntry, backends: [BackendInfo]) async -> GameLaunchPlan {
        await launch.plan(for: entry, backends: backends)
    }

    // MARK: Validation

    /// The rules an entry must satisfy to be saved. Kept in one place so the
    /// UI, the CLI and the store cannot disagree.
    static func validate(_ entry: GameEntry) throws {
        let name = entry.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            throw GameLibraryError.invalidDisplayName("it is empty")
        }
        guard name.count <= 120 else {
            throw GameLibraryError.invalidDisplayName("it is longer than 120 characters")
        }
        guard entry.executablePath.hasPrefix("/") else {
            throw GameLibraryError.invalidExecutable("the path is not absolute: " + entry.executablePath)
        }
        for (key, _) in entry.environmentOverrides {
            if key.isEmpty { throw GameLibraryError.invalidArgument("an environment name is empty") }
            if key.contains("=") { throw GameLibraryError.invalidArgument("the environment name " + key + " contains an equals sign") }
        }
    }

    /// Derived from the file the user chose when no name was typed. Never
    /// claims the file is a game.
    static func displayName(_ proposed: String?, inspection: ExecutableInspection) -> String {
        if let proposed, !proposed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return proposed.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let base = (inspection.fileName as NSString).deletingPathExtension
        let trimmed = base.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? inspection.fileName : trimmed
    }
}
