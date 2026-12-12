import Foundation

extension GameBackendChoice {
    /// The external project this choice depends on today, stated as a fact so
    /// the UI can label it instead of implying Napoleon owns the feature.
    public var legacyDependency: String? {
        switch self {
        case .native:
            // Deliberately nil: Napoleon launches a native application itself.
            return nil
        case .xboxGDK:
            return "VIctory (github.com/halfwave50/VIctory-macOS). The GDK pathway currently spawns VIctory's own patched Wine and victory.exe loader host. Napoleon does not install, modify or rebuild it, and does not yet have its own GDK compatibility layer."
        }
    }

    /// Builds the card the UI and the CLI both render, from the *real*
    /// `BackendInfo` the execution engine exposes. Nothing here is invented:
    /// the readiness word comes from the backend status plus the static facts
    /// about how that backend is implemented.
    public static func availability(_ info: BackendInfo?,
                                     for choice: GameBackendChoice) -> BackendAvailability {
        guard let info else {
            return BackendAvailability(
                backendID: choice.backendID,
                backendName: choice.displayName,
                readiness: .unavailable,
                details: ["The execution engine has not reported this backend yet."],
                legacyDependency: choice.legacyDependency)
        }
        var details: [String] = []
        details.append("Backend implementation: \(info.name) [\(info.id)]")
        if !info.note.isEmpty { details.append(info.note) }

        let readiness: BackendAvailability.Readiness
        switch (choice, info.status) {
        case (.xboxGDK, .ready):
            // Ready only means "VIctory was found and validated". The title
            // still runs inside VIctory's loader, so the honest word is
            // experimental, not available.
            readiness = .experimental
            details.append("Experimental: Napoleon has no independent Xbox GDK implementation yet. This path executes VIctory's loader host, and upstream experience includes known initialization crashes.")
        case (_, .ready):
            readiness = .available
            details.append("Validated: the runtime answered a version query on this Mac.")
        case (_, .disabled):
            readiness = .unavailable
            details.append("This backend is disabled in this build.")
        case (_, .unavailable):
            readiness = .unavailable
        }
        if let legacy = choice.legacyDependency {
            details.append("Legacy dependency: " + legacy)
        }
        return BackendAvailability(
            backendID: choice.backendID,
            backendName: info.name,
            readiness: readiness,
            details: details,
            legacyDependency: choice.legacyDependency)
    }
}
