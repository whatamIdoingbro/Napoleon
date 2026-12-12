import Foundation
import Darwin

/// Layout of a Wine runtime installation directory (bin/lib/share + wineserver).
public struct WineRuntimeLayout: Sendable, Equatable {
    public let rootPath: String
    public let binFound: Bool
    public let libFound: Bool
    public let shareFound: Bool
    public let wineserverFound: Bool

    public var isComplete: Bool {
        binFound && libFound && shareFound && wineserverFound
    }

    public var missingDescription: String {
        var missing: [String] = []
        if !binFound { missing.append("bin/") }
        if !libFound { missing.append("lib/") }
        if !shareFound { missing.append("share/") }
        if !wineserverFound { missing.append("wineserver") }
        return missing.joined(separator: ", ")
    }
}

/// Describes one detected Wine installation.
public struct WineInstallation: Identifiable, Sendable, Equatable {
    public enum Kind: String, Sendable {
        case homebrew
        case crossover
        case whisky
        case whiskyRuntime
        case gamePortingToolkit
        case custom

        public var label: String {
            switch self {
            case .homebrew: return "Wine (Homebrew)"
            case .crossover: return "CrossOver Wine"
            case .whisky: return "Whisky Wine"
            case .whiskyRuntime: return "Whisky runtime"
            case .gamePortingToolkit: return "Game Porting Toolkit Wine"
            case .custom: return "Wine (custom path)"
            }
        }

        /// Canonical provider name shown in the Runtime Manager.
        public var provider: String {
            switch self {
            case .homebrew: return "Homebrew"
            case .crossover: return "CrossOver"
            case .whisky: return "Whisky"
            case .whiskyRuntime: return "Whisky"
            case .gamePortingToolkit: return "Apple GPTK"
            case .custom: return "Custom"
            }
        }
    }

    public let id: String
    public let name: String
    public let binaryPath: String
    public let version: String?
    /// Detected CPU architecture of the wine binary itself.
    public let architecture: String
    public let kind: Kind
    /// True after a successful `wine --version` query (actual execution).
    public let validated: Bool
    /// True when the binary is x86-64 and the host is Apple Silicon — such a
    /// runtime requires Rosetta 2 to execute.
    public let rosettaRequired: Bool
    /// Supporting runtime layout (bin/lib/share/wineserver), when detected.
    public let runtimeLayout: WineRuntimeLayout?
    /// Diagnostic from a failed validation (stderr tail / reason).
    public let validationNote: String?

    public var description: String {
        var text = name
        if let version { text += " \(version)" }
        text += " · \(architecture)"
        return text
    }

    /// Honest, stage-by-stage validation summary.
    public var validationSummary: String {
        if let version, validated {
            var text = "Validated: executed successfully (\(version)), \(architecture)"
            if rosettaRequired { text += RosettaDetector.isRosettaAvailable() ? " · runs under Rosetta 2" : " · Rosetta 2 REQUIRED but NOT installed" }
            if let runtimeLayout {
                text += runtimeLayout.isComplete ? " · complete runtime layout" : " · INCOMPLETE layout (missing \(runtimeLayout.missingDescription))"
            }
            return text
        }
        if let note = validationNote, !note.isEmpty {
            return "Validation failed: \(note)"
        }
        return "Binary found but not validated (version query failed)"
    }

    /// Whether this installation can actually run games on this machine.
    public var isRunnable: Bool {
        guard validated else { return false }
        if rosettaRequired && !RosettaDetector.isRosettaAvailable() { return false }
        if let runtimeLayout, !runtimeLayout.isComplete { return false }
        return true
    }
}

/// GPTK / D3DMetal component detection result (path-based, honestly reported).
public struct GPTKStatus: Sendable, Equatable {
    public let rootPath: String
    public let wineBinaryPath: String?
    public let wineVersion: String?
    public let d3dmetalDetected: Bool
    public let d3dmetalPaths: [String]
    /// Existing candidate directories that did not contain an executable Wine
    /// binary. These are not usable GPTK runtimes.
    public let incompleteRootPaths: [String]
    /// Incomplete candidates that contain GPTK redistributable components
    /// (D3DMetal). A redistributable alone is not a complete Wine runtime.
    public let redistributableRootPaths: [String]
    /// Every candidate root examined, in priority order.
    public let searchedRootPaths: [String]

    public var isComplete: Bool {
        wineBinaryPath != nil
    }

    public var isRedistributableOnly: Bool {
        wineBinaryPath == nil && !redistributableRootPaths.isEmpty
    }

    public var summary: String {
        if wineBinaryPath != nil {
            var text = "GPTK Wine \(wineVersion ?? "(version query failed)")"
            text += d3dmetalDetected ? " · D3DMetal components present" : " · D3DMetal components NOT found"
            return text
        }
        if let redistributable = redistributableRootPaths.first {
            return "GPTK redistributable found at \(redistributable), but no executable Wine runtime — not a complete GPTK installation."
        }
        if searchedRootPaths.isEmpty {
            return "Game Porting Toolkit not found: no candidate locations were available."
        }
        return "Game Porting Toolkit not found in \(searchedRootPaths.count) searched location(s)."
    }
}

/// Detects and validates execution runtimes on this machine. All detection is
/// filesystem-based plus bounded version queries — nothing is installed here.
public actor RuntimeManager {
    public nonisolated static let shared = RuntimeManager()
    public nonisolated static let gptkPathKey = "napoleon.gptkPath"
    public nonisolated static let winePathKey = "napoleon.winePath"

    public private(set) var wines: [WineInstallation] = []
    public private(set) var gptk: GPTKStatus?
    public private(set) var rosettaAvailable = false
    private var detecting = false
    private var hasDetected = false

    /// Injectable version-query hook (tests stub this; production uses
    /// ShellRunner). Returns nil when the query fails.
    nonisolated(unsafe) static var versionQueryHook: (@Sendable (URL) async -> String?)?

    public init() {}

    // MARK: Detection

    /// §15.59: Rosetta availability is a pure filesystem check, so it must not
    /// depend on the heavier Wine/GPTK sweep having run first. The GUI reads
    /// this on bootstrap; before this method existed the property stayed at its
    /// `false` default and the Runtime Manager claimed Rosetta was missing on a
    /// host where it is installed.
    @discardableResult
    public func detectRosetta() -> Bool {
        rosettaAvailable = RosettaDetector.isRosettaAvailable()
        return rosettaAvailable
    }

    /// Full runtime detection. Safe to call repeatedly; concurrent calls
    /// coalesce and repeat calls are skipped until `force: true`.
    public func detectAll(force: Bool = false) async {
        guard force || !hasDetected else { return }
        guard !detecting else { return }
        detecting = true
        defer { detecting = false; hasDetected = true }

        rosettaAvailable = RosettaDetector.isRosettaAvailable()
        let customPath = UserDefaults.standard.string(forKey: Self.winePathKey)
        wines = await Self.detectWineInstallations(home: FileManager.default.homeDirectoryForCurrentUser,
                                                   customPath: customPath,
                                                   versionQuery: Self.currentVersionQuery)
        gptk = await detectGPTK()
        await LogStore.shared.add(
            level: .info,
            category: "runtime",
            message: "Runtime detection: \(wines.count) Wine installation(s), GPTK \(gptk?.wineBinaryPath != nil ? "found" : "not found"), Rosetta \(rosettaAvailable ? "available" : "unavailable")")
    }

    static var currentVersionQuery: @Sendable (URL) async -> String? {
        versionQueryHook ?? { url in
            let result = await ShellRunner.run(executable: url, arguments: ["--version"], timeout: 15)
            guard result.exitCode == 0 else { return nil }
            return result.output.split(separator: "\n").first.map(String.init)
                .flatMap { $0.isEmpty ? nil : $0 }
        }
    }

    // MARK: Candidate discovery (testable, home-resolved, no hardcoded users)

    /// All candidate Wine binary paths, including the Whisky runtime under the
    /// user's Application Support and any user-configured custom path.
    /// Candidates are returned in priority order (custom first).
    static func wineCandidates(home: URL, customPath: String?) -> [(path: String, kind: WineInstallation.Kind, name: String)] {
        let appSupport = home.appending(path: "Library/Application Support", directoryHint: .isDirectory).path
        var candidates: [(path: String, kind: WineInstallation.Kind, name: String)] = []

        // User-configured custom path takes precedence when it exists.
        if let customPath, !customPath.isEmpty {
            candidates.append((customPath, .custom, "Custom Wine"))
        }

        // Whisky's shared runtime (lives OUTSIDE Whisky.app — do not assume
        // the runtime is inside the application bundle).
        let whiskyRuntime = appSupport + "/com.isaacmarovitz.Whisky/Libraries/Wine"
        candidates.append(contentsOf: [
            (whiskyRuntime + "/bin/wine64", .whiskyRuntime, "Whisky runtime"),
            (whiskyRuntime + "/bin/wine", .whiskyRuntime, "Whisky runtime"),
        ])

        candidates.append(contentsOf: [
            ("/opt/homebrew/bin/wine", .homebrew, "Wine"),
            ("/usr/local/bin/wine", .homebrew, "Wine"),
            ("/opt/homebrew/opt/wine-stable/bin/wine", .homebrew, "Wine Stable"),
            ("/opt/homebrew/opt/wine-crossover/bin/wine", .crossover, "Wine CrossOver"),
            ("/opt/homebrew/opt/wine@devel/bin/wine", .homebrew, "Wine (devel)"),
            ("/Applications/CrossOver.app/Contents/SharedSupport/CrossOver/bin/wine", .crossover, "CrossOver"),
            ("/Applications/Whisky.app/Contents/Resources/WineBin/wine", .whisky, "Whisky"),
            ("/Applications/Whisky.app/Contents/Resources/Libraries/wine", .whisky, "Whisky"),
            ("/Applications/Wine.app/Contents/MacOS/wine", .homebrew, "Wine.app"),
        ])
        return candidates
    }

    /// Inspects one candidate path into a full WineInstallation. Deduplication
    /// is the caller's job (by resolved path).
    static func inspectInstallation(
        _ candidate: (path: String, kind: WineInstallation.Kind, name: String),
        rosettaAvailable: Bool,
        versionQuery: @escaping @Sendable (URL) async -> String?
    ) async -> WineInstallation {
        let fm = FileManager.default
        let binaryURL = URL(fileURLWithPath: candidate.path)
        let exists = fm.fileExists(atPath: candidate.path)
        let executable = exists && fm.isExecutableFile(atPath: candidate.path)

        var version: String?
        var note: String?
        if executable {
            let result = await Self.versionQueryResult(binaryURL, using: versionQuery)
            version = result.version
            note = result.note
        } else {
            note = exists ? "File exists but is not executable" : "Binary not found at this path"
        }

        let arch = Self.binaryArchitecture(binaryURL)
        let layout = Self.detectRuntimeLayout(for: binaryURL)
        let hostIsSilicon = Self.hostIsAppleSilicon
        let rosettaRequired = arch.contains("x86-64") && hostIsSilicon

        return WineInstallation(
            id: candidate.path,
            name: candidate.name,
            binaryPath: candidate.path,
            version: version,
            architecture: arch,
            kind: candidate.kind,
            validated: version != nil && (!rosettaRequired || rosettaAvailable),
            rosettaRequired: rosettaRequired,
            runtimeLayout: layout,
            validationNote: note)
    }

    static func versionQueryResult(
        _ binary: URL,
        using versionQuery: @escaping @Sendable (URL) async -> String?
    ) async -> (version: String?, note: String?) {
        let version = await versionQuery(binary)
        if let version, !version.isEmpty {
            return (version, nil)
        }
        // Produce an honest diagnostic for the failure.
        if RosettaDetector.isRosettaAvailable() == false, Self.binaryArchitecture(binary).contains("x86-64"), Self.hostIsAppleSilicon {
            return (nil, "x86-64 runtime requires Rosetta 2, which is not installed (or not yet downloaded)")
        }
        return (nil, "`wine --version` exited non-zero or produced no output")
    }

    /// Detects the supporting runtime directories (bin/lib/share/wineserver)
    /// around a wine binary. The root is the binary's grandparent
    /// (…/Libraries/Wine/bin/wine64 → …/Libraries/Wine).
    static func detectRuntimeLayout(for binaryURL: URL) -> WineRuntimeLayout? {
        let binDir = binaryURL.deletingLastPathComponent()
        guard binDir.lastPathComponent == "bin" else { return nil }
        let root = binDir.deletingLastPathComponent()
        let fm = FileManager.default
        let layout = WineRuntimeLayout(
            rootPath: root.path,
            binFound: fm.fileExists(atPath: binDir.path),
            libFound: fm.fileExists(atPath: root.appending(path: "lib", directoryHint: .isDirectory).path),
            shareFound: fm.fileExists(atPath: root.appending(path: "share", directoryHint: .isDirectory).path),
            wineserverFound: fm.isExecutableFile(atPath: binDir.appending(path: "wineserver").path))
        // Only report a layout for real runtime trees.
        return (layout.binFound || layout.libFound) ? layout : nil
    }

    /// Host architecture detection (true on Apple Silicon).
    nonisolated static var hostIsAppleSilicon: Bool {
        var sysinfo = utsname()
        guard uname(&sysinfo) == 0 else { return false }
        let machine = withUnsafeBytes(of: &sysinfo.machine) { raw -> String in
            let data = Data(raw.prefix(while: { $0 != 0 }))
            return String(decoding: data, as: UTF8.self)
        }
        return machine == "arm64"
    }

    /// Full detection over the candidate list with deduplication.
    static func detectWineInstallations(
        home: URL,
        customPath: String?,
        versionQuery: @escaping @Sendable (URL) async -> String?
    ) async -> [WineInstallation] {
        let fm = FileManager.default
        let rosetta = RosettaDetector.isRosettaAvailable()
        var found: [WineInstallation] = []
        var seenPaths = Set<String>()

        for candidate in wineCandidates(home: home, customPath: customPath) {
            guard fm.isExecutableFile(atPath: candidate.path) else { continue }
            // Deduplicate by the true on-disk target, so a runtime offering
            // both wine64 and a wine symlink yields one installation.
            let standardized = URL(fileURLWithPath: candidate.path).resolvingSymlinksInPath().path
            guard seenPaths.insert(standardized).inserted else { continue }
            let installation = await inspectInstallation(
                candidate, rosettaAvailable: rosetta, versionQuery: versionQuery)
            found.append(installation)
        }
        return found
    }

    /// Reads the wine binary's Mach-O header to report its real architecture.
    static func binaryArchitecture(_ url: URL) -> String {
        guard let fh = try? FileHandle(forReadingFrom: url),
              let head = try? fh.read(upToCount: 8) else { return "unknown" }
        defer { try? fh.close() }
        switch PEAnalyzer.machOFormat(head) {
        case .machOArm64: return "ARM64"
        case .machOX86_64: return "x86-64 (Rosetta)"
        case .machOUniversal: return "Universal"
        default: return "unknown"
        }
    }

    // MARK: GPTK / D3DMetal

    private func detectGPTK() async -> GPTKStatus {
        let custom = UserDefaults.standard.string(forKey: Self.gptkPathKey)
        return await Self.detectGPTK(
            candidateRoots: Self.gptkCandidateRoots(customPath: custom),
            versionQuery: Self.currentVersionQuery)
    }

    /// Candidate roots in priority order. A custom path is tried first, but it
    /// is only accepted by `detectGPTK` when it contains a real Wine binary, so
    /// an incomplete custom path cannot mask a valid installation elsewhere.
    static func gptkCandidateRoots(customPath: String?) -> [String] {
        let fm = FileManager.default
        var roots: [String] = []

        // Homebrew-managed GPTK (Apple's tap installs into the Cellar).
        if let contents = try? fm.contentsOfDirectory(atPath: "/opt/homebrew/Cellar/game-porting-toolkit") {
            for entry in contents.sorted(by: >) {
                roots.append("/opt/homebrew/Cellar/game-porting-toolkit/\(entry)")
            }
        }
        roots.append("/opt/homebrew/opt/game-porting-toolkit")
        roots.append("/usr/local/opt/game-porting-toolkit")
        // Fully installed GPTK application bundle, if one was placed there.
        roots.append("/Applications/Game Porting Toolkit.app/Contents/Resources/wine")
        // User-configured runtime path (Settings → Runtime).
        if let custom = customPath, !custom.isEmpty, custom != "/" {
            roots.insert(custom, at: 0)
        }

        var seen = Set<String>()
        return roots.filter { seen.insert($0).inserted }
    }

    /// Locates the executable Wine binary in a complete GPTK-style runtime.
    /// A GPTK redistributable has lib/external but no bin/wine and is therefore
    /// deliberately not accepted as a runtime.
    static func executableWine(in root: URL) -> URL? {
        let fm = FileManager.default
        for relative in ["bin/wine", "bin/wine64", "libexec/wine"] {
            let candidate = root.appending(path: relative)
            if fm.isExecutableFile(atPath: candidate.path) {
                return candidate
            }
        }
        return nil
    }

    /// Finds D3DMetal components in the layouts Apple and VIctory use:
    /// lib/external (VIctory and the evaluation redist) and redist/lib/external
    /// (an unmounted/extracted evaluation DMG), plus their immediate parents.
    static func d3dmetalComponents(in root: URL) -> [String] {
        let fm = FileManager.default
        let subdirectories = [
            "lib/external",
            "redist/lib/external",
            "lib",
            "redist/lib",
            "",
        ]
        var paths: [String] = []
        var seen = Set<String>()

        for relative in subdirectories {
            let directory = relative.isEmpty
                ? root
                : root.appending(path: relative, directoryHint: .isDirectory)
            var isDirectory: ObjCBool = false
            guard fm.fileExists(atPath: directory.path, isDirectory: &isDirectory),
                  isDirectory.boolValue,
                  let entries = try? fm.contentsOfDirectory(atPath: directory.path)
            else { continue }

            for entry in entries.sorted() where entry.lowercased().contains("d3dmetal") {
                let path = directory.appending(path: entry).path
                guard fm.fileExists(atPath: path), seen.insert(path).inserted else { continue }
                paths.append(path)
            }
        }
        return paths
    }

    /// Detects a complete GPTK runtime. An existing directory with no usable
    /// Wine binary is recorded as incomplete and the search continues. This is
    /// intentionally parameterized so regression tests can exercise candidate
    /// ordering without touching the machine's real runtime directories.
    static func detectGPTK(
        candidateRoots: [String],
        versionQuery: @escaping @Sendable (URL) async -> String?
    ) async -> GPTKStatus {
        let fm = FileManager.default
        var searched: [String] = []
        var seen = Set<String>()
        var incomplete: [String] = []
        var redistributable: [String] = []

        for rawRoot in candidateRoots {
            let root = rawRoot.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !root.isEmpty, seen.insert(root).inserted else { continue }
            searched.append(root)

            let rootURL = URL(fileURLWithPath: root, isDirectory: true)
            var isDirectory: ObjCBool = false
            guard fm.fileExists(atPath: root, isDirectory: &isDirectory),
                  isDirectory.boolValue
            else { continue }

            let d3dmetal = Self.d3dmetalComponents(in: rootURL)
            guard let wine = Self.executableWine(in: rootURL) else {
                incomplete.append(root)
                if !d3dmetal.isEmpty { redistributable.append(root) }
                continue
            }

            let version = await versionQuery(wine)
            return GPTKStatus(
                rootPath: root,
                wineBinaryPath: wine.path,
                wineVersion: version,
                d3dmetalDetected: !d3dmetal.isEmpty,
                d3dmetalPaths: Array(d3dmetal.prefix(6)),
                incompleteRootPaths: incomplete,
                redistributableRootPaths: redistributable,
                searchedRootPaths: searched)
        }

        return GPTKStatus(
            rootPath: "",
            wineBinaryPath: nil,
            wineVersion: nil,
            d3dmetalDetected: false,
            d3dmetalPaths: [],
            incompleteRootPaths: incomplete,
            redistributableRootPaths: redistributable,
            searchedRootPaths: searched)
    }

    // MARK: Selection

    /// The Wine installation used by default: user's chosen path if valid,
    /// otherwise the first runnable installation.
    public func preferredWine() async -> WineInstallation? {
        if let chosen = UserDefaults.standard.string(forKey: Self.winePathKey),
           !chosen.isEmpty,
           let match = wines.first(where: { $0.binaryPath == chosen }) {
            return match.isRunnable ? match : nil
        }
        return wines.first(where: { $0.isRunnable })
    }

    public func wine(byPath path: String) -> WineInstallation? {
        wines.first { $0.binaryPath == path }
    }
}
