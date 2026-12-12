import Foundation

/// One explicit runtime selection: what `ExecutionManager` resolves *once* and
/// what a backend must honour instead of searching the filesystem itself.
///
/// §15.56 removed ordinary Wine and the runtime authority that resolved it. What
/// survives is the part that was doing real work: the architecture a launch was
/// authorised for, so a backend can refuse a selection that is not its own.
/// There is no Wine binary path, no store ID and no substitution chain.
public struct RuntimeSelection: Sendable, Equatable {
    public let architecture: ExecutionArchitecture
    public let origin: RuntimeOrigin

    public init(architecture: ExecutionArchitecture,
                origin: RuntimeOrigin = .notApplicable) {
        self.architecture = architecture
        self.origin = origin
    }

    public static func native() -> RuntimeSelection {
        RuntimeSelection(architecture: .native)
    }

    public static func xboxGDK() -> RuntimeSelection {
        RuntimeSelection(architecture: .xboxGDK)
    }

    public static func gamesPortingTranslation() -> RuntimeSelection {
        RuntimeSelection(architecture: .graphicsTranslation, origin: .gamePortingToolkit)
    }
}