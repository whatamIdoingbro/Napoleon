import Foundation

/// The `G:` drive the runtime mounts for a GDK title.
///
/// VIctory mounts one package root at `G:`, and the title opens its archives
/// through it. This package asks for
/// `pack/core_licenses/core_licenses_data.rpf` while it carries the same file
/// at `pack/core_licenses_data/core_licenses_data.rpf`; without that one
/// mapping the title traps during package initialization (§15.57).
///
/// Napoleon therefore materialises a symlink-only mirror of the package and
/// hands it to the runtime as `VICTORY_PACKAGE_ROOT`. Nothing is copied and
/// nothing inside the package is modified: the mirror contains links only, so
/// a package update is visible on the next launch without any refresh step.
public struct PackageRootOverlay: Sendable {

    /// One symlink to create, named relative to the overlay root.
    public struct Link: Sendable, Equatable, Hashable {
        /// Path inside the overlay, using `/` separators.
        public var path: String
        /// Absolute path in the package the link resolves to.
        public var target: String

        public init(path: String, target: String) {
            self.path = path
            self.target = target
        }
    }

    /// The one layout mapping this package needs, relative to the package.
    /// It is added only when both ends actually exist.
    public static let licenseArchivePath = "pack/core_licenses/core_licenses_data.rpf"
    public static let licenseArchiveSource = "core_licenses_data.rpf"

    public init() {}


    /// Where overlays live by default. Inside Napoleon's own Application
    /// Support directory: never in the package, never in `/tmp`.
    public static func defaultBase() -> URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory,
                                               in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory())
                .appendingPathComponent("Library/Application Support")
        return support
            .appendingPathComponent("Napoleon", isDirectory: true)
            .appendingPathComponent("GDK", isDirectory: true)
            .appendingPathComponent("package-roots", isDirectory: true)
    }

    /// A stable directory name per package path, so repeated launches reuse
    /// one overlay instead of accumulating them.
    public static func root(forPackage package: URL, base: URL) -> URL {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in package.standardizedFileURL.path.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        let name = String(format: "%016llx", hash)
        return base.appendingPathComponent(name, isDirectory: true)
    }

    /// The complete link set for a package. Pure: reads the directory, writes
    /// nothing, so the plan can be tested without materialising it.
    ///
    /// The package's top level is mirrored entry by entry, and `pack/` is
    /// mirrored the same way. Sub-directories below that level are reached
    /// through the links themselves, so the mirror never grows with the
    /// package.
    public func plan(package: URL) throws -> [Link] {
        let packagePath = package.standardizedFileURL.path
        var isPackage: ObjCBool = false
        guard FileManager.default.fileExists(atPath: packagePath, isDirectory: &isPackage),
              isPackage.boolValue else {
            throw OverlayError.packageMissing(packagePath)
        }
        var links: [Link] = []

        let top = try FileManager.default.contentsOfDirectory(atPath: packagePath).sorted()
        for name in top where name != "pack" {
            links.append(Link(path: name, target: packagePath + "/" + name))
        }

        let packPath = packagePath + "/pack"
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: packPath, isDirectory: &isDirectory), isDirectory.boolValue {
            let entries = try FileManager.default.contentsOfDirectory(atPath: packPath).sorted()
            for name in entries {
                links.append(Link(path: "pack/" + name, target: packPath + "/" + name))
            }
        }

        // The compatibility mapping: only when the package really carries the
        // archive, so a different package never gets a dangling link.
        let source = packagePath + "/" + Self.licenseArchiveSource
        if FileManager.default.fileExists(atPath: source) {
            links.append(Link(path: Self.licenseArchivePath, target: source))
        }

        return links
    }

    /// Rebuilds the mirror and returns its root.
    ///
    /// Only the overlay's own directory is removed, and only after the path
    /// has been proven to sit inside `base`. Links are recreated from scratch,
    /// so a stale entry from an earlier package layout can never survive.
    @discardableResult
    public func materialize(package: URL, base: URL? = nil) throws -> URL {
        let baseURL = (base ?? Self.defaultBase()).standardizedFileURL
        let root = Self.root(forPackage: package, base: baseURL)
        let rootPath = root.path
        guard rootPath.hasPrefix(baseURL.path + "/") else {
            throw OverlayError.outsideBase(rootPath)
        }
        // Build the link set first: if the package is unreadable, the previous
        // mirror must survive instead of being deleted and then abandoned.
        let links = try plan(package: package)

        if FileManager.default.fileExists(atPath: rootPath) {
            try FileManager.default.removeItem(atPath: rootPath)
        }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        for link in links {
            let url = root.appendingPathComponent(link.path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(atPath: url.path, withDestinationPath: link.target)
        }

        return root
    }

    public enum OverlayError: LocalizedError, Equatable {
        /// The computed overlay path was not inside the overlay base.
        case outsideBase(String)
        /// The package directory is not there (moved, or its volume is absent).
        case packageMissing(String)

        public var errorDescription: String? {
            switch self {
            case .outsideBase(let path):
                return "Refusing to rebuild " + path + ": it is outside Napoleon's package-root directory."
            case .packageMissing(let path):
                return "The package folder " + path + " is not available, so the working mirror cannot be built."
            }
        }
    }
}