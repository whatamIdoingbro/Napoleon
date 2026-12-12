import Foundation

/// What inspecting one chosen executable actually found, stated as facts
/// rather than as a launch verdict. A valid PE header is evidence that the
/// file is a Windows image; it is *not* evidence that Napoleon can run it.
public struct ExecutableInspection: Sendable, Equatable {
    /// The path exactly as it reaches Napoleon — spaces, Unicode and external
    /// volume prefixes included. Never normalised or rewritten.
    public let path: String
    /// The last path component, as displayed to the user.
    public let fileName: String
    public let fileSize: Int64
    public let modifiedAt: Date?
    /// `true` only when the bytes on disk have a parseable PE signature.
    public let hasValidPESignature: Bool
    /// The class Napoleon already knows how to name (PE32/PE32+/Mach-O/…).
    public let format: ExecutableFormat
    /// `0x8664`, `0x014C`, `0xAA64`: the PE machine field, when known.
    public let machine: UInt16?
    /// `PE32` or `PE32+`, from the optional-header magic.
    public let peFormat: String?
    /// `Windows GUI`, `Windows CUI`, `Xbox`, …— decoded from the subsystem.
    public let subsystem: UInt16?
    public let subsystemLabel: String
    /// Bounded, best-effort import names from the PE import table.
    public let imports: [String]
    /// Console/GDK marker strings found by the bounded scan. Evidence only —
    /// Napoleon never classifies a title as Xbox GDK from these alone.
    public let markers: [String]
    /// Why this file cannot be treated as a Windows executable, when it
    /// cannot. Nil for a parseable PE image.
    public let problem: ExecutableInspectionProblem?

    public init(path: String,
                fileName: String,
                fileSize: Int64,
                modifiedAt: Date?,
                hasValidPESignature: Bool,
                format: ExecutableFormat,
                machine: UInt16?,
                peFormat: String?,
                subsystem: UInt16?,
                subsystemLabel: String,
                imports: [String],
                markers: [String],
                problem: ExecutableInspectionProblem?) {
        self.path = path
        self.fileName = fileName
        self.fileSize = fileSize
        self.modifiedAt = modifiedAt
        self.hasValidPESignature = hasValidPESignature
        self.format = format
        self.machine = machine
        self.peFormat = peFormat
        self.subsystem = subsystem
        self.subsystemLabel = subsystemLabel
        self.imports = imports
        self.markers = markers
        self.problem = problem
    }

    /// Whether this file is unusable *for the chosen backend*.
    ///
    /// The raw `problem` answers "why is this not a Windows image", which is
    /// the wrong question for the native backend: a Mach-O image is exactly
    /// what native execution wants. Asking per backend keeps the add sheet,
    /// the CLI and the launch plan from disagreeing about the same file.
    public func launchProblem(for backend: GameBackendChoice) -> ExecutableInspectionProblem? {
        switch backend {
        case .native:
            switch format {
            case .machOArm64, .machOX86_64, .machOUniversal:
                return nil
            default:
                return problem ?? .notAWindowsExecutable
            }
        case .xboxGDK:
            if let problem { return problem }
            return isWindowsExecutable ? nil : .notAWindowsExecutable
        }
    }

    /// A Windows image Napoleon could hand to a Windows backend. Says nothing
    /// about whether a backend is installed.
    public var isWindowsExecutable: Bool {
        hasValidPESignature && (format == .peX64 || format == .peX86 || format == .peArm64)
    }

    /// The Windows guest architectures this image declares. Empty when the
    /// image is not a Windows executable.
    public var windowsArchs: [String] {
        switch format {
        case .peX64: return ["x86_64"]
        case .peX86: return ["i386"]
        case .peArm64: return ["arm64"]
        default: return []
        }
    }

    /// `x86-64`, `x86`, `ARM64` — the architecture word, not the format word.
    public var architectureLabel: String {
        switch format {
        case .peX64: return "x86-64"
        case .peX86: return "x86 (32-bit)"
        case .peArm64: return "ARM64"
        case .machOArm64: return "ARM64 (Mach-O)"
        case .machOX86_64: return "x86-64 (Mach-O)"
        case .machOUniversal: return "Universal (Mach-O)"
        case .xboxXVD: return "Xbox virtual disk"
        case .unknown: return machine.map { String(format: "Unknown machine 0x%04X", $0) } ?? "Unknown"
        }
    }

    /// `Windows PE32+ (x86-64)`: what the bytes actually are, before any
    /// backend is considered.
    public var formatLabel: String {
        switch format {
        case .peX64: return peFormat.map { "Windows \($0) (x86-64)" } ?? "Windows PE (x86-64)"
        case .peX86: return peFormat.map { "Windows \($0) (x86)" } ?? "Windows PE (x86)"
        case .peArm64: return peFormat.map { "Windows \($0) (ARM64)" } ?? "Windows PE (ARM64)"
        case .machOArm64: return "Mach-O (ARM64, macOS)"
        case .machOX86_64: return "Mach-O (x86-64, macOS)"
        case .machOUniversal: return "Mach-O universal"
        case .xboxXVD: return "Xbox virtual disk"
        case .unknown: return hasValidPESignature ? "Windows PE (unknown machine)" : "Unknown format"
        }
    }

    public var fileSizeLabel: String {
        ByteCountFormatter.string(fromByteCount: fileSize, countStyle: .file)
    }

    /// Import names that carry console/GDK evidence, lowercased and sorted.
    /// Evidence is shown next to the backend picker; it never selects one.
    public var consoleEvidence: [String] {
        let known = Set(PEAnalyzer.consoleMarkers.map { $0.lowercased() })
        let fromImports = imports.map { $0.lowercased() }.filter { known.contains($0) }
        let fromMarkers = markers.map { $0.lowercased() }.filter { known.contains($0) }
        return Array(Set(fromImports + fromMarkers)).sorted()
    }

    public var hasConsoleEvidence: Bool { !consoleEvidence.isEmpty }
}

/// The one reason an executable cannot be added for a Windows launch.
public enum ExecutableInspectionProblem: String, Sendable, Equatable, CaseIterable {
    /// Nothing exists at that path any more.
    case missing
    /// Exists but is a directory, a device, or otherwise not a regular file.
    case notAFile
    /// The process may not read it (sandbox, volume permission, ACL).
    case unreadable
    /// Present, readable, and not a PE image at all.
    case notAWindowsExecutable
    /// A PE image whose machine type Napoleon cannot launch.
    case unsupportedArchitecture
    case emptyFile

    public var message: String {
        switch self {
        case .missing:
            return "The file no longer exists at this path. It may have been moved, renamed, or its volume unmounted."
        case .notAFile:
            return "This path is not a regular file (it is a folder or a special file)."
        case .unreadable:
            return "Napoleon cannot read this file. Check the file permissions, or whether an external volume is mounted."
        case .notAWindowsExecutable:
            return "This file has no Windows PE signature. Napoleon can only launch Windows executables through Wine or Xbox GDK; it does not guess a format from the file extension."
        case .unsupportedArchitecture:
            return "This is a Windows PE image, but its machine type is not one Napoleon launches (x86, x86-64 and ARM64 are supported)."
        case .emptyFile:
            return "This file is empty."
        }
    }
}
