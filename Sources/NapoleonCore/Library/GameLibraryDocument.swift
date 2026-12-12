import Foundation

/// Errors the game library raises. Every failure has a case; nothing is
/// reported as a bare bool.
public enum GameLibraryError: LocalizedError, Sendable, Equatable {
    case entryNotFound(String)
    case invalidExecutable(String)
    case invalidDisplayName(String)
    case invalidBackend(String)
    case invalidArgument(String)
    case duplicateExecutable(String)
    case libraryCorrupt(String)
    case libraryUnavailable(String)

    public var errorDescription: String? {
        switch self {
        case .entryNotFound(let id):
            return "No game with ID \(id) is saved in Napoleon's library."
        case .invalidExecutable(let detail):
            return "This executable cannot be added: \(detail)"
        case .invalidDisplayName(let detail):
            return "The display name is not usable: \(detail)"
        case .invalidBackend(let detail):
            return "The launch backend is not usable: \(detail)"
        case .invalidArgument(let detail):
            return "The launch configuration is invalid: \(detail)"
        case .duplicateExecutable(let id):
            return "A game already uses this executable (ID \(id)). Edit that entry instead of adding a second one."
        case .libraryCorrupt(let detail):
            return "The game library file is unreadable and was not overwritten: \(detail)"
        case .libraryUnavailable(let detail):
            return "The game library is unavailable: \(detail)"
        }
    }

    /// Stable codes so tests and the CLI never match on prose.
    public var code: String {
        switch self {
        case .entryNotFound: return "game-not-found"
        case .invalidExecutable: return "invalid-executable"
        case .invalidDisplayName: return "invalid-display-name"
        case .invalidBackend: return "invalid-backend"
        case .invalidArgument: return "invalid-configuration"
        case .duplicateExecutable: return "duplicate-executable"
        case .libraryCorrupt: return "library-corrupt"
        case .libraryUnavailable: return "library-unavailable"
        }
    }
}

/// The on-disk shape of the library. `schemaVersion` exists so a future field
/// can be added without guessing what an older file meant.
public struct GameLibraryDocument: Codable, Sendable, Equatable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var updatedAt: Date
    public var games: [GameEntry]

    public init(schemaVersion: Int = GameLibraryDocument.currentSchemaVersion,
                updatedAt: Date = Date(),
                games: [GameEntry] = []) {
        self.schemaVersion = schemaVersion
        self.updatedAt = updatedAt
        self.games = games
    }
}

/// Migrates a decoded document to the current schema. A newer file is refused
/// rather than partly understood; an older one is upgraded field by field.
public enum GameLibrarySchema {
    public enum Migration: Sendable, Equatable {
        case unchanged
        case upgraded(from: Int, to: Int)
        case unsupportedNewer(Int)
    }

    public static func migrate(_ document: GameLibraryDocument) -> Result<(GameLibraryDocument, Migration), GameLibraryError> {
        if document.schemaVersion > GameLibraryDocument.currentSchemaVersion {
            return .failure(.libraryCorrupt(
                "it was written by a newer Napoleon (schema \(document.schemaVersion) > \(GameLibraryDocument.currentSchemaVersion))"))
        }
        var migrated = document
        let from = document.schemaVersion
        if from < 1 {
            // Schema 0 is the implicit "no version field" shape: identical
            // fields, but dates were optional in the first drafts.
            migrated.games = document.games.map { entry in
                var copy = entry
                if copy.modifiedAt < copy.createdAt { copy.modifiedAt = copy.createdAt }
                return copy
            }
            migrated.schemaVersion = 1
        }
        migrated.games.sort { $0.createdAt == $1.createdAt
            ? $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending
            : $0.createdAt < $1.createdAt }
        if from == GameLibraryDocument.currentSchemaVersion {
            return .success((migrated, .unchanged))
        }
        return .success((migrated, .upgraded(from: from, to: GameLibraryDocument.currentSchemaVersion)))
    }

    /// Decodes either the versioned document or the pre-versioned one.
    public static func decode(_ data: Data) throws -> GameLibraryDocument {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let document = try? decoder.decode(GameLibraryDocument.self, from: data) {
            return document
        }
        // A file without `schemaVersion` is treated as schema 0.
        struct Legacy: Codable {
            var updatedAt: Date?
            var games: [GameEntry]
        }
        do {
            let legacy = try decoder.decode(Legacy.self, from: data)
            return GameLibraryDocument(schemaVersion: 0,
                                       updatedAt: legacy.updatedAt ?? Date(),
                                       games: legacy.games)
        } catch {
            throw GameLibraryError.libraryCorrupt(error.localizedDescription)
        }
    }
}
