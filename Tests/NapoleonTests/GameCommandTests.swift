import XCTest
import Foundation
@testable import NapoleonCore

/// Backend selection by the user, the CLI surface, and the guarantee that the
/// CLI and the app UI act through the same service.
final class GameCommandTests: XCTestCase {
    private var directory: URL!
    private var gamesDirectory: URL!
    private var storeDirectory: URL!

    override func setUpWithError() throws {
        directory = try GameFixtures.makeTemporaryDirectory("command")
        gamesDirectory = directory.appendingPathComponent("Games", isDirectory: true)
        storeDirectory = directory.appendingPathComponent("store", isDirectory: true)
        try FileManager.default.createDirectory(at: gamesDirectory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    // MARK: Backend choices

    func testTheTwoBackendsAreSeparateIdentities() {
        XCTAssertNotEqual(GameBackendChoice.native.backendID, GameBackendChoice.xboxGDK.backendID)
        XCTAssertFalse(GameBackendChoice.native.usesWineRuntime,
                       "no entry takes a Napoleon Wine runtime after §15.56")
        XCTAssertFalse(GameBackendChoice.xboxGDK.usesWineRuntime)
        XCTAssertEqual(GameBackendChoice.native.backendID, NativeMacBackend.backendID)
        XCTAssertEqual(GameBackendChoice.xboxGDK.backendID, XboxGDKBackend.backendID)
    }

    func testBackendDescriptionsDoNotPromiseGDKCompatibility() {
        // Either the choice or its availability must disclose VIctory; the
        // summary's job is to say Wine alone is not the answer.
        let disclosure = GameBackendChoice.availability(nil, for: .xboxGDK)
        let text = [GameBackendChoice.xboxGDK.summary,
                     disclosure.details.joined(separator: " "),
                     disclosure.legacyDependency ?? ""].joined(separator: " ")
        XCTAssertTrue(text.lowercased().contains("victory"),
                      "The GDK backend must disclose its VIctory dependency: \(text)")
        XCTAssertTrue(GameBackendChoice.xboxGDK.summary.lowercased().contains("wine"),
                      "The GDK summary must say Wine alone is insufficient: \(GameBackendChoice.xboxGDK.summary)")
        XCTAssertTrue(GameBackendChoice.xboxGDK.shortName.lowercased().contains("xbox"),
                      "The GDK choice keeps its own name: \(GameBackendChoice.xboxGDK.shortName)")
    }

    func testReadinessPermitsLaunchOnlyForAvailableAndExperimental() {
        let states: [BackendAvailability.Readiness] = [.available, .installed, .validated,
                                                       .experimental, .unavailable, .legacyDependent]
        let permitting = states.filter { $0.permitsLaunch }
        // §15.59: "experimental" is the honest word for the Xbox GDK path, and
        // the user chose that path explicitly. It permits a launch attempt
        // while every surface still says experimental; installed, validated,
        // legacy-dependent and unavailable do not.
        XCTAssertEqual(permitting, [.available, .experimental])
    }

    // MARK: Parsing

    func testParsesAddWithBackendAndRuntime() {
        let command = GameCommand.parse(["add",
                                         "--exe", "/tmp/Some Game/Game.exe",
                                         "--backend", "native",
                                         "--name", "Some Game",
                                         "--runtime", "wine-11.23-REFERENCE_X86_64-napoleon.1.aaaaaaaa",
                                         "--args", "-windowed \"two words\" -n 3",
                                         "--env", "SESSION_TOKEN=abc",
                                         "--env", "LANG=en-US",
                                         "--notes", "note text"])
        XCTAssertNil(command.parseError)
        XCTAssertEqual(command.action, .add)
        XCTAssertEqual(command.executablePath, "/tmp/Some Game/Game.exe")
        XCTAssertEqual(command.backend, .native)
        XCTAssertEqual(command.name, "Some Game")
        XCTAssertEqual(command.runtimePreference, "wine-11.23-REFERENCE_X86_64-napoleon.1.aaaaaaaa")
        XCTAssertEqual(command.launchArguments, ["-windowed", "two words", "-n", "3"])
        XCTAssertEqual(command.environmentOverrides, ["SESSION_TOKEN": "abc", "LANG": "en-US"])
        XCTAssertEqual(command.notes, "note text")
    }

    func testParsesTheGDKBackendSpelling() {
        for spelling in ["xbox-gdk", "gdk", "XBOX-GDK"] {
            let command = GameCommand.parse(["add", "--exe", "/tmp/A.exe", "--backend", spelling])
            XCTAssertNil(command.parseError, spelling)
            XCTAssertEqual(command.backend, .xboxGDK, spelling)
        }
    }

    func testUnknownBackendIsAParseError() {
        let command = GameCommand.parse(["add", "--exe", "/tmp/A.exe", "--backend", "whisky"])
        XCTAssertNotNil(command.parseError)
        XCTAssertNil(command.backend)
    }

    func testAddRequiresAnExecutableAndABackend() {
        XCTAssertNotNil(GameCommand.parse(["add", "--backend", "xbox-gdk"]).parseError)
        XCTAssertNotNil(GameCommand.parse(["add", "--exe", "/tmp/A.exe"]).parseError)
        XCTAssertNotNil(GameCommand.parse(["list", "--exe", "/tmp/A.exe"]).parseError,
                        "--exe only applies to add")
    }

    func testInspectRequiresATarget() {
        XCTAssertNotNil(GameCommand.parse(["inspect"]).parseError)
        XCTAssertEqual(GameCommand.parse(["inspect", "ABC"]).target, "ABC")
    }

    func testRuntimeFlagsAreMutuallyExclusive() {
        let command = GameCommand.parse(["configure", "ABC",
                                         "--runtime", "wine-11.23-REFERENCE_X86_64-napoleon.1.aaaaaaaa",
                                         "--auto-runtime"])
        XCTAssertNotNil(command.parseError, "Both flags for one value must be reported")
        XCTAssertTrue(command.clearRuntimePreference)
        // The result is reported as a parse error, never applied: the value is
        // left nil, and the CLI refuses the command before touching the store.
        if case let .some(value) = command.runtimePreference {
            XCTAssertNil(value, "A refused command never carries a per-title runtime")
        } else {
            XCTFail("The parsed command must state it clears the preference")
        }
    }

    func testAutoRuntimeOnlyAppliesToConfigure() {
        XCTAssertNotNil(GameCommand.parse(["remove", "ABC", "--auto-runtime"]).parseError)
    }

    func testMalformedEnvironmentIsRejected() {
        let command = GameCommand.parse(["add", "--exe", "/tmp/A.exe", "--backend", "xbox-gdk",
                                         "--env", "NO_EQUALS_SIGN"])
        XCTAssertNotNil(command.parseError)
    }

    // MARK: Running through the shared service

    /// Runs one command exactly as the CLI does, except that the library lives
    /// in a scratch directory instead of Application Support.
    private func run(_ arguments: [String]) async -> GameCommandOutput {
        let verb = arguments.dropFirst().first ?? ""
        let rest = arguments.dropFirst(2)
        return await GameCommandRunner.run(GameCommand.parse([verb, "--library", storeDirectory.path] + rest))
    }

    func testCLIAddsAndListsThroughTheSameStore() async throws {
        let url = try GameFixtures.writeExecutable(named: "CLI Game.exe", in: gamesDirectory)
        let add = await run(["game", "add", "--exe", url.path, "--backend", "xbox-gdk", "--name", "CLI Game"])
        XCTAssertEqual(add.exitCode, 0, add.text)

        let list = await run(["game", "list", "--json"])
        XCTAssertEqual(list.exitCode, 0, list.text)
        XCTAssertTrue(list.text.contains("CLI Game"), list.text)

        // The app-side service sees exactly what the CLI wrote.
        let service = GameLibraryService(store: GameLibraryStore(directory: storeDirectory))
        let games = try await service.games()
        XCTAssertEqual(games.count, 1)
        XCTAssertEqual(games.first?.executablePath, url.path)
    }

    func testCLIInspectReportsTheSavedEntry() async throws {
        let url = try GameFixtures.writeExecutable(named: "Inspect Game.exe", in: gamesDirectory)
        _ = await run(["game", "add", "--exe", url.path, "--backend", "xbox-gdk"])
        let service = GameLibraryService(store: GameLibraryStore(directory: storeDirectory))
        let entry = try await service.games().first
        let output = await run(["game", "inspect", entry?.id.uuidString ?? ""])
        // The exit code reports whether a launch could be prepared here, which
        // depends on what this Mac has installed; the report itself must name
        // the entry either way.
        XCTAssertTrue([0, 1].contains(output.exitCode), output.text)
        XCTAssertTrue(output.text.contains("Inspect Game"), output.text)
        XCTAssertTrue(output.text.contains(entry?.executablePath ?? "-"), output.text)
    }

    func testCLIRemovesWithoutDeletingTheExecutable() async throws {
        let url = try GameFixtures.writeExecutable(named: "Gone Game.exe", in: gamesDirectory)
        _ = await run(["game", "add", "--exe", url.path, "--backend", "xbox-gdk"])
        let service = GameLibraryService(store: GameLibraryStore(directory: storeDirectory))
        let entry = try await service.games().first
        let removal = await run(["game", "remove", entry?.id.uuidString ?? ""])
        XCTAssertEqual(removal.exitCode, 0, removal.text)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path),
                      "The CLI must not delete the game file either")
    }

    func testCLIRefusesAMissingExecutable() async throws {
        let output = await run(["game", "add",
                                 "--exe", directory.appendingPathComponent("Absent.exe").path,
                                 "--backend", "xbox-gdk"])
        XCTAssertNotEqual(output.exitCode, 0)
        let service = GameLibraryService(store: GameLibraryStore(directory: storeDirectory))
        let games = try await service.games()
        XCTAssertEqual(games.count, 0)
    }

    func testCLIAndAPIShareDisplayNaming() async throws {
        let url = try GameFixtures.writeExecutable(named: "Unnamed Title.exe", in: gamesDirectory)
        _ = await run(["game", "add", "--exe", url.path, "--backend", "xbox-gdk"])
        let service = GameLibraryService(store: GameLibraryStore(directory: storeDirectory))
        let games = try await service.games()
        XCTAssertEqual(games.first?.displayName, "Unnamed Title")
    }
}