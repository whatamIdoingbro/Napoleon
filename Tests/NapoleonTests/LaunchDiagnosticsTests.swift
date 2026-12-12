import XCTest
import Foundation
@testable import NapoleonCore

/// Readiness diagnostics answer with real checks and stay honest about GDK.
///
/// Backends are supplied as fixtures and executables are synthetic images in a
/// temporary directory: no runtime, prefix or game takes part.
final class LaunchDiagnosticsTests: XCTestCase {
    private var directory: URL!
    private var gamesDirectory: URL!
    private var store: GameLibraryStore!
    private var service: GameLibraryService!

    override func setUpWithError() throws {
        directory = try GameFixtures.makeTemporaryDirectory("diagnostics")
        gamesDirectory = directory.appendingPathComponent("Games", isDirectory: true)
        try FileManager.default.createDirectory(at: gamesDirectory, withIntermediateDirectories: true)
        store = GameLibraryStore(directory: directory.appendingPathComponent("store", isDirectory: true))
        service = GameLibraryService(store: store)
    }

    override func tearDownWithError() throws {
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    // MARK: Fixtures

    private static func machOData() -> Data {
        var data = Data(repeating: 0, count: 32)
        data[0] = 0xCF; data[1] = 0xFA; data[2] = 0xED; data[3] = 0xFE
        GameFixtures.put(UInt32(0x0100000C), at: 4, in: &data)
        GameFixtures.put(UInt32(2), at: 12, in: &data)
        return data
    }

    @discardableResult
    private func addFixture(named name: String = "Fixture Game.exe",
                            backend: GameBackendChoice = .xboxGDK,
                            machine: UInt16 = 0x8664) async throws -> GameEntry {
        let url: URL
        if backend == .native {
            url = gamesDirectory.appendingPathComponent(name)
            try Self.machOData().write(to: url)
        } else {
            url = try GameFixtures.writeExecutable(named: name, machine: machine, in: gamesDirectory)
        }
        return try await service.add(executablePath: url.path,
                                     backend: backend,
                                     workingDirectory: gamesDirectory.path)
    }

    private func availability(_ backend: GameBackendChoice,
                              status: BackendStatus) -> BackendAvailability {
        let infos = GameFixtures.backends(native: backend == .native ? status : .unavailable,
                                          gdk: backend == .xboxGDK ? status : .unavailable)
        return GameBackendChoice.availability(infos.first { $0.id == backend.backendID }, for: backend)
    }

    // MARK: Xbox GDK

    func testGDKReportPassesWhatIsPresentAndWarnsAboutTheRest() async throws {
        let entry = try await addFixture()
        let report = LaunchDiagnostics.report(entry: entry,
                                              plan: nil,
                                              availability: availability(.xboxGDK, status: .ready))
        XCTAssertEqual(report.check("executable-exists")?.status, ReadinessCheck.Status.passed)
        XCTAssertEqual(report.check("pe-valid")?.status, ReadinessCheck.Status.passed)
        XCTAssertEqual(report.check("missing-services")?.status, ReadinessCheck.Status.passed)
        XCTAssertEqual(report.check("backend-implementation")?.status, ReadinessCheck.Status.warning)
        XCTAssertEqual(report.check("victory-dependency")?.status, ReadinessCheck.Status.warning)
        XCTAssertEqual(report.check("runtime")?.status, ReadinessCheck.Status.notApplicable)
        XCTAssertTrue(report.check("runtime")!.detail.contains("never uses a Napoleon Wine runtime"))
    }

    func testGDKReportNeverClaimsReadinessWhenTheBackendIsUnavailable() async throws {
        let entry = try await addFixture()
        let report = LaunchDiagnostics.report(entry: entry,
                                              plan: nil,
                                              availability: availability(.xboxGDK, status: .unavailable))
        XCTAssertFalse(report.isReady)
        XCTAssertEqual(report.check("missing-services")?.status, ReadinessCheck.Status.failed)
        XCTAssertTrue(report.check("missing-services")!.detail.contains("VIctory"),
                      report.check("missing-services")!.detail)
    }

    func testGDKReportForcesUnknownWhenTheDependencyIsNotNamed() async throws {
        let entry = try await addFixture()
        let plain = BackendAvailability(backendID: XboxGDKBackend.backendID,
                                        backendName: XboxGDKBackend.backendName,
                                        readiness: .unavailable,
                                        details: [],
                                        legacyDependency: nil)
        let report = LaunchDiagnostics.xboxGDK(entry: entry,
                                              plan: nil,
                                              inspection: ExecutableInspector.inspect(entry.executableURL),
                                              availability: plain)
        XCTAssertEqual(report.check("victory-dependency")?.status, ReadinessCheck.Status.unknown)
        XCTAssertEqual(report.check("preparation")?.status, ReadinessCheck.Status.unknown)
        XCTAssertFalse(report.isReady)
    }

    func testGDKReportNamesTheMissingServices() async throws {
        let entry = try await addFixture()
        let report = LaunchDiagnostics.report(entry: entry,
                                              plan: nil,
                                              availability: availability(.xboxGDK, status: .unavailable))
        XCTAssertEqual(report.check("missing-services")?.status, ReadinessCheck.Status.failed)
        XCTAssertFalse(report.check("missing-services")!.detail.isEmpty)
    }

    // MARK: Native

    func testNativeReportChecksTheMachOImageAndTheBackend() async throws {
        let entry = try await addFixture(named: "Native Game", backend: .native)
        let report = LaunchDiagnostics.report(entry: entry,
                                              plan: nil,
                                              availability: availability(.native, status: .ready))
        XCTAssertEqual(report.backend, .native)
        XCTAssertEqual(report.check("macho-valid")?.status, ReadinessCheck.Status.passed)
        XCTAssertEqual(report.check("backend-ready")?.status, ReadinessCheck.Status.passed)
        XCTAssertNil(report.check("runtime"))
        XCTAssertFalse(report.isReady, "a nil plan leaves preparation unverified")
    }

    func testNativeReportFailsTheBackendWhenItIsUnavailable() async throws {
        let entry = try await addFixture(named: "Native Game", backend: .native)
        let report = LaunchDiagnostics.report(entry: entry,
                                              plan: nil,
                                              availability: availability(.native, status: .unavailable))
        XCTAssertEqual(report.check("backend-ready")?.status, ReadinessCheck.Status.failed)
        XCTAssertFalse(report.isReady)
    }

    // MARK: Missing files and dispatch

    func testReportBuildsForAFileThatIsNoLongerThere() async throws {
        let entry = try await addFixture()
        try FileManager.default.removeItem(at: entry.executableURL)
        let report = LaunchDiagnostics.report(entry: entry,
                                              plan: nil,
                                              availability: availability(.xboxGDK, status: .ready))
        XCTAssertEqual(report.check("executable-exists")?.status, ReadinessCheck.Status.failed)
        XCTAssertEqual(report.check("pe-valid")?.status, .unknown,
                       "presence is unknown, not a second failure, once the file is gone")
    }

    func testReportDispatchesOnTheStoredBackend() async throws {
        let gdk = try await addFixture(named: "A.exe", backend: .xboxGDK)
        let native = try await addFixture(named: "B", backend: .native)
        let gdkReport = LaunchDiagnostics.report(entry: gdk,
                                                plan: nil,
                                                availability: availability(.xboxGDK, status: .unavailable))
        let nativeReport = LaunchDiagnostics.report(entry: native,
                                                   plan: nil,
                                                   availability: availability(.native, status: .ready))
        XCTAssertEqual(gdkReport.backend, .xboxGDK)
        XCTAssertEqual(nativeReport.backend, .native)
        XCTAssertNotNil(gdkReport.check("runtime"))
        XCTAssertNil(nativeReport.check("runtime"))
    }

    // MARK: Verdict rules

    func testOnlyFailedChecksCountAsBlocking() {
        let report = LaunchReadinessReport(gameID: UUID(),
                                           displayName: "x",
                                           backend: .xboxGDK,
                                           checks: [
                                            ReadinessCheck(id: "a", scope: .executable, title: "A", status: ReadinessCheck.Status.passed, detail: ""),
                                            ReadinessCheck(id: "b", scope: .executable, title: "B", status: ReadinessCheck.Status.unknown, detail: ""),
                                            ReadinessCheck(id: "c", scope: .executable, title: "C", status: ReadinessCheck.Status.warning, detail: ""),
                                            ReadinessCheck(id: "d", scope: .executable, title: "D", status: ReadinessCheck.Status.notApplicable, detail: ""),
                                            ReadinessCheck(id: "e", scope: .executable, title: "E", status: ReadinessCheck.Status.failed, detail: ""),
                                           ],
                                           plan: nil)
        XCTAssertEqual(report.blocking.count, 1, "only the failed check blocks")
        XCTAssertFalse(report.isReady, "an unknown check means not verified, which is not ready")
    }

    func testReadyRequiresEveryCheckToPassOrNotApply() {
        let passing = ReadinessCheck(id: "a", scope: .executable, title: "A", status: ReadinessCheck.Status.passed, detail: "")
        let skipped = ReadinessCheck(id: "b", scope: .backend, title: "B", status: ReadinessCheck.Status.notApplicable, detail: "")
        let ready = LaunchReadinessReport(gameID: UUID(), displayName: "x", backend: .xboxGDK,
                                          checks: [passing, skipped], plan: nil)
        XCTAssertTrue(ready.isReady)
        let warned = LaunchReadinessReport(gameID: UUID(), displayName: "x", backend: .xboxGDK,
                                           checks: [passing,
                                                    ReadinessCheck(id: "c", scope: .backend, title: "C",
                                                                   status: ReadinessCheck.Status.warning, detail: "")],
                                           plan: nil)
        XCTAssertFalse(warned.isReady)
        XCTAssertTrue(warned.headline.contains("warning"), warned.headline)
    }
}