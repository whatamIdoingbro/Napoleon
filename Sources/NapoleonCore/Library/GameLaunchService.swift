import Foundation

/// One place decides what a saved game would launch. It builds a plan — the
/// executable's real condition, the backend's real availability — and it
/// never spawns a process.
///
/// §15.56 removed the ordinary Wine runtime authority. A plan now depends only
/// on things Napoleon can actually observe: the storage, the executable, the
/// saved configuration and the backend's own availability. No runtime is
/// resolved, substituted or invented for a backend that does not use one.
public struct GameLaunchService: Sendable {
    public let store: GameLibraryStore

    /// How storage is classified. Production reads the real file system;
    /// tests model an absent or remounted drive without one.
    public let paths: GamePathResolver

    public init(store: GameLibraryStore, paths: GamePathResolver = .default) {
        self.store = store
        self.paths = paths
    }

    // MARK: Plan

    /// Builds the plan for one saved entry. `backends` is the live backend
    /// list from the execution engine, so availability is never inferred.
    public func plan(for entry: GameEntry,
                     backends: [BackendInfo]) async -> GameLaunchPlan {
        var conditions: [String] = []

        // 0) The storage itself. An unplugged drive is reported as unavailable
        //    before anything is read, and the profile is never touched.
        let storage = paths.probe(entry.executableURL)
        if storage.state != .available {
            conditions.append("Storage: " + storage.state.label
                + (storage.volumeName.map { " (" + $0 + ")" } ?? ""))
        }

        // 1) The executable as it is now — never as it was when it was saved.
        let url = entry.executableURL
        let exists = storage.state == .available
        let inspection = exists ? ExecutableInspector.inspect(url) : nil
        if let inspection {
            conditions.append("Inspected now: \(inspection.format.label) · \(inspection.architectureLabel) · \(inspection.fileSizeLabel)")
        } else if storage.state.isStorageProblem {
            conditions.append("Executable path: \(entry.executablePath) (\(storage.state.label.lowercased()))")
        } else {
            conditions.append("Executable path: \(entry.executablePath) (not present)")
        }

        // 2) The backend, and what it really is today.
        let info = backends.first { $0.id == entry.backend.backendID }
        let availability = GameBackendChoice.availability(info, for: entry.backend)
        conditions.append("Backend \(availability.backendName): \(availability.readiness.label)")

        func planBlocked(_ blocker: GameLaunchBlocker) -> GameLaunchPlan {
            GameLaunchPlan(gameID: entry.id,
                           displayName: entry.displayName,
                           executablePath: entry.executablePath,
                           backend: entry.backend,
                           backendAvailability: availability,
                           runtimeSource: .notApplicable,
                           blocker: blocker,
                           conditions: conditions)
        }

        guard let inspection else {
            if storage.state.isStorageProblem {
                return planBlocked(.gameFilesUnavailable(state: storage.state,
                                                         volumeName: storage.volumeName,
                                                         path: entry.executablePath))
            }
            return planBlocked(.executableMissing(entry.executablePath))
        }
        if let problem = inspection.launchProblem(for: entry.backend) {
            return planBlocked(.executableNotLaunchable(problem.message))
        }

        if entry.backend == .xboxGDK {
            let evidence = inspection.consoleEvidence
            conditions.append(evidence.isEmpty
                ? "No console/GDK import markers were found in this image. That is evidence, not a classification: the Xbox GDK backend is chosen by you, not by Napoleon."
                : "Console/GDK markers present: \(evidence.joined(separator: ", ")). Evidence only; you chose the backend.")
        }

        // 3) The saved configuration must still be usable.
        let workingDirectory = entry.resolvedWorkingDirectory
        var isDirectory: ObjCBool = false
        let wdExists = FileManager.default.fileExists(atPath: workingDirectory,
                                                    isDirectory: &isDirectory) && isDirectory.boolValue
        conditions.append("Working directory: \(workingDirectory)")
        conditions.append("Launch arguments: " + (entry.launchArguments.isEmpty
            ? "none" : "\(entry.launchArguments.count)"))
        conditions.append("Environment overrides: " + (entry.environmentOverrides.isEmpty
            ? "none" : entry.redactedEnvironment.keys.sorted().joined(separator: ", ")))

        guard availability.isReady else {
            return planBlocked(.backendUnavailable(value: availability))
        }
        guard wdExists else {
            return planBlocked(.workingDirectoryMissing(workingDirectory))
        }

        conditions.append("Runtime selection: not applicable — Napoleon manages no compatibility runtime for this backend.")
        return GameLaunchPlan(gameID: entry.id,
                              displayName: entry.displayName,
                              executablePath: entry.executablePath,
                              backend: entry.backend,
                              backendAvailability: availability,
                              runtimeSource: .notApplicable,
                              blocker: nil,
                              conditions: conditions)
    }
}