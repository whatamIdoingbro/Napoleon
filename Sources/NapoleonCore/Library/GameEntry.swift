import Foundation

/// One game in Napoleon's own library: a chosen executable plus the exact
/// launch configuration the user saved for it. Everything recorded here is a
/// fact that was true when it was saved; whether the backend or runtime is
/// available *now* is answered by `GameLaunchService`, never by this value.
public struct GameEntry: Codable, Identifiable, Sendable, Equatable {
    /// Stable for the lifetime of the entry. It is never derived from the
    /// executable path, so moving or renaming the binary keeps its identity.
    public var id: UUID
    /// The name the user chose. Never inferred from the executable name.
    public var displayName: String
    /// Absolute path exactly as chosen. Spaces and Unicode are preserved.
    public var executablePath: String
    public var executableFileName: String
    /// PE machine word detected at save time (`0x8664`, `0x014C`, `0xAA64`).
    public var peMachine: UInt16?
    /// What `ExecutableFormat` said at save time.
    public var detectedFormat: String
    public var detectedArchitecture: String
    /// `PE32` / `PE32+` when the optional-header magic is known.
    public var peFormat: String?
    /// Windows guest architectures the executable declared (`x86_64`, `i386`,
    /// `arm64`). Empty for a non-Windows image.
    public var windowsArchs: [String]
    public var backend: GameBackendChoice
    /// A per-title Wine runtime preference (runtime ID or `wine-bin:<path>`).
    /// Only meaningful for `.wine`; resolution refuses it for GDK entries.
    public var runtimePreference: String?
    /// Empty means "the executable's own folder".
    public var workingDirectory: String
    public var launchArguments: [String]
    /// User environment overrides. Read back redacted at every boundary that
    /// can log or display them.
    public var environmentOverrides: [String: String]
    public var notes: String
    /// The last launch attempt this library recorded, if any.
    public var lastLaunch: GameLaunchSummary?
    public var createdAt: Date
    public var modifiedAt: Date

    public init(id: UUID = UUID(),
                displayName: String,
                executablePath: String,
                executableFileName: String,
                peMachine: UInt16?,
                detectedFormat: String,
                detectedArchitecture: String,
                peFormat: String?,
                windowsArchs: [String],
                backend: GameBackendChoice,
                runtimePreference: String? = nil,
                workingDirectory: String = "",
                launchArguments: [String] = [],
                environmentOverrides: [String: String] = [:],
                notes: String = "",
                lastLaunch: GameLaunchSummary? = nil,
                createdAt: Date = Date(),
                modifiedAt: Date = Date()) {
        self.id = id
        self.displayName = displayName
        self.executablePath = executablePath
        self.executableFileName = executableFileName
        self.peMachine = peMachine
        self.detectedFormat = detectedFormat
        self.detectedArchitecture = detectedArchitecture
        self.peFormat = peFormat
        self.windowsArchs = windowsArchs
        self.backend = backend
        self.runtimePreference = runtimePreference
        self.workingDirectory = workingDirectory
        self.launchArguments = launchArguments
        self.environmentOverrides = environmentOverrides
        self.notes = notes
        self.lastLaunch = lastLaunch
        self.createdAt = createdAt
        self.modifiedAt = modifiedAt
    }

    /// A game entry built from a real inspection. It carries no launch claim:
    /// `backend` is whatever the user chose, readiness is resolved later.
    public init(displayName: String,
                inspection: ExecutableInspection,
                backend: GameBackendChoice,
                runtimePreference: String? = nil,
                workingDirectory: String = "",
                launchArguments: [String] = [],
                environmentOverrides: [String: String] = [:],
                notes: String = "") {
        self.init(
            displayName: displayName,
            executablePath: inspection.path,
            executableFileName: inspection.fileName,
            peMachine: inspection.machine,
            detectedFormat: inspection.format.rawValue,
            detectedArchitecture: inspection.architectureLabel,
            peFormat: inspection.peFormat,
            windowsArchs: inspection.windowsArchs,
            backend: backend,
            runtimePreference: backend.usesWineRuntime ? runtimePreference : nil,
            workingDirectory: workingDirectory,
            launchArguments: launchArguments,
            environmentOverrides: environmentOverrides,
            notes: notes)
    }

    public var executableURL: URL { URL(filePath: executablePath) }

    /// The directory a launch really runs in: the saved one when set, else the
    /// executable's own folder. Never `/` and never the home directory.
    public var resolvedWorkingDirectory: String {
        let trimmed = workingDirectory.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return executableURL.deletingLastPathComponent().path
        }
        // A stored `~` path stays readable, but is expanded to a real path so
        // the process working directory is never literally "~".
        return NSString(string: trimmed).expandingTildeInPath
    }

    /// Environment overrides as they may be displayed or logged. Sensitive
    /// names are redacted with the same rule launch records use.
    public var redactedEnvironment: [String: String] {
        environmentOverrides.mapValues { value in "<redacted>" }
            .reduce(into: [String: String]()) { result, pair in
                result[pair.key] = LaunchEnvironmentRecord.isSensitive(pair.key)
                    ? "<redacted>" : "<set, \(pair.value.count) chars>"
            }
    }

    /// The user-facing description of where a launch runs.
    public var workingDirectoryLabel: String {
        workingDirectory.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "Executable folder (default)" : resolvedWorkingDirectory
    }
}

/// What the library remembers about the last launch attempt. Deliberately
/// small: the full record lives in the launch history.
public struct GameLaunchSummary: Codable, Sendable, Equatable {
    public var date: Date
    /// `running`, `exited`, `failed`, `refused` — the state a record ended in.
    public var state: String
    /// Nil when the attempt never produced a process.
    public var pid: Int32?
    public var exitCode: Int32?
    public var runtimeID: String?
    public var runtimeDescription: String
    public var backendID: String
    /// Set when the attempt was refused or failed, because then there is no
    /// launch record to look up — this is the only place the reason survives.
    public var failureReason: String?

    public init(date: Date = Date(), state: String, pid: Int32?, exitCode: Int32?,
                runtimeID: String?, runtimeDescription: String, backendID: String,
                failureReason: String? = nil) {
        self.date = date
        self.state = state
        self.pid = pid
        self.exitCode = exitCode
        self.runtimeID = runtimeID
        self.runtimeDescription = runtimeDescription
        self.backendID = backendID
        self.failureReason = failureReason
    }
}
