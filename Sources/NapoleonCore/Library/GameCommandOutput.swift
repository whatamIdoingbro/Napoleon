import Foundation

/// The `napoleon game …` result: text plus exit code, exactly like the
/// `runtime` commands, so the CLI stays testable without terminating.
public struct GameCommandOutput: Sendable, Equatable {
    public let text: String
    public let exitCode: Int32

    public init(text: String, exitCode: Int32 = 0) {
        self.text = text
        self.exitCode = exitCode
    }

    public static func failure(_ text: String, code: Int32 = 1) -> GameCommandOutput {
        GameCommandOutput(text: text, exitCode: code)
    }
}

/// Splits a quoted argument string the way a shell would for simple cases:
/// whitespace separates, single and double quotes group. Backslash escapes are
/// deliberately not interpreted; an argument that needs one should be passed
/// by editing the entry rather than through a shell-shaped string.
public enum ArgumentSplitter {
    public static func split(_ raw: String) -> [String] {
        var result: [String] = []
        var current = ""
        var started = false
        var quote: Character?
        for character in raw {
            if let active = quote {
                if character == active { quote = nil } else { current.append(character) }
                continue
            }
            if character == "\"" || character == "'" {
                quote = character
                started = true
                continue
            }
            if character == " " || character == "\t" {
                if started { result.append(current); current = ""; started = false }
                continue
            }
            current.append(character)
            started = true
        }
        if started { result.append(current) }
        return result
    }
}

/// One `NAME=VALUE` environment override.
public enum EnvironmentPair {
    public static func parse(_ raw: String) -> [String: String]? {
        guard let separator = raw.firstIndex(of: "=") else { return nil }
        let name = raw[raw.startIndex..<separator]
        let value = raw[raw.index(after: separator)...]
        guard !name.isEmpty, !name.contains(" ") else { return nil }
        return [String(name): String(value)]
    }
}
