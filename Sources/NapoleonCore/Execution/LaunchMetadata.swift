import Foundation
import Darwin

/// The graphics path a launch actually uses. This is deliberately *not* part
/// of the runtime identity: two launches of the same Wine runtime can use
/// different translation layers, and a run whose graphics path is unknown is
/// a different test condition from one whose path is known.
public struct GraphicsStrategy: Codable, Sendable, Equatable, Identifiable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        /// The Direct3D implementation compiled into the runtime itself.
        case wineBuiltin
        /// A translation layer supplied by the user (e.g. GPTK's D3DMetal).
        /// Napoleon never bundles, copies or downloads one.
        case userSupplied
        /// A future, Napoleon-owned independent translation layer.
        case napoleonManaged
        /// Nothing measured: reported honestly rather than guessed.
        case unknown

        public var label: String {
            switch self {
            case .wineBuiltin: return "Wine built-in"
            case .userSupplied: return "User-supplied translation layer"
            case .napoleonManaged: return "Napoleon-managed translation layer"
            case .unknown: return "Unknown"
            }
        }
    }

    public let id: String
    public let kind: Kind
    /// `vendor.product` when known (e.g. `apple.d3dmetal`).
    public let vendor: String?
    public let componentVersion: String?
    /// True only when every component this strategy requires was found.
    public let componentsVerified: Bool
    /// Why the strategy is unavailable. Nil when it is usable.
    public let unavailableReason: String?
    /// What was actually checked (file names, components), never a secret.
    public let evidence: [String]

    public init(id: String,
                kind: Kind,
                vendor: String? = nil,
                componentVersion: String? = nil,
                componentsVerified: Bool,
                unavailableReason: String? = nil,
                evidence: [String] = []) {
        self.id = id
        self.kind = kind
        self.vendor = vendor
        self.componentVersion = componentVersion
        self.componentsVerified = componentsVerified
        self.unavailableReason = unavailableReason
        self.evidence = evidence
    }

    public static let unknown = GraphicsStrategy(
        id: "unknown", kind: .unknown, componentsVerified: false,
        unavailableReason: "no graphics strategy was measured for this launch")

    public static let wineBuiltin = GraphicsStrategy(
        id: "wine-builtin", kind: .wineBuiltin, componentsVerified: true)

    public var isUsable: Bool { componentsVerified && unavailableReason == nil }

    public var summary: String {
        guard isUsable else {
            return "unavailable: \(unavailableReason ?? "components not verified")"
        }
        var parts = [id]
        if let componentVersion { parts.append("version \(componentVersion)") }
        return parts.joined(separator: " · ")
    }
}

/// How a requested graphics strategy is resolved. A recognisable identifier
/// is not evidence: an unverified layer is reported unavailable, and the
/// launch that required it is refused.
public struct GraphicsStrategyDescriptor: Sendable, Equatable {
    public enum Request: Sendable, Equatable {
        /// Ask for the runtime's own Direct3D implementation.
        case builtin
        /// Ask for the translation layer the launch path provides (GPTK).
        case translationLayer
        /// An identifier the user wrote. Resolved only if it can be verified.
        case named(String)
    }

    public let request: Request

    public init(request: Request) { self.request = request }

    public var identifierForRecord: String {
        switch request {
        case .builtin: return GraphicsStrategy.wineBuiltin.id
        case .translationLayer: return "user-supplied:translation-layer"
        case .named(let name): return "user-supplied:\(name)"
        }
    }

    /// Resolves against measured facts only. `componentsFound` comes from a
    /// real probe of the chosen runtime, never from a manifest line.
    public func resolve(componentsFound: [String],
                         version: String? = nil) -> GraphicsStrategy {
        switch request {
        case .builtin:
            return GraphicsStrategy.wineBuiltin
        case .translationLayer, .named:
            let id = request == .translationLayer
                ? "user-supplied:translation-layer"
                : identifierForRecord
            guard !componentsFound.isEmpty else {
                return GraphicsStrategy(
                    id: id, kind: .userSupplied, componentVersion: version,
                    componentsVerified: false,
                    unavailableReason: "none of its required components are present")
            }
            return GraphicsStrategy(
                id: id, kind: .userSupplied, vendor: "apple.d3dmetal",
                componentVersion: version, componentsVerified: true,
                evidence: componentsFound)
        }
    }
}

/// A redacted environment record. Only these facts are ever persisted:
/// credential-shaped names and every unlisted variable stay out of history.
public enum LaunchEnvironmentRecord {
    /// Variables whose values are safe and meaningful for reproducing a run.
    public static let recordedKeys = [
        "WINEPREFIX",
        "WINEDLLOVERRIDES",
        "WINEDEBUG",
        "WINEESYNC",
        "WINEFSYNC",
        "WINEARCH",
        "WINE_LARGE_ADDRESS_AWARE",
        "WINEMSYNC",
        "ROSETTA_PREFLIGHT_CHECK",
        "NAPOLEON_RUNTIME_ROOT",
        "NAPOLEON_VICTORY_DRYRUN",
    ]

    /// Name fragments that make a variable sensitive whatever its value.
    public static let sensitiveFragments = [
        "PASSWORD", "PASSWD", "SECRET", "TOKEN", "API_KEY", "APIKEY",
        "CREDENTIAL", "AUTH", "SESSION", "COOKIE", "PRIVATE_KEY",
        "SIGNING", "CERTIFICATE", "LICENSE", "ACCESS_KEY", "CONNECTION_STRING",
    ]

    public static func isSensitive(_ key: String) -> Bool {
        let upper = key.uppercased()
        return sensitiveFragments.contains { upper.contains($0) }
    }

    /// Redacts one variable. Values are never copied verbatim: an enumerated
    /// variable keeps its value (it is part of the test condition), anything
    /// else is recorded by presence and length only.
    public static func redact(_ key: String, _ value: String) -> String {
        if isSensitive(key) { return "<redacted>" }
        if recordedKeys.contains(key) { return value }
        return "<set, \(value.count) chars>"
    }

    /// Builds the persisted map from a process environment. Unknown keys are
    /// summarised by name so a run is reproducible without leaking values.
    public static func build(from environment: [String: String]) -> [String: String] {
        var record: [String: String] = [:]
        for key in recordedKeys {
            if let value = environment[key] {
                record[key] = redact(key, value)
            }
        }
        let unknown = environment.keys.filter { !recordedKeys.contains($0) }
        if !unknown.isEmpty {
            // Names only. This is what lets a reviewer notice that a launch ran
            // with extra state without storing that state.
            record["<other>"] = "\(unknown.count) variable(s): " + unknown.sorted().prefix(20).joined(separator: ",")
        }
        return record
    }
}

/// Everything that makes one launch reproducible and distinguishable: device,
/// graphics path, resolution, render scale, and a redacted environment. Any
/// unknown value stays nil and renders as "unknown" — never a guess, never a
/// default that would make two different runs look equivalent.
public struct LaunchCondition: Codable, Sendable, Equatable {
    public struct RenderConfiguration: Codable, Sendable, Equatable {
        public let width: Int?
        public let height: Int?
        /// e.g. 2.0 for a Retina 2x backbuffer scale.
        public let renderScale: Double?
        public let displayName: String?

        public init(width: Int?, height: Int?, renderScale: Double?, displayName: String? = nil) {
            self.width = width
            self.height = height
            self.renderScale = renderScale
            self.displayName = displayName
        }

        public static let unknown = RenderConfiguration(
            width: nil, height: nil, renderScale: nil)

        public static func resolution(_ width: Int, _ height: Int,
                                      scale: Double? = nil) -> RenderConfiguration {
            RenderConfiguration(width: width, height: height, renderScale: scale)
        }

        /// `2560x1440 @2x`, or the honest parts of it when known.
        public var label: String {
            var text = (width != nil && height != nil) ? "\(width!)x\(height!)" : "resolution unknown"
            if let renderScale { text += String(format: " @%.3gx", renderScale) }
            else { text += " · scale unknown" }
            return text
        }

        /// Two launches are not comparable unless every known dimension
        /// matches. Unknown is compared as unknown, so it never matches a
        /// concrete value.
        public func isComparable(to other: RenderConfiguration) -> Bool {
            width == other.width && height == other.height && renderScale == other.renderScale
        }
    }

    public let graphics: GraphicsStrategy
    /// Characters, as Wine's display would report them. Nil when no display
    /// client-measured size is available.
    public let render: RenderConfiguration
    public let macOSVersion: String
    public let hostArchitecture: String
    public let rosettaAvailable: Bool
    public let environment: [String: String]
    /// Why a dimension is unknown, so a reader never has to guess.
    public let unknownNotes: [String]

    public init(graphics: GraphicsStrategy,
                render: RenderConfiguration,
                macOSVersion: String,
                hostArchitecture: String,
                rosettaAvailable: Bool,
                environment: [String: String],
                unknownNotes: [String] = []) {
        self.graphics = graphics
        self.render = render
        self.macOSVersion = macOSVersion
        self.hostArchitecture = hostArchitecture
        self.rosettaAvailable = rosettaAvailable
        self.environment = environment
        self.unknownNotes = unknownNotes
    }

    public static let unknown = LaunchCondition(
        graphics: .unknown,
        render: .unknown,
        macOSVersion: "unknown",
        hostArchitecture: "unknown",
        rosettaAvailable: false,
        environment: [:],
        unknownNotes: ["no launch condition was recorded for this session"])

    /// The fixed parts (host facts, redacted environment) for one launch path.
    public static func hostFacts(environment: [String: String] = ProcessInfo.processInfo.environment)
        -> (macOSVersion: String, hostArchitecture: String, rosettaAvailable: Bool, environment: [String: String]) {
        (ProcessInfo.processInfo.operatingSystemVersionString,
         Self.hostArchitecture,
         RosettaDetector.isRosettaAvailable(),
         LaunchEnvironmentRecord.build(from: environment))
    }

    /// `arm64` / `x86_64`, from uname — never assumed from a build flag.
    public static var hostArchitecture: String {
        var info = utsname()
        uname(&info)
        let machine = withUnsafeBytes(of: &info.machine) { buffer in
            String(cString: buffer.baseAddress!.assumingMemoryBound(to: CChar.self))
        }
        return machine
    }

    /// One line for the running-game card: short, but never blank.
    public var summary: String {
        "\(graphics.summary) · \(render.label)"
    }
}
