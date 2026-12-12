import XCTest
import Foundation
@testable import NapoleonCore

/// Schema handling for the library file: an older file is upgraded, a newer
/// one is refused rather than half-understood, and a damaged one is never
/// silently replaced with an empty library.
final class GameLibraryMigrationTests: XCTestCase {
    private var directory: URL!
    private var gamesDirectory: URL!

    override func setUpWithError() throws {
        directory = try GameFixtures.makeTemporaryDirectory("migration")
        gamesDirectory = directory.appendingPathComponent("Games", isDirectory: true)
        try FileManager.default.createDirectory(at: gamesDirectory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    private func makeEntry(named name: String,
                            createdAt: Date = Date(),
                            backend: GameBackendChoice = .xboxGDK) throws -> GameEntry {
        let url = try GameFixtures.writeExecutable(named: name + ".exe", in: gamesDirectory)
        let inspection = ExecutableInspector.inspect(url)
        return GameEntry(displayName: name,
                         executablePath: inspection.path,
                         executableFileName: inspection.fileName,
                         peMachine: inspection.machine,
                         detectedFormat: inspection.format.rawValue,
                         detectedArchitecture: inspection.architectureLabel,
                         peFormat: inspection.peFormat,
                         windowsArchs: inspection.windowsArchs,
                         backend: backend,
                         createdAt: createdAt,
                         modifiedAt: createdAt)
    }

    // MARK: Migration

    func testCurrentSchemaIsUnchanged() throws {
        let entry = try makeEntry(named: "A")
        let document = GameLibraryDocument(games: [entry])
        switch GameLibrarySchema.migrate(document) {
        case .success((let migrated, let migration)):
            XCTAssertEqual(migration, .unchanged)
            XCTAssertEqual(migrated.schemaVersion, GameLibraryDocument.currentSchemaVersion)
            XCTAssertEqual(migrated.games.map { $0.id }, [entry.id])
        case .failure(let error):
            XCTFail("Current schema must not fail: \(error)")
        }
    }

    func testOlderSchemaIsUpgradedInPlace() throws {
        let created = Date(timeIntervalSince1970: 1_700_000_000)
        var entry = try makeEntry(named: "Legacy", createdAt: created)
        entry.modifiedAt = Date(timeIntervalSince1970: 1_600_000_000) // earlier: a schema-0 artefact
        let document = GameLibraryDocument(schemaVersion: 0, games: [entry])
        switch GameLibrarySchema.migrate(document) {
        case .success((let migrated, let migration)):
            XCTAssertEqual(migration, .upgraded(from: 0, to: 1))
            XCTAssertEqual(migrated.schemaVersion, 1)
            XCTAssertEqual(migrated.games.first?.id, entry.id)
            XCTAssertEqual(migrated.games.first?.modifiedAt, created,
                           "A schema-0 entry with an earlier modified date is corrected")
        case .failure(let error):
            XCTFail("Schema 0 must migrate, not fail: \(error)")
        }
    }

    func testNewerSchemaIsRefused() throws {
        let document = GameLibraryDocument(schemaVersion: GameLibraryDocument.currentSchemaVersion + 1,
                                           games: [])
        switch GameLibrarySchema.migrate(document) {
        case .success:
            XCTFail("A newer schema must be refused, never partly understood")
        case .failure(let error):
            XCTAssertEqual(error.code, "library-corrupt")
        }
    }

    // MARK: Decoding

    func testDecodesVersionedDocument() throws {
        let entry = try makeEntry(named: "Saved")
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(GameLibraryDocument(games: [entry]))
        let decoded = try GameLibrarySchema.decode(data)
        XCTAssertEqual(decoded.games.map { $0.id }, [entry.id])
    }

    func testDecodesLegacyDocumentWithoutSchemaVersion() throws {
        let entry = try makeEntry(named: "Old")
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let full = try encoder.encode(GameLibraryDocument(games: [entry]))
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: full) as? [String: Any])
        object.removeValue(forKey: "schemaVersion")
        let legacy = try JSONSerialization.data(withJSONObject: object)
        let decoded = try GameLibrarySchema.decode(legacy)
        XCTAssertEqual(decoded.schemaVersion, 0, "...so the store knows to migrate it")
        XCTAssertEqual(decoded.games.map { $0.id }, [entry.id])
    }

    func testDamagedFileIsAnError() {
        do {
            _ = try GameLibrarySchema.decode(Data("{ not json".utf8))
            XCTFail("A damaged file must raise")
        } catch let error as GameLibraryError {
            XCTAssertEqual(error.code, "library-corrupt")
        } catch {
            XCTFail("Unexpected error type: \(error)")
        }
    }

    // MARK: Through the store

    func testStoreMigratesLegacyFileAndReportsIt() async throws {
        let storeDirectory = directory.appendingPathComponent("store", isDirectory: true)
        try FileManager.default.createDirectory(at: storeDirectory, withIntermediateDirectories: true)
        let entry = try makeEntry(named: "Legacy")
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let full = try encoder.encode(GameLibraryDocument(schemaVersion: 0, games: [entry]))
        try full.write(to: storeDirectory.appendingPathComponent("games.json"))

        let store = GameLibraryStore(directory: storeDirectory)
        let games = try await store.all()
        XCTAssertEqual(games.map { $0.id }, [entry.id])
        let migration = await store.lastMigration
        XCTAssertEqual(migration, .upgraded(from: 0, to: 1))

        // The upgraded file is written back in the current schema.
        let rewritten = try Data(contentsOf: storeDirectory.appendingPathComponent("games.json"))
        let document = try GameLibrarySchema.decode(rewritten)
        XCTAssertEqual(document.schemaVersion, GameLibraryDocument.currentSchemaVersion)
    }

    func testStoreReportsANewerFileInsteadOfOverwritingIt() async throws {
        let storeDirectory = directory.appendingPathComponent("store-newer", isDirectory: true)
        try FileManager.default.createDirectory(at: storeDirectory, withIntermediateDirectories: true)
        let future = GameLibraryDocument(schemaVersion: 99, games: [])
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let original = try encoder.encode(future)
        try original.write(to: storeDirectory.appendingPathComponent("games.json"))

        let store = GameLibraryStore(directory: storeDirectory)
        do {
            _ = try await store.all()
            XCTFail("A future schema must be refused")
        } catch let error as GameLibraryError {
            XCTAssertEqual(error.code, "library-corrupt")
        }
        let untouched = try Data(contentsOf: storeDirectory.appendingPathComponent("games.json"))
        XCTAssertEqual(untouched, original, "Refusing must never rewrite the file")
    }
}