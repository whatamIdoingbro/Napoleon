import XCTest
import Foundation
@testable import NapoleonCore

/// The game library on disk: identity, atomic updates, refusals, migration
/// and — critically — removal that never touches the executable.
final class GameLibraryStoreTests: XCTestCase {
    private var directory: URL!
    private var gamesDirectory: URL!
    private var store: GameLibraryStore!
    private var service: GameLibraryService!

    override func setUpWithError() throws {
        directory = try GameFixtures.makeTemporaryDirectory("library")
        gamesDirectory = directory.appendingPathComponent("Games", isDirectory: true)
        try FileManager.default.createDirectory(at: gamesDirectory, withIntermediateDirectories: true)
        store = GameLibraryStore(directory: directory.appendingPathComponent("store", isDirectory: true))
        service = GameLibraryService(store: store)
    }

    override func tearDownWithError() throws {
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    private func addFixture(named name: String = "Fixture Game.exe",
                            backend: GameBackendChoice = .xboxGDK,
                            runtimePreference: String? = nil) async throws -> GameEntry {
        let url = gamesDirectory.appendingPathComponent(name)
        if backend == .native {
            // Native execution needs a Mach-O image, not a Windows PE.
            var header = Data(repeating: 0, count: 32)
            header[0] = 0xCF; header[1] = 0xFA; header[2] = 0xED; header[3] = 0xFE
            GameFixtures.put(UInt32(0x0100000C), at: 4, in: &header)
            GameFixtures.put(UInt32(2), at: 12, in: &header)
            try header.write(to: url)
        } else {
            try GameFixtures.writeExecutable(named: name, in: gamesDirectory)
        }
        return try await service.add(executablePath: url.path,
                                     backend: backend,
                                     runtimePreference: runtimePreference,
                                     launchArguments: ["-windowed", "1440x900"],
                                     environmentOverrides: ["SESSION_TOKEN": "secret"],
                                     notes: "fixture")
    }

    // MARK: Identity and round trip

    func testAddAssignsStableIdentityAndMetadata() async throws {
        let entry = try await addFixture()
        XCTAssertEqual(entry.backend, .xboxGDK)
        XCTAssertEqual(entry.displayName, "Fixture Game")
        XCTAssertEqual(entry.executableFileName, "Fixture Game.exe")
        XCTAssertEqual(entry.detectedFormat, "peX64")
        XCTAssertEqual(entry.peFormat, "PE32+")
        XCTAssertEqual(entry.detectedArchitecture, "x86-64")
        XCTAssertEqual(entry.launchArguments, ["-windowed", "1440x900"])
        XCTAssertEqual(entry.environmentOverrides, ["SESSION_TOKEN": "secret"])
        XCTAssertEqual(entry.notes, "fixture")
        XCTAssertNil(entry.lastLaunch)
        let reloaded = try await service.game(entry.id)
        XCTAssertEqual(reloaded.id, entry.id)
        XCTAssertEqual(reloaded.executablePath, entry.executablePath)
        XCTAssertEqual(reloaded.createdAt.timeIntervalSince1970,
                       entry.createdAt.timeIntervalSince1970,
                       accuracy: 0.001)
    }

    func testIdentitySurvivesReload() async throws {
        let entry = try await addFixture()
        // A brand-new store actor over the same directory is a restart.
        let reopened = GameLibraryService(store: GameLibraryStore(directory: store.directory))
        let games = try await reopened.games()
        XCTAssertEqual(games.map { $0.id }, [entry.id])
    }

    func testDuplicateExecutableIsRefused() async throws {
        _ = try await addFixture()
        do {
            _ = try await addFixture()
            XCTFail("A second entry for the same executable must be refused")
        } catch let error as GameLibraryError {
            XCTAssertEqual(error.code, "duplicate-executable")
        }
    }

    func testPathStandardisationDetectsTheSameFile() async throws {
        let entry = try await addFixture(named: "Standard.exe")
        let odd = (gamesDirectory.path as NSString).appendingPathComponent("./Standard.exe")
        do {
            _ = try await service.add(executablePath: odd, backend: .xboxGDK)
            XCTFail("A differently spelled path to the same file must be refused")
        } catch let error as GameLibraryError {
            XCTAssertEqual(error.code, "duplicate-executable")
            XCTAssertTrue(error.errorDescription?.contains(entry.id.uuidString) ?? false)
        }
    }

    // MARK: Validation before writing

    func testMissingExecutableCannotBeAdded() async throws {
        do {
            _ = try await service.add(executablePath: directory.appendingPathComponent("Nope.exe").path,
                                      backend: .xboxGDK)
            XCTFail("An absent executable must not be saved")
        } catch let error as GameLibraryError {
            XCTAssertEqual(error.code, "invalid-executable")
        }
        let saved = try await service.games()
        XCTAssertEqual(saved.count, 0)
    }

    func testNonWindowsFileCannotBeAddedAsGDKGame() async throws {
        let url = directory.appendingPathComponent("readme.exe")
        try Data("plain text".utf8).write(to: url)
        do {
            _ = try await service.add(executablePath: url.path, backend: .xboxGDK)
            XCTFail("A non-PE file must not be saved as an Xbox GDK game")
        } catch let error as GameLibraryError {
            XCTAssertEqual(error.code, "invalid-executable")
        }
    }

    func testEmptyDisplayNameIsRefused() async throws {
        let entry = try await addFixture()
        do {
            _ = try await service.configure(entry.id, displayName: "   ")
            XCTFail("An empty name must be refused")
        } catch let error as GameLibraryError {
            XCTAssertEqual(error.code, "invalid-display-name")
        }
        let stored = try await service.game(entry.id)
        XCTAssertEqual(stored.displayName, entry.displayName)
    }

    func testConfigureOnlyChangesTheFieldsItIsGiven() async throws {
        let entry = try await addFixture()
        let before = try await service.game(entry.id)
        let updated = try await service.configure(entry.id, displayName: "Renamed")
        XCTAssertEqual(updated.displayName, "Renamed")
        XCTAssertEqual(updated.launchArguments, before.launchArguments)
        XCTAssertEqual(updated.environmentOverrides, before.environmentOverrides)
        XCTAssertEqual(updated.executablePath, before.executablePath)
        XCTAssertEqual(updated.createdAt.timeIntervalSince1970,
                       before.createdAt.timeIntervalSince1970,
                       accuracy: 0.001)
        XCTAssertGreaterThan(updated.modifiedAt, before.modifiedAt)
    }

    // MARK: Removal

    func testRemovalNeverTouchesTheExecutable() async throws {
        let entry = try await addFixture()
        let url = entry.executableURL
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        let removed = try await service.remove(entry.id)
        XCTAssertEqual(removed.id, entry.id)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path),
                      "Removing a library entry must never delete the executable")
        let afterRemoval = try await service.games()
        XCTAssertEqual(afterRemoval.count, 0)
        do {
            _ = try await service.game(entry.id)
            XCTFail("A removed entry must be gone")
        } catch let error as GameLibraryError {
            XCTAssertEqual(error.code, "game-not-found")
        }
    }

    func testRemovalKeepsTheSiblingFilesOfTheGameFolder() async throws {
        let entry = try await addFixture()
        let sibling = gamesDirectory.appendingPathComponent("save.dat")
        try Data("save".utf8).write(to: sibling)
        _ = try await service.remove(entry.id)
        XCTAssertTrue(FileManager.default.fileExists(atPath: sibling.path))
    }

    func testRemovingOneEntryLeavesTheOthers() async throws {
        let first = try await addFixture(named: "One.exe")
        let second = try await addFixture(named: "Two.exe")
        _ = try await service.remove(first.id)
        let remaining = try await service.games()
        XCTAssertEqual(remaining.map { $0.id }, [second.id])
    }

    // MARK: Missing and disconnecting volumes

    func testMissingExecutableDoesNotBreakTheLibrary() async throws {
        let entry = try await addFixture()
        try FileManager.default.removeItem(at: entry.executableURL)
        let games = try await service.games()
        XCTAssertEqual(games.count, 1, "The record survives its executable disappearing")
        let plan = await service.plan(for: games[0],
                                      backends: GameFixtures.backends())
        XCTAssertFalse(plan.isPreparable)
        guard case .executableMissing = plan.blocker else {
            return XCTFail("Expected executableMissing, got \(String(describing: plan.blocker))")
        }
    }

    func testUnreadableRecordIsAnErrorNotACrash() async throws {
        try await addFixture()
        // A fresh store, so the damaged file is read from disk rather than
        // served from the cache the add just populated.
        try Data("\u{0}not json".utf8).write(to: store.fileURL)
        let reloaded = GameLibraryService(store: GameLibraryStore(directory: store.directory))
        do {
            _ = try await reloaded.games()
            XCTFail("A damaged file must be reported, not silently replaced")
        } catch let error as GameLibraryError {
            XCTAssertEqual(error.code, "library-corrupt")
        }
        // The damaged bytes are still there: nothing was overwritten with an
        // empty library.
        let bytes = try Data(contentsOf: store.fileURL)
        XCTAssertEqual(bytes, Data("\u{0}not json".utf8))
    }

    func testAtomicWriteLeavesNoTemporaryFilesBehind() async throws {
        _ = try await addFixture(named: "One.exe")
        _ = try await addFixture(named: "Two.exe")
        let names = try FileManager.default.contentsOfDirectory(atPath: store.directory.path)
        XCTAssertFalse(names.contains { $0.hasSuffix(".tmp") },
                       "Temporary files must be renamed into place, not left: \(names)")
        XCTAssertTrue(names.contains("games.json"))
    }

    // MARK: Backend identity

    func testGDKEntryStoresNoWineRuntimePreference() async throws {
        let entry = try await addFixture(backend: .xboxGDK,
                                         runtimePreference: "wine-9.0-stable-napoleon.1.abcdef12")
        XCTAssertNil(entry.runtimePreference,
                     "An Xbox GDK title must never carry an ordinary Wine runtime choice")
    }

    func testNoEntryStoresARuntimePreferenceEvenWhenOneIsPassed() async throws {
        let entry = try await addFixture(runtimePreference: "wine-9.0-stable-napoleon.1.abcdef12")
        XCTAssertNil(entry.runtimePreference,
                     "Napoleon manages no Wine runtime, so no entry may store a preference")
        let updated = try await service.configure(entry.id, backend: .xboxGDK)
        XCTAssertEqual(updated.backend, .xboxGDK)
        XCTAssertNil(updated.runtimePreference)
    }

    func testNativeAndGDKEntriesStayDistinct() async throws {
        let native = try await addFixture(named: "Native Title.exe", backend: .native)
        let gdk = try await addFixture(named: "GDK Title.exe", backend: .xboxGDK)
        XCTAssertEqual(native.backend.backendID, NativeMacBackend.backendID)
        XCTAssertEqual(gdk.backend.backendID, XboxGDKBackend.backendID)
        XCTAssertNotEqual(native.backend.backendID, gdk.backend.backendID)
        XCTAssertFalse(gdk.backend.usesWineRuntime)
    }

    // MARK: Secrets

    func testEnvironmentIsRedactedForDisplay() async throws {
        let entry = try await addFixture()
        let redacted = entry.redactedEnvironment
        XCTAssertEqual(redacted["SESSION_TOKEN"], LaunchEnvironmentRecord.redact("SESSION_TOKEN", "secret"))
        XCTAssertFalse(redacted.values.contains("secret"))
    }
}