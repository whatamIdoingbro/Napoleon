import Foundation

/// The launch backend a *game entry* may choose.
///
/// §15.56 removed ordinary Wine from Napoleon, so this is no longer a list of
/// four routes: a saved entry either belongs to the separate Xbox GDK backend
/// or to native macOS application management. The case that named a Wine
/// runtime is gone rather than left unselectable, so a GDK entry can never
/// quietly become a Wine entry anywhere in the code.
public enum GameBackendChoice: String, Sendable, Equatable, CaseIterable, Codable {
    /// An Xbox GDK console title, handed to the separate Xbox GDK backend.
    /// Napoleon has no independent GDK implementation; see the backend
    /// catalogue for what this actually runs today.
    case xboxGDK
    /// A native macOS application or executable, run directly by the host.
    case native

    /// The `LaunchBackend` id this choice dispatches to. There is exactly one
    /// mapping and it lives here.
    public var backendID: String {
        switch self {
        case .xboxGDK: return XboxGDKBackend.backendID
        case .native: return NativeMacBackend.backendID
        }
    }

    public var displayName: String {
        switch self {
        case .xboxGDK: return "Xbox GDK Title — GDK Backend"
        case .native: return "Native macOS Application"
        }
    }

    public var shortName: String {
        switch self {
        case .xboxGDK: return "Xbox GDK"
        case .native: return "Native"
        }
    }

    public var summary: String {
        switch self {
        case .xboxGDK:
            return "For Xbox Series / Xbox One Game Development Kit titles. These are built against the Xbox console OS, not against Windows: upstream Wine alone does not provide that compatibility, and Napoleon provides no ordinary Wine runtime."
        case .native:
            return "For native macOS applications and executables. Napoleon launches these directly, with no compatibility layer involved."
        }
    }

    /// Whether an explicit compatibility-runtime choice is meaningful here.
    /// Napoleon resolved no ordinary Wine runtime for any entry after §15.56,
    /// so this is uniformly false now; it remains so callers stay honest.
    public var usesWineRuntime: Bool { false }

    /// The execution architecture a launch through this choice records.
    public var architecture: ExecutionArchitecture {
        switch self {
        case .xboxGDK: return .xboxGDK
        case .native: return .native
        }
    }
}