import Foundation

/// Read-only inspection of a chosen executable. One function, one set of
/// facts: every caller (the Add Game sheet, `napoleon game add`, the launch
/// pipeline) inspects through here so they cannot disagree.
public enum ExecutableInspector {
    /// Reads the file header and metadata. Never executes, copies, moves or
    /// writes anything, and never follows a directory.
    public static func inspect(_ url: URL) -> ExecutableInspection {
        let path = url.path
        let name = url.lastPathComponent
        let fm = FileManager.default

        guard fm.fileExists(atPath: path) else {
            return failure(path: path, name: name, problem: .missing)
        }
        let attributes = try? fm.attributesOfItem(atPath: path)
        guard (attributes?[.type] as? FileAttributeType) == .typeRegular else {
            return failure(path: path, name: name, problem: .notAFile)
        }
        let size = (attributes?[.size] as? NSNumber)?.int64Value ?? 0
        guard size > 0 else {
            return failure(path: path, name: name, problem: .emptyFile, size: size)
        }
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return failure(path: path, name: name, problem: .unreadable, size: size)
        }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: 16384), !head.isEmpty else {
            return failure(path: path, name: name, problem: .unreadable, size: size)
        }

        // Mach-O is reported honestly, but it is not a Windows executable.
        if let machO = PEAnalyzer.machOFormat(head) {
            return ExecutableInspection(
                path: path, fileName: name, fileSize: size,
                modifiedAt: attributes?[.modificationDate] as? Date,
                hasValidPESignature: false, format: machO, machine: nil,
                peFormat: nil, subsystem: nil, subsystemLabel: "—",
                imports: [], markers: [],
                problem: machO == .xboxXVD ? .notAWindowsExecutable : .notAWindowsExecutable)
        }

        guard let header = PEAnalyzer.parsePE(head) else {
            return failure(path: path, name: name, problem: .notAWindowsExecutable, size: size)
        }

        let format = PEAnalyzer.format(forMachine: header.machine)
        let analysis = PEAnalyzer.analyzeFile(at: url)
        let supported = format == .peX64 || format == .peX86 || format == .peArm64
        return ExecutableInspection(
            path: path,
            fileName: name,
            fileSize: size,
            modifiedAt: attributes?[.modificationDate] as? Date,
            hasValidPESignature: true,
            format: format,
            machine: header.machine,
            peFormat: header.magic == 0x20B ? "PE32+" : (header.magic == 0x10B ? "PE32" : nil),
            subsystem: header.subsystem,
            subsystemLabel: Self.subsystemLabel(header.subsystem),
            imports: analysis.imports,
            markers: analysis.markers,
            problem: supported ? nil : .unsupportedArchitecture)
    }

    /// Windows subsystem values, named as the PE/COFF specification names
    /// them. Values that are not in the table are reported as their number.
    public static func subsystemLabel(_ subsystem: UInt16) -> String {
        switch subsystem {
        case 1: return "Native"
        case 2: return "Windows GUI"
        case 3: return "Windows CUI (console)"
        case 5: return "OS/2 CUI"
        case 7: return "POSIX CUI"
        case 9: return "Windows CE GUI"
        case 10: return "EFI application"
        case 14: return "Xbox (Xbox One / Series console)"
        case 16: return "Windows boot application"
        default: return "Subsystem \(subsystem)"
        }
    }

    /// Cancellation is not an error: a picker that is dismissed must not
    /// leave a half-built entry behind. This helper exists so callers can
    /// express that decision once, in one place, and tests can pin it.
    public static func resultAfterCancellation() -> ExecutableInspection? { nil }

    /// The default working directory for an inspection: the executable's own
    /// folder. Never the home directory and never `/`, so a game that loads
    /// relative assets is not broken by a default.
    public static func defaultWorkingDirectory(for inspection: ExecutableInspection) -> String {
        URL(filePath: inspection.path).deletingLastPathComponent().path
    }

    private static func failure(path: String, name: String,
                               problem: ExecutableInspectionProblem,
                               size: Int64 = 0) -> ExecutableInspection {
        ExecutableInspection(
            path: path, fileName: name, fileSize: size, modifiedAt: nil,
            hasValidPESignature: false, format: .unknown, machine: nil,
            peFormat: nil, subsystem: nil, subsystemLabel: "—",
            imports: [], markers: [], problem: problem)
    }
}
