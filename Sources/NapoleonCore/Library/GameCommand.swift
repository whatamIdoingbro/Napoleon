import Foundation

/// Parsed form of `napoleon game <subcommand>`. Parsing follows the `runtime`
/// command exactly: unknown options are errors (exit 64), never ignored.
public struct GameCommand: Sendable, Equatable {
    public enum Action: Sendable, Equatable {
        case add
        case list
        case inspect
        case configure
        case remove
        /// Build the launch plan without starting anything.
        case resolve
        case help
        case unknown(String)
    }

    public let action: Action
    public let target: String?
    public let executablePath: String?
    public let backend: GameBackendChoice?
    public let json: Bool
    public let libraryPath: String?
    /// Add/configure fields, already parsed into the model's vocabulary.
    public let name: String?
    public let runtimePreference: String??
    public let workingDirectory: String?
    public let launchArguments: [String]?
    public let environmentOverrides: [String: String]?
    public let notes: String?
    /// `configure --clear-runtime` / `configure --auto-runtime`.
    public let clearRuntimePreference: Bool
    /// `add --register`: store the profile even though its volume is not
    /// mounted right now. Refused when the storage is reachable.
    public let registerOnly: Bool
    public let parseError: String?

    public init(action: Action,
                target: String? = nil,
                executablePath: String? = nil,
                backend: GameBackendChoice? = nil,
                json: Bool = false,
                libraryPath: String? = nil,
                name: String? = nil,
                runtimePreference: String?? = nil,
                workingDirectory: String? = nil,
                launchArguments: [String]? = nil,
                environmentOverrides: [String: String]? = nil,
                notes: String? = nil,
                clearRuntimePreference: Bool = false,
                registerOnly: Bool = false,
                parseError: String? = nil) {
        self.action = action
        self.target = target
        self.executablePath = executablePath
        self.backend = backend
        self.json = json
        self.libraryPath = libraryPath
        self.name = name
        self.runtimePreference = runtimePreference
        self.workingDirectory = workingDirectory
        self.launchArguments = launchArguments
        self.environmentOverrides = environmentOverrides
        self.notes = notes
        self.clearRuntimePreference = clearRuntimePreference
        self.registerOnly = registerOnly
        self.parseError = parseError
    }

    /// Arguments *after* the leading `game` token.
    public static func parse(_ arguments: [String]) -> GameCommand {
        var positionals: [String] = []
        var json = false
        var libraryPath: String?
        var executablePath: String?
        var backend: GameBackendChoice?
        var name: String?
        var runtimePreference: String??
        var workingDirectory: String?
        var launchArguments: [String]?
        var environmentOverrides: [String: String]?
        var notes: String?
        var clearedRuntime = false
        var registerOnly = false
        var parseError: String?
        var index = 0

        func value(_ option: String) -> String? {
            guard index < arguments.count else {
                parseError = option + " requires a value"
                return nil
            }
            let raw = arguments[index]
            index += 1
            return raw
        }

        while index < arguments.count {
            let argument = arguments[index]
            index += 1
            switch argument {
            case "--json":
                json = true
            case "--library":
                libraryPath = value(argument)
            case "--exe", "--executable":
                executablePath = value(argument)
            case "--backend":
                guard let raw = value(argument) else { continue }
                guard let parsed = Self.backend(from: raw) else {
                    parseError = "Unknown backend \"" + raw + "\"; expected native or xbox-gdk"
                    continue
                }
                backend = parsed
            case "--name":
                name = value(argument)
            case "--runtime":
                let raw = value(argument)
                runtimePreference = raw.map { $0 }
            case "--auto-runtime", "--clear-runtime":
                clearedRuntime = true
            case "--register":
                registerOnly = true
            case "--working-directory", "--cwd":
                workingDirectory = value(argument)
            case "--args":
                guard let raw = value(argument) else { continue }
                launchArguments = ArgumentSplitter.split(raw)
            case "--env":
                guard let raw = value(argument) else { continue }
                guard let pair = EnvironmentPair.parse(raw) else {
                    parseError = "--env expects NAME=VALUE, got \"" + raw + "\""
                    continue
                }
                environmentOverrides = (environmentOverrides ?? [:]).merging(pair) { _, new in new }
            case "--notes":
                notes = value(argument)
            case "--help", "-h":
                return GameCommand(action: .help, parseError: parseError)
            default:
                if argument.hasPrefix("-") {
                    parseError = "Unknown option " + argument
                } else {
                    positionals.append(argument)
                }
            }
        }
        if clearedRuntime {
            if let chosen = runtimePreference, chosen != nil {
                parseError = parseError ?? "--runtime and --auto-runtime are mutually exclusive"
            }
            runtimePreference = .some(nil)
        }
        guard let verb = positionals.first else {
            return GameCommand(action: .help, json: json, libraryPath: libraryPath, parseError: parseError)
        }
        let rest = positionals.dropFirst().map { $0 }
        let action: Action
        var target: String?
        switch verb {
        case "add": action = .add
        case "list": action = .list
        case "inspect": action = .inspect
        case "configure": action = .configure
        case "remove", "delete": action = .remove
        case "resolve": action = .resolve
        default: action = .unknown(verb)
        }
        switch action {
        case .add, .list:
            if !rest.isEmpty { parseError = parseError ?? "Unexpected argument " + rest.joined(separator: " ") }
        case .inspect, .configure, .remove, .resolve:
            target = rest.first
            if rest.count > 1 { parseError = parseError ?? "Too many arguments: " + rest.dropFirst().joined(separator: " ") }
            if target == nil { parseError = parseError ?? "A game ID is required; run `napoleon game list` first." }
        case .help, .unknown:
            break
        }
        if action == .add {
            if executablePath == nil { parseError = parseError ?? "game add requires --exe <path>" }
            if backend == nil { parseError = parseError ?? "game add requires --backend native|xbox-gdk" }
        } else if executablePath != nil {
            parseError = parseError ?? "--exe only applies to `game add`"
        }
        if action != .configure && clearedRuntime {
            parseError = parseError ?? "--auto-runtime only applies to `game configure`"
        }
        if action != .add && registerOnly {
            parseError = parseError ?? "--register only applies to `game add`"
        }
        return GameCommand(action: action,
                           target: target,
                           executablePath: executablePath,
                           backend: backend,
                           json: json,
                           libraryPath: libraryPath,
                           name: name,
                           runtimePreference: runtimePreference,
                           workingDirectory: workingDirectory,
                           launchArguments: launchArguments,
                           environmentOverrides: environmentOverrides,
                           notes: notes,
                           clearRuntimePreference: clearedRuntime,
                           registerOnly: registerOnly,
                           parseError: parseError)
    }

    static func backend(from raw: String) -> GameBackendChoice? {
        switch raw.lowercased() {
        case "xbox-gdk", "xboxgdk", "gdk": return .xboxGDK
        case "native": return .native
        default: return nil
        }
    }

    public static let usage = """
    Usage: napoleon game <command> [options]

      add --exe <path> --backend <xbox-gdk|native>  Add an executable
                                 [--register] when its volume is not mounted
      list                                        Every saved game and its state
      inspect <game-id>                           One game, with PE facts and resolution
      configure <game-id> [options]               Edit launch settings
      remove <game-id>                            Forget the game (the file is kept)
      resolve <game-id>                           What a launch would use, without running it

    Options:
      --name <text>              Display name (default: the file name)
      --runtime, --auto-runtime  Removed: Napoleon manages no Wine runtime
      --working-directory <path> Folder a launch starts in (default: the exe folder)
      --args "<a b c>"           Launch arguments, split on whitespace
      --env NAME=VALUE           Environment override (repeatable)
      --notes <text>             Free-form note shown with the game
      --library <path>           Override the game library directory
      --json                     Machine-readable output

    `resolve` never starts a game. `remove` never deletes an executable.
    """

    public var helpOutput: GameCommandOutput {
        GameCommandOutput(text: Self.usage)
    }
}
