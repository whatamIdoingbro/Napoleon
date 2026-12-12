import Foundation

/// One availability fact about a backend, as it can honestly be stated right
/// now. These are separate words on purpose: a backend can be installed and
/// still not validated, and a backend can be implemented but experimental.
public struct BackendAvailability: Sendable, Equatable {
    public enum Readiness: String, Sendable, Equatable {
        /// Detected on disk, validated, and able to start a process today.
        case available
        /// A component exists but has not been validated.
        case installed
        /// Every component present and verified.
        case validated
        /// Works, but its behaviour is not yet dependable.
        case experimental
        /// Nothing found, or nothing runnable.
        case unavailable
        /// Cannot be used without an external project that Napoleon does not
        /// install, maintain or claim ownership of.
        case legacyDependent

        public var label: String {
            switch self {
            case .available: return "Available"
            case .installed: return "Installed"
            case .validated: return "Validated"
            case .experimental: return "Experimental"
            case .unavailable: return "Unavailable"
            case .legacyDependent: return "Legacy-dependent"
            }
        }

        /// Whether a launch attempt may be made at all.
        ///
        /// §15.59: an experimental backend is launchable *when the user chose
        /// it and the backend validated itself*, because that is exactly what
        /// the Xbox GDK path is. The word stays "experimental" and the plan,
        /// the report and the UI all keep saying so; what changed is that the
        /// honesty label no longer doubles as a launch veto.
        public var permitsLaunch: Bool { self == .available || self == .experimental }
    }

    public let backendID: String
    public let backendName: String
    public let readiness: Readiness
    /// Facts that produced `readiness` — always non-empty.
    public let details: [String]
    /// Nil when this backend owes nothing to an external project.
    public let legacyDependency: String?

    public init(backendID: String, backendName: String, readiness: Readiness,
                details: [String], legacyDependency: String?) {
        self.backendID = backendID
        self.backendName = backendName
        self.readiness = readiness
        self.details = details
        self.legacyDependency = legacyDependency
    }

    public var isReady: Bool { readiness.permitsLaunch }
}
