import Foundation

/// Builds a readiness report from facts that already exist: the entry as stored,
/// a fresh inspection of the file, the backend's real availability, and the
/// launch plan. Nothing here invents a fact, and nothing here launches.
///
/// The checks are deliberately independent. An Xbox GDK title is never called
/// ready because its `.exe` parses: its readiness belongs to VIctory's stack.
/// §15.56 removed the ordinary Wine path, so no readiness here depends on a
/// Napoleon-managed runtime.
public enum LaunchDiagnostics {

    // MARK: Xbox GDK

    /// A GDK report says nothing about the executable being compatible. It
    /// reports the backend's implementation status, its VIctory dependency, and
    /// exactly which pieces VIctory is missing here.
    public static func xboxGDK(entry: GameEntry,
                               plan: GameLaunchPlan?,
                               inspection: ExecutableInspection?,
                               availability: BackendAvailability,
                               paths: GamePathResolver = .default) -> LaunchReadinessReport {
        var checks: [ReadinessCheck] = []

        let storage = paths.probe(URL(fileURLWithPath: entry.executablePath))
        checks.append(Self.storageCheck(storage, paths: paths))
        let exists = storage.state == .available
        checks.append(ReadinessCheck(id: "executable-exists",
                                     scope: .executable,
                                     title: "Executable is present",
                                     status: exists ? .passed : (storage.state.isStorageProblem ? .unknown : .failed),
                                     detail: exists
                                         ? entry.executablePath
                                         : storage.state.detail(volumeName: storage.volumeName,
                                                                path: entry.executablePath)))

        if let inspection, inspection.problem == nil {
            checks.append(ReadinessCheck(id: "pe-valid",
                                         scope: .executable,
                                         title: "Windows PE image (evidence only)",
                                         status: .passed,
                                         detail: inspection.format.label + " · " + inspection.fileSizeLabel
                                             + ". A valid header does not make a GDK title ready."))
        } else {
            checks.append(ReadinessCheck(id: "pe-valid",
                                         scope: .executable,
                                         title: "Windows PE image (evidence only)",
                                         status: exists ? .failed : .unknown,
                                         detail: inspection?.problem?.message ?? "The file could not be read."))
        }

        checks.append(ReadinessCheck(id: "backend-implementation",
                                     scope: .backend,
                                     title: "Xbox GDK backend implementation status",
                                     status: .warning,
                                     detail: availability.readiness.label + " — experimental in Napoleon; the compatibility work is VIctory's."))

        checks.append(ReadinessCheck(id: "victory-dependency",
                                     scope: .backend,
                                     title: "External VIctory dependency",
                                     status: availability.legacyDependency == nil ? .unknown : .warning,
                                     detail: availability.legacyDependency ?? "The availability report did not name the dependency."))

        let missing = availability.readiness == .available
            ? "Nothing is missing."
            : (availability.details.last ?? "VIctory's stack is not complete on this machine.")
        checks.append(ReadinessCheck(id: "missing-services",
                                     scope: .runtime,
                                     title: "Required services are present",
                                     status: availability.isReady ? .passed : .failed,
                                     detail: missing))

        checks.append(ReadinessCheck(id: "runtime",
                                     scope: .runtime,
                                     title: "Wine runtime",
                                     status: .notApplicable,
                                     detail: "Not applicable — a GDK launch never uses a Napoleon Wine runtime."))

        if let blocker = plan?.blocker {
            checks.append(ReadinessCheck(id: "preparation",
                                         scope: .configuration,
                                         title: "Launch could be prepared",
                                         status: .failed,
                                         detail: blocker.message))
        } else {
            checks.append(ReadinessCheck(id: "preparation",
                                         scope: .configuration,
                                         title: "Launch could be prepared",
                                         status: plan == nil ? .unknown : .passed,
                                         detail: plan == nil ? "No plan was built."
                                             : "A request could be built; nothing has been launched."))
        }

        return LaunchReadinessReport(gameID: entry.id,
                                     displayName: entry.displayName,
                                     backend: .xboxGDK,
                                     checks: checks,
                                     plan: plan)
    }

    // MARK: Native macOS

    /// A native report states only what can be observed: the file is there, it
    /// is a Mach-O image this Mac can execute, and the backend says it is ready.
    public static func native(entry: GameEntry,
                              plan: GameLaunchPlan?,
                              inspection: ExecutableInspection?,
                              availability: BackendAvailability,
                              paths: GamePathResolver = .default) -> LaunchReadinessReport {
        var checks: [ReadinessCheck] = []

        let storage = paths.probe(URL(fileURLWithPath: entry.executablePath))
        checks.append(Self.storageCheck(storage, paths: paths))
        let exists = storage.state == .available
        checks.append(ReadinessCheck(id: "executable-exists",
                                     scope: .executable,
                                     title: "Executable is present",
                                     status: exists ? .passed : (storage.state.isStorageProblem ? .unknown : .failed),
                                     detail: exists
                                         ? entry.executablePath
                                         : storage.state.detail(volumeName: storage.volumeName,
                                                                path: entry.executablePath)))

        if let inspection, inspection.launchProblem(for: .native) == nil {
            checks.append(ReadinessCheck(id: "macho-valid",
                                         scope: .executable,
                                         title: "Mach-O image",
                                         status: .passed,
                                         detail: inspection.format.label + " · " + inspection.architectureLabel
                                             + " · " + inspection.fileSizeLabel))
        } else {
            checks.append(ReadinessCheck(id: "macho-valid",
                                         scope: .executable,
                                         title: "Mach-O image",
                                         status: exists ? .failed : .unknown,
                                         detail: inspection?.problem?.message ?? "The file could not be read."))
        }

        checks.append(ReadinessCheck(id: "backend-ready",
                                     scope: .backend,
                                     title: "Native backend",
                                     status: availability.isReady ? .passed : .failed,
                                     detail: availability.readiness.label
                                         + (availability.details.isEmpty ? "" : " — " + availability.details.joined(separator: " "))))

        if let blocker = plan?.blocker {
            checks.append(ReadinessCheck(id: "preparation",
                                         scope: .configuration,
                                         title: "Launch could be prepared",
                                         status: .failed,
                                         detail: blocker.message))
        } else {
            checks.append(ReadinessCheck(id: "preparation",
                                         scope: .configuration,
                                         title: "Launch could be prepared",
                                         status: plan == nil ? .unknown : .passed,
                                         detail: plan == nil ? "No plan was built."
                                             : "A request could be built; nothing has been launched."))
        }

        return LaunchReadinessReport(gameID: entry.id,
                                     displayName: entry.displayName,
                                     backend: .native,
                                     checks: checks,
                                     plan: plan)
    }

    // MARK: Dispatch

    /// Builds the report for one entry from live facts.
    public static func report(entry: GameEntry,
                              plan: GameLaunchPlan?,
                              availability: BackendAvailability,
                              paths: GamePathResolver = .default) -> LaunchReadinessReport {
        let inspection = ExecutableInspector.inspect(entry.executableURL)
        // "Usable" depends on the backend: a Mach-O image is not a Windows
        // image, but it is exactly what native execution runs.
        let usable = inspection.launchProblem(for: entry.backend) == nil ? inspection : nil
        switch entry.backend {
        case .xboxGDK:
            return xboxGDK(entry: entry, plan: plan, inspection: usable,
                           availability: availability, paths: paths)
        case .native:
            return native(entry: entry, plan: plan, inspection: usable,
                          availability: availability, paths: paths)
        }
    }

    // MARK: Storage

    /// One check that answers "is the drive carrying this game reachable?".
    /// It reports Passed for internal storage, Not applicable for a mounted
    /// internal disk, and Warning with the drive's own words otherwise. A
    /// disconnected volume is a Warning, never a Failed "deleted" game.
    static func storageCheck(_ probe: GameFilesProbe, paths: GamePathResolver) -> ReadinessCheck {
        let detail: String
        switch probe.state {
        case .available:
            detail = probe.isExternalVolume
                ? "External volume " + (probe.volumeName ?? probe.mountPoint ?? "?") + " is mounted."
                : "Internal storage."
        case .volumeUnmounted:
            detail = probe.state.detail(volumeName: probe.volumeName, path: probe.path)
                + (remountHint(for: probe.path, paths: paths) ?? "")
        default:
            detail = probe.state.detail(volumeName: probe.volumeName, path: probe.path)
        }
        return ReadinessCheck(id: "storage",
                              scope: .executable,
                              title: "Game files are reachable",
                              status: probe.state == .available ? .passed : .warning,
                              detail: detail)
    }

    /// A read-only hint: where the drive currently seems to be, if it is
    /// mounted at all. Never an automatic rewrite of the stored path.
    public static func remountHint(for path: String, paths: GamePathResolver = .default) -> String? {
        guard let candidate = paths.relocatedCandidate(for: path) else { return nil }
        return " A volume that may be it is mounted at " + candidate
            + "; update the entry's path if that drive was renamed."
    }
}
