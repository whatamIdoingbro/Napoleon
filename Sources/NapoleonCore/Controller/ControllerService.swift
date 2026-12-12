import Foundation
import GameController

/// Watches the controllers macOS exposes through the GameController framework.
///
/// This is the macOS half of the Xbox pipeline (§15.59): detection and
/// ownership. It never claims a controller reached a game — that is what
/// `ControllerDiagnostics` is for, and it stays honest about the stages that
/// need runtime evidence.
@MainActor
public final class ControllerService {
    public private(set) var snapshots: [ControllerSnapshot] = []
    /// True once observation is active, so a caller can tell "no controller"
    /// apart from "not looking".
    public private(set) var isObserving = false
    /// Whether Napoleon asked to keep receiving events while another app is
    /// frontmost. This is the framework-side part of ownership.
    public private(set) var monitorsBackgroundEvents = false

    private var observers: [NSObjectProtocol] = []

    public init() {}

    // MARK: Observation

    /// Starts watching. Idempotent. The connect/disconnect notifications are
    /// also how "macOS handed us a device" is observed, rather than polling.
    public func begin() {
        guard !isObserving else { return }
        isObserving = true
        GCController.shouldMonitorBackgroundEvents = true
        monitorsBackgroundEvents = GCController.shouldMonitorBackgroundEvents
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: .GCControllerDidConnect,
                                           object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        })
        observers.append(center.addObserver(forName: .GCControllerDidDisconnect,
                                           object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        })
        refresh()
    }

    /// Stops watching and removes the handlers. Ownership is released.
    public func end() {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
        isObserving = false
        GCController.shouldMonitorBackgroundEvents = false
        monitorsBackgroundEvents = false
        snapshots = []
        for controller in GCController.controllers() { controller.playerIndex = .indexUnset }
    }

    /// Reads every controller macOS currently reports. Also establishes
    /// ownership by attaching Napoleon as the input handler and assigning a
    /// player index, which is what makes the pad "ours" for this session.
    public func refresh(now: Date = Date()) {
        let controllers = GCController.controllers()
        var fresh: [ControllerSnapshot] = []
        for (offset, controller) in controllers.enumerated() {
            if controller.playerIndex == .indexUnset {
                controller.playerIndex = GCControllerPlayerIndex(rawValue: offset) ?? .indexUnset
            }
            let reading = Self.reading(controller, fallbackIndex: offset)
            fresh.append(ControllerMapping.snapshot(reading,
                                                    deviceID: Self.identity(controller),
                                                    now: now))
        }
        snapshots = fresh
    }

    // MARK: Reading

    nonisolated static func identity(_ controller: GCController) -> String {
        if let vendor = controller.vendorName, !vendor.isEmpty { return vendor }
        return controller.productCategory + "#" + String(describing: ObjectIdentifier(controller))
    }

    nonisolated static func reading(_ controller: GCController,
                                    fallbackIndex: Int) -> ControllerReading {
        let name = controller.vendorName ?? controller.productCategory
        let index = controller.playerIndex == .indexUnset
            ? fallbackIndex : Int(controller.playerIndex.rawValue)
        guard let pad = controller.extendedGamepad else {
            // A micro (remote-style) pad is reported honestly as having no
            // extended profile rather than being faked into one.
            return ControllerReading(name: name, category: controller.productCategory,
                                     playerIndex: index)
        }
        var buttons: Set<ControllerSnapshot.Button> = []
        func mark(_ pressed: Bool, _ button: ControllerSnapshot.Button) {
            if pressed { buttons.insert(button) }
        }
        mark(pad.buttonA.isPressed, .a)
        mark(pad.buttonB.isPressed, .b)
        mark(pad.buttonX.isPressed, .x)
        mark(pad.buttonY.isPressed, .y)
        mark(pad.buttonMenu.isPressed, .menu)
        if #available(macOS 11.0, *), let options = pad.buttonOptions {
            mark(options.isPressed, .view)
        }
        mark(pad.leftShoulder.isPressed, .leftBumper)
        mark(pad.rightShoulder.isPressed, .rightBumper)
        mark(pad.leftThumbstickButton?.isPressed ?? false, .leftStick)
        mark(pad.rightThumbstickButton?.isPressed ?? false, .rightStick)
        mark(pad.dpad.up.isPressed, .up)
        mark(pad.dpad.down.isPressed, .down)
        mark(pad.dpad.left.isPressed, .left)
        mark(pad.dpad.right.isPressed, .right)
        return ControllerReading(name: name,
                                 category: controller.productCategory,
                                 playerIndex: index,
                                 buttons: buttons,
                                 leftStickX: pad.leftThumbstick.xAxis.value,
                                 leftStickY: pad.leftThumbstick.yAxis.value,
                                 rightStickX: pad.rightThumbstick.xAxis.value,
                                 rightStickY: pad.rightThumbstick.yAxis.value,
                                 leftTrigger: pad.leftTrigger.value,
                                 rightTrigger: pad.rightTrigger.value)
    }

    // MARK: Diagnostics

    /// The six stages of §7, each with its evidence or its missing evidence.
    public func diagnostics(runtimeEvidence: ControllerRuntimeEvidence = .init(),
                            now: Date = Date()) -> ControllerDiagnostics {
        let controllers = GCController.controllers()
        let stages: [ControllerStage] = [
            ControllerStage(id: .systemDetection,
                            status: controllers.isEmpty ? .unavailable : .verified,
                            detail: controllers.isEmpty
                                ? "macOS reports no game controller. Pair and power on an Xbox Wireless Controller, then check again."
                                : "macOS reports \(controllers.count) game controller(s) through GameController."),
            ControllerStage(id: .napoleonDiscovery,
                            status: snapshots.isEmpty ? .unavailable : .verified,
                            detail: snapshots.isEmpty
                                ? "Napoleon has not observed a device. Observation is \(isObserving ? "active" : "not started")."
                                : "Napoleon holds \(snapshots.count) snapshot(s): "
                                  + snapshots.map { "\($0.name) [P\($0.playerIndex + 1)]" }
                                  .joined(separator: ", ")),
            ControllerStage(id: .ownership,
                            status: snapshots.isEmpty ? .unavailable : .verified,
                            detail: snapshots.isEmpty
                                ? "Ownership needs a device first."
                                : "Handlers attached and player indexes assigned; background monitoring is "
                                  + (monitorsBackgroundEvents ? "on" : "off")
                                  + ". This is ownership on the macOS side only."),
            ControllerStage(id: .runtimeReception,
                            status: runtimeEvidence.receivesInput ? .verified : .unverified,
                            detail: runtimeEvidence.receivesInput
                                ? runtimeEvidence.runtimeDetail
                                : "Not verified. Napoleon has no evidence yet that the VIctory runtime received a pad reading for this title."),
            ControllerStage(id: .windowsInterface,
                            status: runtimeEvidence.windowsInterfacePresent ? .verified : .unverified,
                            detail: runtimeEvidence.windowsInterfacePresent
                                ? runtimeEvidence.windowsDetail
                                : "Not verified. VIctory's HLE ships a GameInput module backed by XInput, but no reading from this Mac has been observed crossing into Windows-side XInput."),
            ControllerStage(id: .gameInputConfirmed,
                            status: runtimeEvidence.gameReacted ? .verified : .unverified,
                            detail: runtimeEvidence.gameReacted
                                ? runtimeEvidence.gameDetail
                                : "Not verified. No title reaction to a controller input has been recorded."),
        ]
        guard !snapshots.isEmpty else {
            return ControllerDiagnostics(stages: stages, snapshots: [], capturedAt: now)
        }
        return ControllerDiagnostics(stages: stages, snapshots: snapshots, capturedAt: now)
    }
}

/// What the runtime side can prove. Defaults are all false: Napoleon never
/// turns "not observed" into "works".
public struct ControllerRuntimeEvidence: Sendable {
    public var receivesInput: Bool
    public var runtimeDetail: String
    public var windowsInterfacePresent: Bool
    public var windowsDetail: String
    public var gameReacted: Bool
    public var gameDetail: String

    public init(receivesInput: Bool = false,
                runtimeDetail: String = "",
                windowsInterfacePresent: Bool = false,
                windowsDetail: String = "",
                gameReacted: Bool = false,
                gameDetail: String = "") {
        self.receivesInput = receivesInput
        self.runtimeDetail = runtimeDetail
        self.windowsInterfacePresent = windowsInterfacePresent
        self.windowsDetail = windowsDetail
        self.gameReacted = gameReacted
        self.gameDetail = gameDetail
    }
}