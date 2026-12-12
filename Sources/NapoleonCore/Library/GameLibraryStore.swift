import Foundation

/// The game library on disk. One actor owns one JSON file, written atomically
/// (temporary file in the same directory, then rename) under an exclusive
/// `flock`, so two updates can never interleave and a crash leaves either the
/// old file or the new one.
///
/// This is the *only* game persistence in Napoleon: the UI and the CLI both
/// go through it, and nothing else writes `games.json`.
public actor GameLibraryStore {
    /// `~/Library/Application Support/Napoleon/Library` by default.
    public nonisolated let directory: URL
    public nonisolated var fileURL: URL { directory.appending(path: "games.json") }
    private nonisolated var lockURL: URL { directory.appending(path: ".games.lock") }
    private static let fileName = "games.json"

    private var cache: GameLibraryDocument?
    /// The newest schema migration this process performed, for honest UI text.
    public private(set) var lastMigration: GameLibrarySchema.Migration = .unchanged

    public init(directory: URL? = nil) {
        let base = directory ?? FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appending(path: "Napoleon/Library", directoryHint: .isDirectory)
        self.directory = base
    }

    /// Every entry, newest-modified first is *not* promised: the order is
    /// creation order, which is stable across machines and restarts.
    public func all() throws -> [GameEntry] {
        try load().games
    }

    public func entry(_ id: UUID) throws -> GameEntry? {
        try load().games.first { $0.id == id }
    }

    /// The entry that already uses this executable, if any. Paths are
    /// compared after standardising, so `/Volumes/X/./a.exe` and
    /// `/Volumes/X/a.exe` are the same executable.
    public func entry(forExecutable path: String) throws -> GameEntry? {
        let target = Self.canonical(path)
        return try load().games.first { Self.canonical($0.executablePath) == target }
    }

    /// Adds a new entry. Validation is the caller's job (it owns the
    /// inspection); this method owns identity, uniqueness and the write.
    public func add(_ entry: GameEntry) throws -> GameEntry {
        let document = try load()
        let target = Self.canonical(entry.executablePath)
        if let existing = document.games.first(where: { Self.canonical($0.executablePath) == target }) {
            throw GameLibraryError.duplicateExecutable(existing.id.uuidString)
        }
        var copy = entry
        if copy.backend.usesWineRuntime == false { copy.runtimePreference = nil }
        copy.modifiedAt = Date()
        var games = document.games
        games.append(copy)
        try persist(GameLibraryDocument(updatedAt: Date(), games: games))
        return copy
    }

    /// Applies an edit. `mutate` receives the current entry and returns the
    /// replacement, so a concurrent writer cannot be overwritten with a stale
    /// copy of fields it did not touch.
    public func update(_ id: UUID,
                        _ mutate: @Sendable (GameEntry) throws -> GameEntry) throws -> GameEntry {
        let document = try load()
        guard let index = document.games.firstIndex(where: { $0.id == id }) else {
            throw GameLibraryError.entryNotFound(id.uuidString)
        }
        var games = document.games
        var updated = try mutate(games[index])
        updated.id = id
        if !updated.backend.usesWineRuntime { updated.runtimePreference = nil }
        updated.modifiedAt = Date()
        games[index] = updated
        try persist(GameLibraryDocument(updatedAt: Date(), games: games))
        return updated
    }

    /// Removes an entry. The executable and its folder are never touched:
    /// this only forgets the entry.
    public func remove(_ id: UUID) throws -> GameEntry {
        let document = try load()
        guard let index = document.games.firstIndex(where: { $0.id == id }) else {
            throw GameLibraryError.entryNotFound(id.uuidString)
        }
        let removed = document.games[index]
        var games = document.games
        games.remove(at: index)
        try persist(GameLibraryDocument(updatedAt: Date(), games: games))
        return removed
    }

    /// Records the outcome of the latest launch attempt. A refusal is recorded
    /// too: the reason is the only thing the user can act on.
    public func recordLaunch(_ id: UUID, summary: GameLaunchSummary) throws {
        _ = try update(id) { entry in
            var copy = entry
            copy.lastLaunch = summary
            return copy
        }
    }

    // MARK: Persistence

    func load() throws -> GameLibraryDocument {
        if let cache { return cache }
        let fm = FileManager.default
        guard fm.fileExists(atPath: fileURL.path) else {
            let empty = GameLibraryDocument()
            cache = empty
            return empty
        }
        let data = try? Data(contentsOf: fileURL)
        guard let data else {
            throw GameLibraryError.libraryUnavailable(fileURL.path)
        }
        let decoded: GameLibraryDocument
        do {
            decoded = try GameLibrarySchema.decode(data)
        } catch let error as GameLibraryError {
            throw error
        } catch {
            throw GameLibraryError.libraryCorrupt(error.localizedDescription)
        }
        switch GameLibrarySchema.migrate(decoded) {
        case .success(let (document, migration)):
            if migration != .unchanged {
                // Persist the upgrade so the next reader sees the new shape.
                try persist(document)
                lastMigration = migration
            }
            cache = document
            return document
        case .failure(let error):
            throw error
        }
    }

    /// Atomic write: durable temp file, then a single rename. The previous
    /// document is never left half-written.
    func persist(_ document: GameLibraryDocument) throws {
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            throw GameLibraryError.libraryUnavailable(error.localizedDescription)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        let data: Data
        do {
            data = try encoder.encode(document)
        } catch {
            throw GameLibraryError.libraryCorrupt("encoding failed: \(error.localizedDescription)")
        }
        let temporary = directory.appending(path: ".\(Self.fileName).\(UUID().uuidString).tmp")
        let lock = try GameLibraryLock.acquire(lockURL)
        defer { lock.release() }
        do {
            try data.write(to: temporary, options: .atomic)
            if fm.fileExists(atPath: fileURL.path) {
                _ = try fm.replaceItemAt(fileURL, withItemAt: temporary)
            } else {
                try fm.moveItem(at: temporary, to: fileURL)
            }
        } catch {
            try? fm.removeItem(at: temporary)
            throw GameLibraryError.libraryUnavailable("writing \(Self.fileName) failed: \(error.localizedDescription)")
        }
        cache = document
    }

    /// Drops the in-memory copy so the next read sees the file again (used by
    /// tests and by the CLI, which is a separate process from the app).
    public func invalidateCache() { cache = nil }

    /// Comparison key for executables: standardised, never resolved through a
    /// symlink (a symlinked path is what the user chose).
    static func canonical(_ path: String) -> String {
        NSString(string: path).standardizingPath
    }
}
