import XCTest
import Foundation
@testable import NapoleonCore

/// The plan is the one place that answers "what would a launch do now".
///
/// §15.56 removed ordinary Wine, so a plan depends only on the storage, the
/// executable, the saved configuration and the backend availability that is
/// passed in. Nothing here resolves or substitutes a runtime.
final class GameLaunchPlanTests: XCTestCase {
    private var directory: URL!
    private var gamesDirectory: URL!
    private var store: GameLibraryStore!
    private var service: GameLibraryService!

    override func setUpWithError() throws {
        directory = try GameFixtures.makeTemporaryDirectory("plan")
        gamesDirectory = directory.appendingPathComponent("Games", isDirectory: true)
        try FileManager.default.createDirectory(at: gamesDirectory, withIntermediateDirectories: true)
        store = GameLibraryStore(directory: directory.appendingPathComponent("store", isDirectory: true))
        service = GameLibraryService(store: store)
    }

    override func tearDownWithError() throws {
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    // MARK: Fixtures

    /// A structurally valid Mach-O 64-bit arm64 header: enough for the
    /// inspector to classify the file without executing it.
    private static func machOData() -> Data {
        var data = Data(repeating: 0, count: 32)
        data[0] = 0xCF; data[1] = 0xFA; data[2] = 0xED; data[3] = 0xFE
        GameFixtures.put(UInt32(0x0100000C), at: 4, in: &data)
        GameFixtures.put(UInt32(2), at: 12, in: &data)
        return data
    }

    @discardableResult
    private func addGame(named name: String = "Fixture Game.exe",
                         backend: GameBackendChoice = .xboxGDK,
                         machine: UInt16 = 0x8664,
                         workingDirectory: String? = nil,
                         arguments: [String] = [],
                         environment: [String: String] = [:]) async throws -> GameEntry {
        let url: URL
        if backend == .native {
            url = gamesDirectory.appendingPathComponent(name)
            try Self.machOData().write(to: url)
        } else {
            url = try GameFixtures.writeExecutable(named: name, machine: machine, in: gamesDirectory)
        }
        return try await service.add(executablePath: url.path,
                                     backend: backend,
                                     workingDirectory: workingDirectory ?? gamesDirectory.path,
                                     launchArguments: arguments,
                                     environmentOverrides: environment)
    }

    private func plan(_ entry: GameEntry,
                      backends: [BackendInfo] = GameFixtures.backends()) async -> GameLaunchPlan {
        await service.plan(for: entry, backends: backends)
    }

    // MARK: Conditions

    func testPlanExplainsItsConditions() async throws {
        let entry = try await addGame()
        let built = await plan(entry, backends: GameFixtures.backends(gdk: .ready))
        XCTAssertTrue(built.isPreparable, String(describing: built.blocker))
        XCTAssertTrue(built.conditions.contains { $0.hasPrefix("Inspected now:") }, built.conditions.joined(separator: " | "))
        XCTAssertTrue(built.conditions.contains { $0.hasPrefix("Backend ") })
        XCTAssertTrue(built.conditions.contains { $0.hasPrefix("Working directory:") })
    }

    func testArgumentsAndEnvironmentSurviveIntoThePlan() async throws {
        let entry = try await addGame(arguments: ["--flag", "value with spaces"],
                                      environment: ["A": "1"])
        let built = await plan(entry, backends: GameFixtures.backends(gdk: .ready))
        XCTAssertTrue(built.isPreparable, String(describing: built.blocker))
        XCTAssertTrue(built.conditions.contains { $0 == "Launch arguments: 2" })
        XCTAssertTrue(built.conditions.contains { $0 == "Environment overrides: A" })
    }

    func testBackendUnavailableBlocksThePlan() async throws {
        let entry = try await addGame()
        let built = await plan(entry, backends: GameFixtures.backends(gdk: .unavailable))
        XCTAssertFalse(built.isPreparable)
        guard case .backendUnavailable(let availability) = built.blocker else {
            return XCTFail("Expected backendUnavailable, got \(String(describing: built.blocker))")
        }
        XCTAssertEqual(availability.backendID, XboxGDKBackend.backendID)
        XCTAssertEqual(availability.readiness, .unavailable)
        XCTAssertNotNil(availability.legacyDependency,
                        "The GDK backend must disclose that it depends on VIctory")
    }

    func testMissingExecutableStopsThePlan() async throws {
        let entry = try await addGame()
        try FileManager.default.removeItem(at: entry.executableURL)
        let built = await plan(entry)
        guard case .executableMissing = built.blocker else {
            return XCTFail("Expected executableMissing, got \(String(describing: built.blocker))")
        }
    }

    func testNonExecutableFileIsRefused() async throws {
        let entry = try await addGame()
        // Replacing the file after it was saved is the real-world case: the
        // path is still in the library but no longer holds an image.
        try Data("plain text".utf8).write(to: entry.executableURL)
        let built = await plan(entry)
        guard case .executableNotLaunchable = built.blocker else {
            return XCTFail("Expected executableNotLaunchable, got \(String(describing: built.blocker))")
        }
    }

    func testWorkingDirectoryMissingStopsThePlan() async throws {
        let entry = try await addGame(workingDirectory: gamesDirectory.appendingPathComponent("gone").path)
        let built = await plan(entry, backends: GameFixtures.backends(gdk: .ready))
        guard case .workingDirectoryMissing(let path) = built.blocker else {
            return XCTFail("Expected workingDirectoryMissing, got \(String(describing: built.blocker))")
        }
        XCTAssertTrue(path.hasSuffix("/gone"))
    }

    // MARK: No runtime

    func testGDKPlanNeverResolvesARuntime() async throws {
        let entry = try await addGame()
        let built = await plan(entry, backends: GameFixtures.backends(gdk: .ready))
        XCTAssertEqual(built.backend, .xboxGDK)
        XCTAssertEqual(built.runtimeSource, .notApplicable)
        XCTAssertTrue(built.conditions.contains { $0.hasPrefix("Runtime selection: not applicable") })
    }

    func testGDKPlanMentionsConsoleEvidenceWithoutClassifying() async throws {
        let entry = try await addGame()
        let built = await plan(entry, backends: GameFixtures.backends(gdk: .ready))
        XCTAssertTrue(built.conditions.contains { $0.lowercased().contains("evidence, not a classification") },
                      built.conditions.joined(separator: " | "))
    }

    func testNativePlanNamesTheNativeBackend() async throws {
        let entry = try await addGame(named: "Native Game", backend: .native)
        let built = await plan(entry, backends: GameFixtures.backends(native: .ready, gdk: .unavailable))
        XCTAssertEqual(built.backend, .native)
        XCTAssertEqual(built.backendAvailability.backendID, NativeMacBackend.backendID)
        XCTAssertTrue(built.isPreparable, String(describing: built.blocker))
    }

    func testTheTwoBackendsStayDistinct() async throws {
        let gdk = try await addGame(named: "GDK Game.exe", backend: .xboxGDK)
        let native = try await addGame(named: "Native Game", backend: .native)
        let gdkPlan = await plan(gdk, backends: GameFixtures.backends(native: .ready, gdk: .ready))
        let nativePlan = await plan(native, backends: GameFixtures.backends(native: .ready, gdk: .ready))
        XCTAssertNotEqual(gdkPlan.backendAvailability.backendID, nativePlan.backendAvailability.backendID)
    }

    // MARK: No side effects

    func testAddRefusesANonExecutableFile() async throws {
        let url = gamesDirectory.appendingPathComponent("readme.exe")
        try Data("plain text".utf8).write(to: url)
        do {
            _ = try await service.add(executablePath: url.path, backend: .xboxGDK)
            XCTFail("A text file must not be saved as an Xbox GDK title")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("PE"), error.localizedDescription)
        }
    }

    func testPlanNeverRecordsALaunch() async throws {
        let entry = try await addGame()
        _ = await plan(entry, backends: GameFixtures.backends(gdk: .ready))
        let games = try await service.games()
        XCTAssertEqual(games.count, 1)
        XCTAssertNil(games[0].lastLaunch, "Building a plan must not write a launch record")
    }
}