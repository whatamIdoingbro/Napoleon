import Foundation

/// Where the library screen keeps its view preferences. Stored through
/// `UserDefaults` under one namespace, read back defensively: an unknown or
/// corrupt value falls back to the documented default rather than failing.
public enum GameLibraryPreferencesKeys {
    public static let sortOrder = "napoleon.gameLibrary.sortOrder"
    public static let filter = "napoleon.gameLibrary.filter"
    public static let search = "napoleon.gameLibrary.search"
    public static let onboardingCompleted = "napoleon.onboarding.completed"
    public static let onboardingStep = "napoleon.onboarding.step"
    public static let onboardingVersion = "napoleon.onboarding.version"
    /// Bumping this re-runs onboarding for everyone once.
    public static let currentOnboardingVersion = 1
}

/// The library's persisted view state.
public struct GameLibraryPreferences: Sendable, Equatable {
    public var sortOrder: GameSortOrder
    public var filter: GameFilter
    public var search: String

    public init(sortOrder: GameSortOrder = .alphabetical,
                filter: GameFilter = .all,
                search: String = "") {
        self.sortOrder = sortOrder
        self.filter = filter
        self.search = search
    }

    public init(defaults: UserDefaults = .standard) {
        sortOrder = defaults.string(forKey: GameLibraryPreferencesKeys.sortOrder)
            .flatMap(GameSortOrder.init(rawValue:)) ?? .alphabetical
        filter = defaults.string(forKey: GameLibraryPreferencesKeys.filter)
            .flatMap(GameFilter.init(rawValue:)) ?? .all
        search = defaults.string(forKey: GameLibraryPreferencesKeys.search) ?? ""
    }

    public func write(to defaults: UserDefaults = .standard) {
        defaults.set(sortOrder.rawValue, forKey: GameLibraryPreferencesKeys.sortOrder)
        defaults.set(filter.rawValue, forKey: GameLibraryPreferencesKeys.filter)
        defaults.set(search, forKey: GameLibraryPreferencesKeys.search)
    }

    public static func clear(in defaults: UserDefaults = .standard) {
        for key in [GameLibraryPreferencesKeys.sortOrder,
                    GameLibraryPreferencesKeys.filter,
                    GameLibraryPreferencesKeys.search] {
            defaults.removeObject(forKey: key)
        }
    }
}

/// First-run onboarding. The four screens and the facts they may rely on live
/// here, so "is this a first run?" is one answerable question rather than a
/// property scattered across views.
public enum OnboardingFlow {
    public enum Step: String, Sendable, CaseIterable, Identifiable {
        case welcome
        case runtime
        case backends
        case addGame
        case completion

        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .welcome: return "Welcome to Napoleon"
            case .runtime: return "Runtime setup"
            case .backends: return "Which backend for which game"
            case .addGame: return "Add your first game"
            case .completion: return "You are set up"
            }
        }

        /// Zero-based position, for "Step 2 of 5".
        public var index: Int { Step.allCases.firstIndex(of: self) ?? 0 }
    }

    /// True only when the completed flag is set for the current version. A
    /// returning user with no stored flag is asked once more — never twice
    /// without a dismissal.
    public static func isFirstRun(defaults: UserDefaults = .standard) -> Bool {
        let version = defaults.object(forKey: GameLibraryPreferencesKeys.onboardingVersion) as? Int ?? 0
        let completed = defaults.bool(forKey: GameLibraryPreferencesKeys.onboardingCompleted)
        return !(completed && version >= GameLibraryPreferencesKeys.currentOnboardingVersion)
    }

    public static func completedStep(defaults: UserDefaults = .standard) -> Step {
        guard let raw = defaults.string(forKey: GameLibraryPreferencesKeys.onboardingStep),
              let step = Step(rawValue: raw) else { return .welcome }
        return step
    }

    public static func record(_ step: Step, defaults: UserDefaults = .standard) {
        defaults.set(step.rawValue, forKey: GameLibraryPreferencesKeys.onboardingStep)
    }

    public static func markCompleted(defaults: UserDefaults = .standard) {
        defaults.set(true, forKey: GameLibraryPreferencesKeys.onboardingCompleted)
        defaults.set(GameLibraryPreferencesKeys.currentOnboardingVersion,
                     forKey: GameLibraryPreferencesKeys.onboardingVersion)
        defaults.removeObject(forKey: GameLibraryPreferencesKeys.onboardingStep)
    }

    /// Re-arms onboarding without touching anything else. Used by the
    /// "Show onboarding again" control so dismissal is always reversible.
    public static func reset(defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: GameLibraryPreferencesKeys.onboardingCompleted)
        defaults.set(0, forKey: GameLibraryPreferencesKeys.onboardingVersion)
        defaults.removeObject(forKey: GameLibraryPreferencesKeys.onboardingStep)
    }

    /// What the runtime screen may claim: real booleans, no encouragement.
    public struct RuntimeFacts: Sendable, Equatable {
        public let hasAnyRuntime: Bool
        public let hasSelection: Bool
        public let runtimesDirExists: Bool

        public init(hasAnyRuntime: Bool, hasSelection: Bool, runtimesDirExists: Bool) {
            self.hasAnyRuntime = hasAnyRuntime
            self.hasSelection = hasSelection
            self.runtimesDirExists = runtimesDirExists
        }

        public var summary: String {
            if hasSelection && hasAnyRuntime { return "A runtime is installed and one is selected." }
            if hasAnyRuntime { return "At least one runtime is installed; none is selected yet." }
            return "No managed runtime is installed yet. Napoleon will not install one for you."
        }
    }
}
