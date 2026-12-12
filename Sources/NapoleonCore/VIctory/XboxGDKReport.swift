import Foundation

/// One honest fact about the Xbox GDK path on this machine.
///
/// §15.56 requires that GDK readiness reflect actually detected dependencies.
/// Every field here is derived from the filesystem or an executed probe; a
/// value Napoleon could not determine stays `nil` rather than becoming a
/// convenient `false`.
public struct XboxGDKReport: Sendable, Equatable {
    public enum State: String, Sendable {
        /// Every required VIctory component validated on disk.
        case available
        /// VIctory was not found at all.
        case notInstalled
        /// VIctory found but at least one required component is missing or invalid.
        case incomplete
    }

    public let state: State
    public let backendID: String
    public let backendName: String
    public let rootPath: String?
    public let launcherScriptPath: String?
    public let winePath: String?
    public let wineVersion: String?
    public let wineArchitecture: String?
    public let victoryExePath: String?
    public let d3dmetalPath: String?
    public let d3dmetalVersion: String?
    public let winePrefixPath: String?
    public let patchStampPresent: Bool?
    public let rosettaAvailable: Bool
    public let components: [XboxGDKComponent]
    public let ordinaryWineManagedByNapoleon: Bool

    public init(state: State,
                backendID: String,
                backendName: String,
                rootPath: String?,
                launcherScriptPath: String?,
                winePath: String?,
                wineVersion: String?,
                wineArchitecture: String?,
                victoryExePath: String?,
                d3dmetalPath: String?,
                d3dmetalVersion: String?,
                winePrefixPath: String?,
                patchStampPresent: Bool?,
                rosettaAvailable: Bool,
                components: [XboxGDKComponent]) {
        self.state = state
        self.backendID = backendID
        self.backendName = backendName
        self.rootPath = rootPath
        self.launcherScriptPath = launcherScriptPath
        self.winePath = winePath
        self.wineVersion = wineVersion
        self.wineArchitecture = wineArchitecture
        self.victoryExePath = victoryExePath
        self.d3dmetalPath = d3dmetalPath
        self.d3dmetalVersion = d3dmetalVersion
        self.winePrefixPath = winePrefixPath
        self.patchStampPresent = patchStampPresent
        self.rosettaAvailable = rosettaAvailable
        self.components = components
        self.ordinaryWineManagedByNapoleon = false
    }

    public var isAvailable: Bool { state == .available }

    public var unsatisfiedComponents: [XboxGDKComponent] {
        components.filter { $0.state != "ok" }
    }

    @MainActor
    public static func collect() async -> XboxGDKReport {
        await VIctoryRuntimeManager.shared.detect(force: true)
        let installation = await VIctoryRuntimeManager.shared.installation
        let rosetta = RosettaDetector.isRosettaAvailable()
        guard let installation else {
            return XboxGDKReport(
                state: .notInstalled,
                backendID: XboxGDKBackend.backendID,
                backendName: XboxGDKBackend.backendName,
                rootPath: nil, launcherScriptPath: nil,
                winePath: nil, wineVersion: nil, wineArchitecture: nil,
                victoryExePath: nil, d3dmetalPath: nil, d3dmetalVersion: nil,
                winePrefixPath: nil, patchStampPresent: nil,
                rosettaAvailable: rosetta,
                components: [])
        }
        let stamp = installation.patchStamp.map { !$0.isEmpty }
        return XboxGDKReport(
            state: installation.isRunnable ? .available : .incomplete,
            backendID: XboxGDKBackend.backendID,
            backendName: XboxGDKBackend.backendName,
            rootPath: installation.rootPath,
            launcherScriptPath: installation.launcherScriptPath,
            winePath: installation.winePath,
            wineVersion: installation.wineVersion,
            wineArchitecture: installation.wineArchitecture,
            victoryExePath: installation.victoryExePath,
            d3dmetalPath: installation.d3dmetalPath,
            d3dmetalVersion: installation.d3dmetalVersion,
            winePrefixPath: installation.winePrefixPath,
            patchStampPresent: stamp,
            rosettaAvailable: rosetta,
            components: installation.components.map {
                XboxGDKComponent(id: $0.id, name: $0.name,
                                 state: $0.state.rawValue, detail: $0.detail, path: $0.path)
            })
    }

    public func text(detailed: Bool) -> String {
        var out: [String] = []
        out.append("Xbox GDK backend — experimental")
        out.append("────────────────────────────────────────────")
        out.append("Backend     : \(backendID) (\(backendName))")
        switch state {
        case .available:    out.append("State       : AVAILABLE — required VIctory components validated on disk")
        case .incomplete:   out.append("State       : INCOMPLETE — VIctory is present but not runnable")
        case .notInstalled: out.append("State       : NOT INSTALLED — VIctory was not detected")
        }
        out.append("Execution   : provided by the external VIctory project (GPL-3.0).")
        out.append("Ordinary Wine: not part of Napoleon — Napoleon manages no Wine runtime.")
        out.append("Rosetta 2   : \(rosettaAvailable ? "available" : "NOT installed")")
        if let rootPath { out.append("Checkout    : \(rootPath)") }
        if detailed {
            if let launcherScriptPath { out.append("Launcher    : \(launcherScriptPath)") }
            if let winePath {
                let version = wineVersion ?? "(version unknown)"
                let arch = wineArchitecture ?? "arch unknown"
                out.append("VIctory Wine: \(winePath) \(version) [\(arch)]")
            }
            if let victoryExePath { out.append("victory.exe : \(victoryExePath)") }
            if let d3dmetalPath {
                let version = d3dmetalVersion.map { " (v\($0))" } ?? ""
                out.append("D3DMetal    : \(d3dmetalPath)\(version)")
            }
            if let winePrefixPath { out.append("Prefix      : \(winePrefixPath)") }
            if let patchStampPresent { out.append("Patch stamp : \(patchStampPresent ? "present" : "MISSING")") }
        }
        if !components.isEmpty {
            out.append("────────────────────────────────────────────")
            out.append("Components:")
            for component in components {
                let mark = component.state == "ok" ? "✓" : "✗"
                out.append("  \(mark) \(component.name): \(component.detail)")
            }
        }
        if state != .available {
            out.append("────────────────────────────────────────────")
            if state == .notInstalled {
                out.append("Next: install VIctory separately (github.com/halfwave50/VIctory-macOS),")
                out.append("      then select its checkout in Napoleon. Napoleon never installs it,")
                out.append("      and never downloads or builds an ordinary Wine runtime.")
            } else {
                out.append("Blocked by: \(unsatisfiedComponents.map(\.name).joined(separator: ", "))")
            }
        }
        out.append("────────────────────────────────────────────")
        out.append("Note: Xbox GDK support in Napoleon is experimental. GTA VI initialization")
        out.append("      and rendering failures are not yet resolved; this report says what")
        out.append("      was detected, not that a title will run.")
        return out.joined(separator: "\n")
    }

    public func jsonObject() -> [String: Any] {
        [
            "schema": "napoleon.gdk.status/1",
            "backend": backendID,
            "backendName": backendName,
            "state": state.rawValue,
            "available": isAvailable,
            "ordinaryWineManagedByNapoleon": ordinaryWineManagedByNapoleon,
            "rosettaAvailable": rosettaAvailable,
            "rootPath": rootPath ?? NSNull(),
            "launcherScriptPath": launcherScriptPath ?? NSNull(),
            "winePath": winePath ?? NSNull(),
            "wineVersion": wineVersion ?? NSNull(),
            "wineArchitecture": wineArchitecture ?? NSNull(),
            "victoryExePath": victoryExePath ?? NSNull(),
            "d3dmetalPath": d3dmetalPath ?? NSNull(),
            "d3dmetalVersion": d3dmetalVersion ?? NSNull(),
            "winePrefixPath": winePrefixPath ?? NSNull(),
            "patchStampPresent": patchStampPresent.map { $0 as Any } ?? NSNull(),
            "components": components.map { $0.jsonObject() },
        ]
    }

    public func jsonString() -> String {
        let object = jsonObject()
        guard let data = try? JSONSerialization.data(
            withJSONObject: object,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]),
              let text = String(data: data, encoding: .utf8) else {
            return "{\"schema\":\"napoleon.gdk.status/1\",\"error\":\"encoding failed\"}"
        }
        return text
    }
}

/// One VIctory component as reported by `napoleon gdk`.
public struct XboxGDKComponent: Sendable, Equatable {
    public let id: String
    public let name: String
    public let state: String
    public let detail: String
    public let path: String?

    public init(id: String, name: String, state: String, detail: String, path: String?) {
        self.id = id
        self.name = name
        self.state = state
        self.detail = detail
        self.path = path
    }

    func jsonObject() -> [String: Any] {
        [
            "id": id,
            "name": name,
            "state": state,
            "detail": detail,
            "path": path ?? NSNull(),
        ]
    }
}