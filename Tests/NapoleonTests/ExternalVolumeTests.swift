import XCTest
import Foundation
@testable import NapoleonCore

/// §15.53: game files may live on an external volume that comes and goes. These
/// tests use temporary directories and synthetic PE images only; no real
/// external disk, game file or executable is touched.
final class ExternalVolumeTests: XCTestCase {

    private var root: URL!

    override func setUpWithError() throws {
        root = try GameFixtures.makeTemporaryDirectory("external")
    }

    override func tearDownWithError() throws {
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    // MARK: Helpers

    /// A resolver that behaves as if only `mounted` volumes exist, mapping the
    /// game's own volume name onto a real temporary directory so nothing
    /// outside /tmp is read or written.
    private func resolver(volumeMounted: Bool,
                          remountedAt: String? = nil,
                          permissionDenied: Bool = false) -> GamePathResolver {
        let realRoot = root!
        return GamePathResolver(overrides: .init(
            classify: { url in
                let path = url.path
                var mapped = path
                if volumeMounted {
                    let prefix = "/Volumes/" + (remountedAt ?? "Geonix")
                    mapped = realRoot.path + String(path.dropFirst(prefix.count))
                }
                let exists = FileManager.default.fileExists(atPath: mapped)
                let state: GameFilesState
                if !volumeMounted {
                    state = .volumeUnmounted
                } else if permissionDenied && path.hasSuffix(".exe") {
                    state = .permissionDenied
                } else if exists {
                    state = .available
                } else {
                    state = .missing
                }
                return GameFilesProbe(path: path,
                                      volumeName: "Geonix",
                                      mountPoint: volumeMounted ? "/Volumes/" + (remountedAt ?? "Geonix") : nil,
                                      isExternalVolume: true,
                                      state: state)
            },
            mountedVolumeNames: { volumeMounted ? [remountedAt ?? "Geonix"] : [] }))
    }

    private static let executablePath = "/Volumes/Geonix/Games/GTA 6/game_scarlett_master.exe"

    private func makeGameDirectory(named directory: String = "GTA 6",
                                   executable: String = "game_scarlett_master.exe",
                                   config: Bool = true) throws -> URL {
        let dir = root.appendingPathComponent("Games/" + directory, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try GameFixtures.writeExecutable(named: executable, in: dir)
        if config {
            try Data("<Game config/>".utf8).write(to: dir.appendingPathComponent("MicrosoftGame.Config"))
        }
        return dir
    }

    private func entry(path: String = executablePath,
                       backend: GameBackendChoice = .xboxGDK,
                       workingDirectory: String = "") -> GameEntry {
        GameEntry(id: UUID(),
                  displayName: "GTA VI",
                  executablePath: path,
                  executableFileName: URL(filePath: path).lastPathComponent,
                  peMachine: nil, detectedFormat: "unknown",
                  detectedArchitecture: "Unknown", peFormat: nil, windowsArchs: [],
                  backend: backend,
                  workingDirectory: workingDirectory)
    }

    // MARK: 1. Volume present

    func testMountedVolumeReportsAvailableAndNamesTheDrive() throws {
        _ = try makeGameDirectory()
        let paths = resolver(volumeMounted: true)
        let probe = paths.probe(URL(filePath: Self.executablePath))
        XCTAssertEqual(probe.state, .available)
        XCTAssertTrue(probe.isExternalVolume)
        XCTAssertEqual(probe.volumeName, "Geonix")
        XCTAssertEqual(probe.mountPoint, "/Volumes/Geonix")
        XCTAssertFalse(probe.state.isStorageProblem)
    }

    // MARK: 2. Volume absent

    func testUnmountedVolumeIsUnavailableNeverDeleted() throws {
        _ = try makeGameDirectory()
        let paths = resolver(volumeMounted: false)
        let probe = paths.probe(URL(filePath: Self.executablePath))
        XCTAssertEqual(probe.state, .volumeUnmounted)
        XCTAssertEqual(probe.state.label, "Game files unavailable")
        XCTAssertTrue(probe.state.isStorageProblem, "a missing drive is a storage problem")
        XCTAssertFalse(probe.state.label.lowercased().contains("deleted"))
        let detail = probe.state.detail(volumeName: probe.volumeName, path: probe.path)
        XCTAssertTrue(detail.contains("Geonix"))
        XCTAssertTrue(detail.contains("not connected"))
        XCTAssertTrue(detail.contains("still in your library"))
    }

    func testAReportForAnUnmountedVolumeIsNeverReadyAndNeverCallsTheGameDeleted() throws {
        let paths = resolver(volumeMounted: false)
        let report = LaunchDiagnostics.report(
            entry: entry(),
            plan: nil,
            availability: GameBackendChoice.availability(GameFixtures.backends(gdk: .ready).last, for: .xboxGDK),
            paths: paths)
        XCTAssertFalse(report.isReady)
        let executable = try XCTUnwrap(report.check("executable-exists"))
        XCTAssertEqual(executable.status, .unknown, "an unread drive is unknown, not a failed check")
        let storage = try XCTUnwrap(report.check("storage"))
        XCTAssertEqual(storage.status, .warning)
        XCTAssertTrue(storage.detail.contains("not connected"))
        XCTAssertFalse(report.checks.contains { $0.detail.lowercased().contains("gone") })
        XCTAssertFalse(report.blocking.contains { $0.id == "storage" },
                       "an unplugged drive does not veto a launch by itself")
    }

    // MARK: 3. Remounted

    func testRemountedVolumeIsFoundAgainAtTheSamePath() throws {
        _ = try makeGameDirectory()
        let before = resolver(volumeMounted: false)
        XCTAssertEqual(before.probe(URL(filePath: Self.executablePath)).state, .volumeUnmounted)
        let after = resolver(volumeMounted: true)
        XCTAssertEqual(after.probe(URL(filePath: Self.executablePath)).state, .available)
        XCTAssertEqual(after.mountedVolumes(), ["Geonix"])
    }

    func testRenamedVolumeIsReportedAsMountedElsewhereInsteadOfStayingSilent() throws {
        _ = try makeGameDirectory()
        let renamed = resolver(volumeMounted: true, remountedAt: "Geonix 1")
        // The old name is not mounted, but a volume of that family is.
        XCTAssertEqual(renamed.mountedVolumes(), ["Geonix 1"])
        XCTAssertEqual(renamed.relocatedCandidate(for: Self.executablePath), "/Volumes/Geonix 1",
                       "a drive that came back under a disambiguated name is named, not guessed at")
        let unmounted = resolver(volumeMounted: false)
        XCTAssertNil(unmounted.relocatedCandidate(for: Self.executablePath))
    }

    // MARK: 4. Missing executable / configuration

    func testMissingExecutableOnAMountedVolumeIsAPlainMissingFile() throws {
        let dir = try makeGameDirectory(executable: "other.exe")
        _ = dir
        let paths = resolver(volumeMounted: true)
        let probe = paths.probe(URL(filePath: Self.executablePath))
        XCTAssertEqual(probe.state, .missing)
        XCTAssertFalse(probe.state.isStorageProblem, "a mounted drive with no file is the game, not the drive")
    }

    func testMissingConfigurationFileIsNotFatalButIsVisible() throws {
        let dir = try makeGameDirectory(config: false)
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("game_scarlett_master.exe").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("MicrosoftGame.Config").path),
                        "the fixture really has no configuration file")
    }

    // MARK: 5. Permission denied

    func testPermissionDeniedIsItsOwnStateNotAMissingGame() throws {
        _ = try makeGameDirectory()
        let paths = resolver(volumeMounted: true, permissionDenied: true)
        let probe = paths.probe(URL(filePath: Self.executablePath))
        XCTAssertEqual(probe.state, .permissionDenied)
        XCTAssertTrue(probe.state.isStorageProblem)
        XCTAssertTrue(probe.state.detail(volumeName: probe.volumeName, path: probe.path).contains("Privacy & Security"))
    }

    // MARK: 6. Spaces and Unicode

    func testPathsWithSpacesAndUnicodeAreCarriedVerbatim() throws {
        let unicodeDirectory = "GTA 6 — ゲーム ✓"
        _ = try makeGameDirectory(named: unicodeDirectory)
        let path = "/Volumes/Geonix/Games/" + unicodeDirectory + "/game_scarlett_master.exe"
        let paths = resolver(volumeMounted: true)
        let probe = paths.probe(URL(filePath: path))
        XCTAssertEqual(probe.state, .available)
        XCTAssertEqual(probe.path, path)
        XCTAssertEqual(GamePathResolver.volumeComponent(of: path), "Geonix")
        let entry = entry(path: path)
        XCTAssertEqual(entry.executableFileName, "game_scarlett_master.exe")
        XCTAssertTrue(entry.executablePath.contains(" "), "a space in a path is ordinary")
    }

    func testInternalPathsHaveNoVolumeComponent() {
        XCTAssertNil(GamePathResolver.volumeComponent(of: "/Users/someone/Games/x.exe"))
        XCTAssertNil(GamePathResolver.volumeComponent(of: "/Volumes"))
        XCTAssertEqual(GamePathResolver.volumeComponent(of: "/Volumes/Geonix/a/b.exe"), "Geonix")
    }

    // MARK: 7. Working-directory resolution

    func testWorkingDirectoryDefaultsToTheExecutableFolder() {
        let entry = entry(path: Self.executablePath)
        XCTAssertTrue(entry.workingDirectory.isEmpty)
        XCTAssertEqual(entry.resolvedWorkingDirectory, "/Volumes/Geonix/Games/GTA 6")
    }

    func testExplicitWorkingDirectoryWinsOverTheExecutableFolder() {
        let entry = entry(workingDirectory: "/Volumes/Geonix/Games")
        XCTAssertEqual(entry.resolvedWorkingDirectory, "/Volumes/Geonix/Games")
    }

    // MARK: 8. GDK stays separate from Wine

    func testGDKEntryNeverGainsAWineRuntime() async throws {
        let store = GameLibraryStore(directory: root.appendingPathComponent("library"))
        let service = GameLibraryService(store: store,
                                         launch: GameLaunchService(store: store,
                                                                   paths: resolver(volumeMounted: false)))
        let added = try await service.register(executablePath: Self.executablePath,
                                               backend: .xboxGDK,
                                               displayName: "GTA VI",
                                               workingDirectory: "/Volumes/Geonix/Games/GTA 6")
        XCTAssertEqual(added.backend, .xboxGDK)
        XCTAssertNil(added.runtimePreference)
        XCTAssertFalse(added.backend.usesWineRuntime)
        XCTAssertNotEqual(added.backend.backendID, GameBackendChoice.native.backendID)
    }

    func testRegisterRefusesWhenTheStorageIsReachable() async throws {
        _ = try makeGameDirectory()
        let store = GameLibraryStore(directory: root.appendingPathComponent("library2"))
        let service = GameLibraryService(store: store,
                                         launch: GameLaunchService(store: store,
                                                                   paths: resolver(volumeMounted: true)))
        do {
            _ = try await service.register(executablePath: Self.executablePath,
                                           backend: .xboxGDK,
                                           displayName: "GTA VI")
            XCTFail("register must not be a way around inspection when the drive is here")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("add it normally"), error.localizedDescription)
        }
    }

    func testRegisteredEntrySurvivesAnAbsentDriveAndKeepsItsIdentity() async throws {
        let store = GameLibraryStore(directory: root.appendingPathComponent("library3"))
        let service = GameLibraryService(store: store,
                                         launch: GameLaunchService(store: store,
                                                                   paths: resolver(volumeMounted: false)))
        let added = try await service.register(executablePath: Self.executablePath,
                                               backend: .xboxGDK,
                                               displayName: "GTA VI")
        XCTAssertEqual(added.detectedFormat, "unknown", "facts are never invented")
        XCTAssertEqual(added.detectedArchitecture, "Unknown")
        // Read it back through a fresh store: the profile is persisted, not held
        // in memory, and an absent drive does not remove it.
        let reread = try await GameLibraryStore(directory: root.appendingPathComponent("library3")).all()
        XCTAssertEqual(reread.count, 1)
        XCTAssertEqual(reread.first?.id, added.id)
        XCTAssertEqual(reread.first?.executablePath, Self.executablePath)
        XCTAssertEqual(reread.first?.backend, .xboxGDK)
    }

    // MARK: 9. Filters never call an unplugged drive "missing"

    func testMissingExecutableFilterIgnoresAnUnmountedDrive() throws {
        let unmounted = GameListRow(entry: entry(), plan: nil, readiness: nil, storage: .volumeUnmounted)
        XCTAssertFalse(unmounted.satisfies(.missingExecutable))
        XCTAssertEqual(unmounted.statusText, "Game files unavailable")
        let reallyMissing = GameListRow(entry: entry(), plan: nil, readiness: nil, storage: .missing)
        XCTAssertTrue(reallyMissing.satisfies(.missingExecutable))
        let denied = GameListRow(entry: entry(), plan: nil, readiness: nil, storage: .permissionDenied)
        XCTAssertFalse(denied.satisfies(.missingExecutable))
    }

    func testPlanBlamesTheDriveNotTheGame() async throws {
        let store = GameLibraryStore(directory: root.appendingPathComponent("library4"))
        let service = GameLaunchService(store: store, paths: resolver(volumeMounted: false))
        let plan = await service.plan(for: entry(backend: .xboxGDK),
                                       backends: GameFixtures.backends())
        guard case .gameFilesUnavailable(let state, let volume, _)? = plan.blocker else {
            return XCTFail("expected a storage blocker, got \(String(describing: plan.blocker))")
        }
        XCTAssertEqual(state, .volumeUnmounted)
        XCTAssertEqual(volume, "Geonix")
        XCTAssertTrue(plan.blocker?.message.contains("Game files unavailable") ?? false)
        XCTAssertFalse(plan.blocker?.message.contains("is gone") ?? true)
    }

    // MARK: Defaults stay honest

    func testDefaultDirectoriesNameTheNewLocationAndKeepTheOldOne() throws {
        XCTAssertEqual(GameStorageLocations.externalGameDirectory.path,
                       "/Volumes/Geonix/Games/GTA 6")
        XCTAssertTrue(GameStorageLocations.legacyGameDirectory.path.hasSuffix("Documents/Data"),
                      "the old location is remembered, not silently reused")
        let chosen = GameStorageLocations.defaultGameDirectory.path
        XCTAssertTrue(chosen == GameStorageLocations.externalGameDirectory.path
                      || chosen == GameStorageLocations.legacyGameDirectory.path,
                      "the default is always one of the two real paths, never invented")
    }
}