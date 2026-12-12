import Foundation

/// One independent check in a launch-readiness report.
///
/// A check states what it looked at and what it found. It never turns "I could
/// not tell" into "fine": `unknown` and `notApplicable` are first-class, and a
/// caller that wants an overall verdict has to decide what each status means.
public struct ReadinessCheck: Identifiable, Sendable, Equatable {
    public enum Status: String, Sendable, CaseIterable {
        case passed
        case warning
        case failed
        case unknown
        case notApplicable

        public var label: String {
            switch self {
            case .passed: return "Passed"
            case .warning: return "Warning"
            case .failed: return "Failed"
            case .unknown: return "Unknown"
            case .notApplicable: return "Not applicable"
            }
        }

        /// Only a definite failure blocks. Warnings and unknowns are shown,
        /// not hidden, but they do not pretend to be a veto.
        public var isBlocking: Bool { self == .failed }

        /// Sort weight so the most serious check reads first.
        public var severity: Int {
            switch self {
            case .failed: return 0
            case .warning: return 1
            case .unknown: return 2
            case .passed: return 3
            case .notApplicable: return 4
            }
        }
    }

    public enum Scope: String, Sendable, CaseIterable {
        /// The executable file itself.
        case executable
        /// The backend that would run it.
        case backend
        /// The Wine runtime that backend would use.
        case runtime
        /// The saved per-title configuration.
        case configuration

        public var label: String {
            switch self {
            case .executable: return "Executable"
            case .backend: return "Backend"
            case .runtime: return "Runtime"
            case .configuration: return "Configuration"
            }
        }
    }

    public let id: String
    public let scope: Scope
    public let title: String
    public let status: Status
    public let detail: String

    public init(id: String, scope: Scope, title: String, status: Status, detail: String) {
        self.id = id
        self.scope = scope
        self.title = title
        self.status = status
        self.detail = detail
    }
}

/// The result of independently checking one saved game.
public struct LaunchReadinessReport: Sendable, Equatable {
    public let gameID: UUID
    public let displayName: String
    public let backend: GameBackendChoice
    public let checks: [ReadinessCheck]
    /// The plan the checks were derived from, when one could be built.
    public let plan: GameLaunchPlan?

    public init(gameID: UUID,
                displayName: String,
                backend: GameBackendChoice,
                checks: [ReadinessCheck],
                plan: GameLaunchPlan?) {
        self.gameID = gameID
        self.displayName = displayName
        self.backend = backend
        self.checks = checks
        self.plan = plan
    }

    public func check(_ id: String) -> ReadinessCheck? { checks.first { $0.id == id } }

    public var blocking: [ReadinessCheck] { checks.filter { $0.status.isBlocking } }

    /// Ready only when every applicable check passed and none failed. A single
    /// unknown keeps this false, because "could not verify" is not "ready".
    public var isReady: Bool {
        !checks.isEmpty && checks.allSatisfy { $0.status == .passed || $0.status == .notApplicable }
    }

    public var headline: String {
        if let first = blocking.first { return "Cannot launch: " + first.title.lowercased() + "." }
        if checks.contains(where: { $0.status == .unknown }) {
            return "Not verified — at least one check could not be answered here."
        }
        if checks.contains(where: { $0.status == .warning }) {
            return "Ready, with warnings."
        }
        return isReady ? "Ready to launch." : "Not ready."
    }
}
