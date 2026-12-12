import Foundation

/// One line of `napoleon gdk …` output plus an exit code. Kept as a value so
/// the CLI stays testable and never terminates from inside the core layer.
public struct GDKCommandOutput: Sendable, Equatable {
    public let text: String
    public let exitCode: Int32

    public init(text: String, exitCode: Int32 = 0) {
        self.text = text
        self.exitCode = exitCode
    }

    public static func failure(_ text: String, code: Int32 = 1) -> GDKCommandOutput {
        GDKCommandOutput(text: text, exitCode: code)
    }
}

/// `napoleon gdk <status|diagnose>` — read-only Xbox GDK diagnostics.
///
/// §15.56 replaced the ordinary Wine runtime manager with this surface. It
/// reports what VIctory actually provides on disk; it never installs,
/// downloads, patches or launches anything, and it never claims a title is
/// playable. Ordinary Wine has no entry point here at all.
public struct XboxGDKCommand: Sendable {
    public enum Action: Sendable, Equatable {
        case status
        case diagnose
        case help
        case unknown(String)

        public var name: String {
            switch self {
            case .status: return "status"
            case .diagnose: return "diagnose"
            case .help: return "help"
            case .unknown(let raw): return raw
            }
        }
    }

    public let action: Action
    public let json: Bool

    public init(action: Action, json: Bool = false) {
        self.action = action
        self.json = json
    }

    public static func parse(_ arguments: [String]) -> XboxGDKCommand {
        var json = false
        var action: Action = .status
        for argument in arguments {
            switch argument {
            case "--json": json = true
            case "--help", "-h": action = .help
            default:
                if argument.hasPrefix("-") { continue }
                action = Action(rawValue: argument)
            }
        }
        return XboxGDKCommand(action: action, json: json)
    }

    public static let usage = """
Usage: napoleon gdk [status|diagnose] [--json]

  status     Whether the Xbox GDK backend can execute here, and why not.
  diagnose   Extra detail: every VIctory component and the detected paths.
  --json     Machine-readable output (schema napoleon.gdk.status/1).

Xbox GDK execution is provided by the external VIctory project. Ordinary
Wine is not part of Napoleon and cannot be installed through it.
"""

    @MainActor
    public static func run(_ command: XboxGDKCommand) async -> GDKCommandOutput {
        switch command.action {
        case .help:
            return GDKCommandOutput(text: usage)
        case .unknown(let raw):
            return GDKCommandOutput.failure("Unknown gdk subcommand \"\(raw)\".\n\n\(usage)", code: 64)
        case .status, .diagnose:
            let report = await XboxGDKReport.collect()
            if command.json {
                return GDKCommandOutput(text: report.jsonString())
            }
            return GDKCommandOutput(text: report.text(detailed: command.action == .diagnose))
        }
    }
}

extension XboxGDKCommand.Action {
    init(rawValue value: String) {
        switch value {
        case "status": self = .status
        case "diagnose", "diagnostics": self = .diagnose
        case "help": self = .help
        default: self = .unknown(value)
        }
    }
}