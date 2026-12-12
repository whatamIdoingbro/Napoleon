import Foundation

/// Where a resolved runtime came from. §15.56 removed the ordinary Wine runtime
/// authority, so the only surviving value states that no Napoleon-managed
/// runtime is involved. The enum is kept because plans and diagnostics still
/// report this field, and an explicit "not applicable" beats an omitted one.
public enum RuntimeSelectionSource: String, Sendable, Equatable {
    /// The backend does not use a Napoleon-managed runtime (Xbox GDK / native).
    case notApplicable

    public var label: String {
        switch self {
        case .notApplicable: return "Not applicable"
        }
    }
}

/// What would happen if this entry were launched right now. Built without
/// spawning anything: whether a launch actually happened is answered by
/// `GameLaunchService.launch`, never by this value.
public struct GameLaunchPlan: Sendable, Equatable {
    public let gameID: UUID
    public let displayName: String
    public let executablePath: String
    public let backend: GameBackendChoice
    public let backendAvailability: BackendAvailability
    public let runtimeSource: RuntimeSelectionSource
    /// Why this entry cannot be launched, when it cannot. Nil means every
    /// condition for *preparing* a launch is met — not that a process will
    /// certainly start.
    public let blocker: GameLaunchBlocker?
    /// Everything that was true when the plan was built.
    public let conditions: [String]

    public init(gameID: UUID,
                displayName: String,
                executablePath: String,
                backend: GameBackendChoice,
                backendAvailability: BackendAvailability,
                runtimeSource: RuntimeSelectionSource,
                blocker: GameLaunchBlocker?,
                conditions: [String]) {
        self.gameID = gameID
        self.displayName = displayName
        self.executablePath = executablePath
        self.backend = backend
        self.backendAvailability = backendAvailability
        self.runtimeSource = runtimeSource
        self.blocker = blocker
        self.conditions = conditions
    }

    public var isPreparable: Bool { blocker == nil }

    /// One honest line for a list row.
    public var summary: String {
        if let blocker { return blocker.message }
        return backendAvailability.readiness.label
    }
}

/// The concrete, typed reasons a saved game cannot be launched. Every case
/// names what the user must change; none of them silently substitutes.
public enum GameLaunchBlocker: Sendable, Equatable {
    case entryNotFound(UUID)
    case executableMissing(String)
    /// The drive carrying this game is not reachable. Deliberately distinct
    /// from executableMissing: the profile is intact and nothing is deleted.
    case gameFilesUnavailable(state: GameFilesState, volumeName: String?, path: String)
    case executableNotLaunchable(String)
    case architectureUnsupported(String)
    case backingNotCompatible(String)
    case backendUnavailable(value: BackendAvailability)
    case workingDirectoryMissing(String)
    case invalidConfiguration(String)

    public var message: String {
        switch self {
        case .entryNotFound(let id):
            return "No saved game with ID \(id.uuidString)."
        case .executableMissing(let path):
            return "The executable is gone: \(path). Re-add it, or fix the path in this entry."
        case .gameFilesUnavailable(let state, let volumeName, let path):
            return "Game files unavailable — " + state.detail(volumeName: volumeName, path: path)
        case .executableNotLaunchable(let detail):
            return "The executable cannot be launched: \(detail)"
        case .architectureUnsupported(let detail):
            return detail
        case .backingNotCompatible(let detail):
            return detail
        case .backendUnavailable(let availability):
            return "The \(availability.backendName) backend is \(availability.readiness.label.lowercased()), so nothing was started."
        case .workingDirectoryMissing(let path):
            return "The working directory does not exist: \(path)"
        case .invalidConfiguration(let detail):
            return "The launch configuration is invalid: \(detail)"
        }
    }

    /// True when the only problem is an environment one — a missing backend or
    /// a missing executable — as opposed to a configuration mistake.
    public var isEnvironmental: Bool {
        switch self {
        case .executableMissing, .backendUnavailable, .workingDirectoryMissing,
             .executableNotLaunchable, .architectureUnsupported,
             .backingNotCompatible, .gameFilesUnavailable:
            return true
        case .entryNotFound, .invalidConfiguration:
            return false
        }
    }
}