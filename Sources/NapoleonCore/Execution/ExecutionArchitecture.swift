import Foundation

/// The execution architecture a launch record describes.
///
/// §15.56 removed the ordinary Wine route, so the surviving cases are the ones
/// Napoleon can still actually take. Records written by older versions may
/// name a removed case; `LaunchRecord.architecture` is optional precisely so
/// such a record decodes as "not one of ours" instead of crashing.
public enum ExecutionArchitecture: String, Codable, Sendable, CaseIterable {
    /// Native macOS Mach-O executed directly by the host.
    case native
    /// A Windows PE executed through a graphics-translation stack.
    case graphicsTranslation
    /// An Xbox GDK console title executed through VIctory.
    case xboxGDK

    public var label: String {
        switch self {
        case .native: return "Native macOS"
        case .graphicsTranslation: return "Graphics translation"
        case .xboxGDK: return "Xbox GDK (VIctory)"
        }
    }
}

/// Where a launch's compatibility runtime came from. After §15.56 Napoleon
/// publishes no runtime of its own, so no surviving case means "Napoleon
/// installed this". The enum stays because records and plans report it, and an
/// explicit value is clearer than an absent field.
public enum RuntimeOrigin: String, Codable, Sendable, CaseIterable {
    /// A Wine installation discovered on the machine but not managed by Napoleon.
    case discoveredInstallation
    /// Game Porting Toolkit installation detected on this machine.
    case gamePortingToolkit
    /// Nothing: the request needs no compatibility runtime.
    case notApplicable

    public var label: String {
        switch self {
        case .discoveredInstallation: return "Detected installation"
        case .gamePortingToolkit: return "Game Porting Toolkit"
        case .notApplicable: return "Not required"
        }
    }
}

/// How a runtime reaches this Mac's CPU. Only meaningful for x86-64 images on
/// Apple Silicon, and only as a *record* — Napoleon translates nothing itself.
public enum RuntimeCPUTranslation: String, Codable, Sendable, CaseIterable {
    case rosetta2
    case none

    public var label: String {
        switch self {
        case .rosetta2: return "Rosetta 2"
        case .none: return "None"
        }
    }
}