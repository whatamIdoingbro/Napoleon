import Foundation

/// Where a game's files live right now: on an internal disk, on an external
/// volume that is mounted, or on a volume that is currently not attached.
///
/// This exists because a saved game must survive its drive. Unplugging Geonix
/// is not the same event as deleting a game, and Napoleon must never conflate
/// them: the entry stays, the diagnostics say why nothing can be read, and the
/// profile is untouched. Nothing here writes, deletes or moves anything.
public enum GameFilesState: String, Codable, Sendable, Equatable, CaseIterable {
    /// Every component of the path is reachable and the file is readable.
    case available
    /// The path sits on a volume that is not mounted right now. The game is
    /// not gone; the drive is.
    case volumeUnmounted
    /// The path exists but macOS refused access (e.g. the app lost its
    /// Files & Folders grant, or the volume is read-only protected).
    case permissionDenied
    /// The volume is mounted but this specific file is not there.
    case missing
    /// The volume is mounted elsewhere than where this path expects it.
    case volumeMoved

    /// True only when the files can actually be read now.
    public var isReadable: Bool { self == .available }

    /// True when the game itself is not the problem: a drive is. These states
    /// must never be rendered as "deleted".
    public var isStorageProblem: Bool {
        switch self {
        case .available, .missing: return false
        case .volumeUnmounted, .permissionDenied, .volumeMoved: return true
        }
    }

    public var label: String {
        switch self {
        case .available: return "Available"
        case .volumeUnmounted: return "Game files unavailable"
        case .permissionDenied: return "Permission denied"
        case .missing: return "Missing"
        case .volumeMoved: return "Volume mounted elsewhere"
        }
    }

    /// The sentence a UI shows. It names the drive, not the game, whenever the
    /// drive is what is missing.
    public func detail(volumeName: String?, path: String) -> String {
        let drive = volumeName.map { "\u{201C}" + $0 + "\u{201D}" } ?? "The volume"
        switch self {
        case .available:
            return path
        case .volumeUnmounted:
            return drive + " is not connected. The game is still in your library; reconnect the drive and refresh."
        case .permissionDenied:
            return "macOS refused access to " + path + ". Grant Napoleon access in Privacy & Security → Files and Folders."
        case .missing:
            return "Nothing is at " + path + " although its volume is mounted."
        case .volumeMoved:
            return drive + " is mounted at a different path than " + path + "."
        }
    }
}

/// A read-only description of one path: its volume, its state, and whether the
/// volume is an external/removable one. Built only from file-system metadata.
public struct GameFilesProbe: Sendable, Equatable {
    public let path: String
    /// The mount point's volume name, when the path's volume can be identified.
    public let volumeName: String?
    /// The volume's mount point, e.g. /Volumes/Geonix. Nil when unknown.
    public let mountPoint: String?
    /// True when the path lives under /Volumes or the volume reports itself as
    /// external/removable/ejectable.
    public let isExternalVolume: Bool
    public let state: GameFilesState

    public init(path: String,
                volumeName: String?,
                mountPoint: String?,
                isExternalVolume: Bool,
                state: GameFilesState) {
        self.path = path
        self.volumeName = volumeName
        self.mountPoint = mountPoint
        self.isExternalVolume = isExternalVolume
        self.state = state
    }
}

/// Classifies game paths without ever writing to them. The probe is injectable
/// so tests can model an absent drive, a remount at a new path, or a denied
/// read without a real external disk.
public struct GamePathResolver: Sendable {
    public struct Overrides: Sendable {
        /// Returns the classification for a path. Nil means "use the real one".
        public var classify: (@Sendable (URL) -> GameFilesProbe)?
        /// Lists the names of currently mounted volumes under /Volumes.
        public var mountedVolumeNames: (@Sendable () -> [String])?

        public init(classify: (@Sendable (URL) -> GameFilesProbe)? = nil,
                    mountedVolumeNames: (@Sendable () -> [String])? = nil) {
            self.classify = classify
            self.mountedVolumeNames = mountedVolumeNames
        }
    }

    public let overrides: Overrides

    public init(overrides: Overrides = Overrides()) {
        self.overrides = overrides
    }

    public static let `default` = GamePathResolver()

    /// The volume names mounted under /Volumes right now.
    public func mountedVolumes() -> [String] {
        if let hook = overrides.mountedVolumeNames { return hook() }
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: "/Volumes") else { return [] }
        return names.sorted()
    }

    /// The volume component of a path, i.e. the first element under /Volumes.
    /// Internal paths have no volume component.
    public static func volumeComponent(of path: String) -> String? {
        let parts = path.split(separator: "/").map(String.init)
        guard parts.first == "Volumes", parts.count >= 2 else { return nil }
        return parts[1]
    }

    /// Classifies a path. The order matters: a refused read is reported as a
    /// permission problem even when the file also appears absent, because
    /// "invisible" and "gone" are different facts.
    public func probe(_ url: URL) -> GameFilesProbe {
        if let hook = overrides.classify { return hook(url) }
        return Self.describe(url)
    }

    /// The real, read-only classification.
    public static func describe(_ url: URL) -> GameFilesProbe {
        let path = url.path
        let fm = FileManager.default
        let volumeComponent = Self.volumeComponent(of: path)

        // An external path whose volume name is not mounted cannot be read, and
        // that is the drive, not the game.
        if let volumeComponent, !fm.fileExists(atPath: "/Volumes/" + volumeComponent) {
            return GameFilesProbe(path: path,
                                   volumeName: volumeComponent,
                                   mountPoint: nil,
                                   isExternalVolume: true,
                                   state: .volumeUnmounted)
        }

        let volumeName = volumeComponent ?? (try? url.resourceValues(forKeys: [.volumeNameKey]))?.volumeName
        let isExternal = volumeComponent != nil || Self.volumeReportsExternal(url)

        guard fm.fileExists(atPath: path) else {
            // The file is absent. Distinguish a mounted drive with a moved file
            // from a drive that is not there at all.
            return GameFilesProbe(path: path,
                                   volumeName: volumeName,
                                   mountPoint: volumeComponent.map { "/Volumes/" + $0 },
                                   isExternalVolume: isExternal,
                                   state: .missing)
        }

        // It exists: is it actually readable? A directory we cannot open is a
        // permission problem, never "missing".
        if !fm.isReadableFile(atPath: path) {
            return GameFilesProbe(path: path,
                                   volumeName: volumeName,
                                   mountPoint: volumeComponent.map { "/Volumes/" + $0 },
                                   isExternalVolume: isExternal,
                                   state: .permissionDenied)
        }

        return GameFilesProbe(path: path,
                               volumeName: volumeName,
                               mountPoint: volumeComponent.map { "/Volumes/" + $0 },
                               isExternalVolume: isExternal,
                               state: .available)
    }

    /// True when the volume holding this path says it is removable/ejectable.
    static func volumeReportsExternal(_ url: URL) -> Bool {
        let volume = url.deletingLastPathComponent()
        guard let values = try? volume.resourceValues(forKeys: [.volumeIsRemovableKey,
                                                                .volumeIsEjectableKey,
                                                                .volumeIsInternalKey]) else {
            return false
        }
        if values.volumeIsInternal == false { return true }
        return values.volumeIsRemovable == true || values.volumeIsEjectable == true
    }

    /// The remount hint: when a stored path's volume is not mounted but a
    /// mounted volume carries the same trailing directory, say so instead of
    /// pretending the game vanished. Returns the candidate mount point.
    public func relocatedCandidate(for path: String) -> String? {
        guard let volumeComponent = Self.volumeComponent(of: path) else { return nil }
        let mounted = mountedVolumes()
        guard !mounted.contains(volumeComponent) else { return nil }
        // Prefer a mount with the same name ignoring case or a trailing
        // disambiguator such as " (1)", then any single mounted external volume.
        let normalised = volumeComponent.lowercased().replacingOccurrences(of: " \\([0-9]+\\)$", with: "", options: .regularExpression)
        let sameName = mounted.first { $0.lowercased().replacingOccurrences(of: " \\([0-9]+\\)$", with: "", options: .regularExpression) == normalised }
        if let sameName { return "/Volumes/" + sameName }
        return mounted.count == 1 ? "/Volumes/" + mounted[0] : nil
    }
}

/// The well-known places a game library can live. These are defaults, never
/// requirements: the stored preference always wins. §15.53 moved GTA VI to a
/// dedicated external APFS volume, so the internal folder is legacy.
public enum GameStorageLocations {
    /// The external volume dedicated to game storage.
    public static let externalGameDirectory = URL(filePath: "/Volumes/Geonix/Games/GTA 6",
                                                 directoryHint: .isDirectory)

    /// The pre-§15.53 internal location. Kept so an older install can still be
    /// recognised; it is no longer where games are expected to be.
    public static var legacyGameDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Documents/Data", directoryHint: .isDirectory)
    }

    /// The default directory, chosen only from paths that really exist.
    public static var defaultGameDirectory: URL {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        if fm.fileExists(atPath: externalGameDirectory.path, isDirectory: &isDir), isDir.boolValue {
            return externalGameDirectory
        }
        if fm.fileExists(atPath: legacyGameDirectory.path, isDirectory: &isDir), isDir.boolValue {
            return legacyGameDirectory
        }
        return externalGameDirectory
    }
}
