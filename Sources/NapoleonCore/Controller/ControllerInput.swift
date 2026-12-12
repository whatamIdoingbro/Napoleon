import Foundation

/// One reading of one physical controller, already normalised.
///
/// The GameController framework delivers vendor-independent profiles; this
/// type is the boundary between "what Apple reported" and "what the runtime
/// can forward". It is deliberately a plain value: no framework objects, so
/// mapping and diagnostics can be tested without hardware.
public struct ControllerSnapshot: Sendable, Equatable {
    public struct Stick: Sendable, Equatable {
        public var x: Float
        public var y: Float

        public init(x: Float, y: Float) {
            self.x = x
            self.y = y
        }
    }

    /// Buttons named the way an Xbox pad names them, because that is the
    /// vocabulary the Windows side of the runtime uses.
    public enum Button: String, CaseIterable, Sendable {
        case a, b, x, y
        case menu, view
        case leftBumper, rightBumper
        case leftStick, rightStick
        case up, down, left, right
    }

    public let deviceID: String
    public let name: String
    public let category: String
    public let playerIndex: Int
    public let buttons: Set<Button>
    public let leftStick: Stick
    public let rightStick: Stick
    public let leftTrigger: Float
    public let rightTrigger: Float
    /// When the underlying reading was taken. A stale timestamp is a fact the
    /// diagnostics can show instead of presenting an old pad as live.
    public let timestamp: Date

    public init(deviceID: String,
                name: String,
                category: String,
                playerIndex: Int,
                buttons: Set<Button>,
                leftStick: Stick,
                rightStick: Stick,
                leftTrigger: Float,
                rightTrigger: Float,
                timestamp: Date) {
        self.deviceID = deviceID
        self.name = name
        self.category = category
        self.playerIndex = playerIndex
        self.buttons = buttons
        self.leftStick = leftStick
        self.rightStick = rightStick
        self.leftTrigger = leftTrigger
        self.rightTrigger = rightTrigger
        self.timestamp = timestamp
    }

    public var isIdle: Bool {
        buttons.isEmpty
            && leftStick == Stick(x: 0, y: 0) && rightStick == Stick(x: 0, y: 0)
            && leftTrigger == 0 && rightTrigger == 0
    }
}

/// A vendor-independent reading, before it becomes a `ControllerSnapshot`.
/// The GameController adapter fills this; tests build it directly.
public struct ControllerReading: Sendable, Equatable {
    public var name: String
    public var category: String
    public var playerIndex: Int
    public var buttons: Set<ControllerSnapshot.Button>
    public var leftStickX: Float
    public var leftStickY: Float
    public var rightStickX: Float
    public var rightStickY: Float
    public var leftTrigger: Float
    public var rightTrigger: Float

    public init(name: String,
                category: String,
                playerIndex: Int,
                buttons: Set<ControllerSnapshot.Button> = [],
                leftStickX: Float = 0, leftStickY: Float = 0,
                rightStickX: Float = 0, rightStickY: Float = 0,
                leftTrigger: Float = 0, rightTrigger: Float = 0) {
        self.name = name
        self.category = category
        self.playerIndex = playerIndex
        self.buttons = buttons
        self.leftStickX = leftStickX
        self.leftStickY = leftStickY
        self.rightStickX = rightStickX
        self.rightStickY = rightStickY
        self.leftTrigger = leftTrigger
        self.rightTrigger = rightTrigger
    }
}

/// Turns a raw reading into the snapshot the rest of Napoleon uses.
public enum ControllerMapping {
    /// Sticks below this magnitude are treated as centred. Chosen for an Xbox
    /// pad: it is the same 0.2 figure Apple documents for its own dead-zone
    /// guidance and it keeps menu navigation from drifting.
    public static let stickDeadZone: Float = 0.18
    /// Triggers need more travel before they count as pressed.
    public static let triggerDeadZone: Float = 0.08

    public static func snapshot(_ reading: ControllerReading,
                                deviceID: String,
                                now: Date = Date()) -> ControllerSnapshot {
        ControllerSnapshot(deviceID: deviceID,
                           name: reading.name,
                           category: reading.category,
                           playerIndex: reading.playerIndex,
                           buttons: reading.buttons,
                           leftStick: stick(reading.leftStickX, reading.leftStickY),
                           rightStick: stick(reading.rightStickX, reading.rightStickY),
                           leftTrigger: trigger(reading.leftTrigger),
                           rightTrigger: trigger(reading.rightTrigger),
                           timestamp: now)
    }

    public static func stick(_ x: Float, _ y: Float) -> ControllerSnapshot.Stick {
        let magnitude = (x * x + y * y).squareRoot()
        guard magnitude > stickDeadZone else { return .init(x: 0, y: 0) }
        return .init(x: clamp(x), y: clamp(y))
    }

    public static func trigger(_ value: Float) -> Float {
        let clamped = clamp(value)
        return clamped < triggerDeadZone ? 0 : clamped
    }

    private static func clamp(_ value: Float) -> Float {
        guard value.isFinite else { return 0 }
        return min(max(value, -1), 1)
    }
}
/// One stage of the Xbox controller pipeline (§7).
public enum ControllerStageID: String, Sendable, CaseIterable {
    /// macOS sees the device at all.
    case systemDetection
    /// Napoleon observed the device and holds a reading.
    case napoleonDiscovery
    /// Napoleon attached handlers and took a player index.
    case ownership
    /// The runtime received a reading from this Mac.
    case runtimeReception
    /// A Windows-side interface (XInput/GameInput) exists for the title.
    case windowsInterface
    /// The title itself reacted to the input.
    case gameInputConfirmed

    public var title: String {
        switch self {
        case .systemDetection: return "macOS detects a controller"
        case .napoleonDiscovery: return "Napoleon discovers the device"
        case .ownership: return "Ownership is established"
        case .runtimeReception: return "The runtime receives input"
        case .windowsInterface: return "A Windows-side interface exists"
        case .gameInputConfirmed: return "The title reacts to input"
        }
    }

    /// Stages 1–3 are observable from macOS. Stages 4–6 need runtime evidence.
    public var isObservableLocally: Bool {
        switch self {
        case .systemDetection, .napoleonDiscovery, .ownership: return true
        case .runtimeReception, .windowsInterface, .gameInputConfirmed: return false
        }
    }
}

public enum ControllerStageStatus: String, Sendable, Equatable {
    case verified
    case unavailable
    case unverified

    public var label: String {
        switch self {
        case .verified: return "Verified"
        case .unavailable: return "Unavailable"
        case .unverified: return "Unverified"
        }
    }
}

public struct ControllerStage: Sendable, Equatable {
    public let id: ControllerStageID
    public let status: ControllerStageStatus
    public let detail: String

    public init(id: ControllerStageID, status: ControllerStageStatus, detail: String) {
        self.id = id
        self.status = status
        self.detail = detail
    }
}

public struct ControllerDiagnostics: Sendable, Equatable {
    public let stages: [ControllerStage]
    public let snapshots: [ControllerSnapshot]
    public let capturedAt: Date

    public init(stages: [ControllerStage], snapshots: [ControllerSnapshot], capturedAt: Date) {
        self.stages = stages
        self.snapshots = snapshots
        self.capturedAt = capturedAt
    }

    public func stage(_ id: ControllerStageID) -> ControllerStage? {
        stages.first { $0.id == id }
    }

    /// Verified only when every stage is verified. Anything less is said as
    /// the first stage that is not: this value is never optimistic.
    public var isFullyVerified: Bool {
        !stages.isEmpty && stages.allSatisfy { $0.status == .verified }
    }

    public var headline: String {
        if let missing = stages.first(where: { $0.status != .verified }) {
            return "Controller pipeline stops at: " + missing.id.title.lowercased()
                + " (" + missing.status.label.lowercased() + ")."
        }
        return "Every controller stage is verified."
    }
}