import XCTest
import Foundation
@testable import NapoleonCore

/// The initialization barrier of §6A: one backend refresh, one readiness
/// authority, and no path that turns "not refreshed" into "Ready".
@MainActor
final class ExecutionBarrierTests: XCTestCase {
    /// A backend whose refresh is observable and whose status the test owns.
    final class MockBackend: LaunchBackend {
        let id: String
        let name: String
        private(set) var refreshCount = 0
        var statusOnRefresh: BackendStatus
        var note: String
        /// Simulated detection latency, so overlapping prepares really overlap.
        var refreshDelayNanoseconds: UInt64 = 0
        /// Test control: report that this backend cannot launch the file.
        var canLaunchOverride = true
        private(set) var launchCount = 0

        init(id: String, name: String, status: BackendStatus = .ready,
             note: String = "", statusOnRefresh: BackendStatus? = nil) {
            self.id = id
            self.name = name
            self.statusOnRefresh = statusOnRefresh ?? status
            self.status = status
            self.note = note
        }

        private var status: BackendStatus

        nonisolated var info: BackendInfo {
            MainActor.assumeIsolated {
                BackendInfo(id: id, name: name, status: status,
                            formats: ["fixture"], note: note)
            }
        }

        func refresh() async {
            refreshCount += 1
            if refreshDelayNanoseconds > 0 {
                try? await Task.sleep(nanoseconds: refreshDelayNanoseconds)
            }
            status = statusOnRefresh
        }

        func canLaunch(_ file: DiscoveredFile) -> Bool { canLaunchOverride }

        func launch(_ request: LaunchRequest, selection: RuntimeSelection) async throws -> RunningGame {
            launchCount += 1
            throw LaunchError.notLaunchable("reached the backend")
        }

        func stop(_ game: RunningGame) async {}
        func gameDidEnd(_ game: RunningGame) async {}
    }

    private var directory: URL!

    override func setUpWithError() throws {
        directory = try GameFixtures.makeTemporaryDirectory("barrier")
    }

    override func tearDownWithError() throws {
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    private func manager(_ backends: [any LaunchBackend]) -> ExecutionManager {
        ExecutionManager(historyDirectory: directory, backends: backends)
    }

    func testReadinessIsIdleUntilPrepareIsAwaited() async {
        let backend = MockBackend(id: "mock", name: "Mock")
        let execution = manager([backend])
        XCTAssertEqual(execution.readiness, .idle)
        XCTAssertEqual(backend.refreshCount, 0, "construction must not start detection")
        // The backend claims Ready, but this manager has not refreshed it.
        XCTAssertEqual(execution.backendInfos().first?.status, .unavailable)
        XCTAssertTrue(execution.backendInfos().first?.note.contains("Not refreshed yet") ?? false)
        await execution.prepare()
        XCTAssertEqual(execution.readiness, .ready)
        XCTAssertEqual(execution.backendInfos().first?.status, .ready)
    }

    func testConcurrentPrepareRunsDetectionExactlyOnce() async {
        let backend = MockBackend(id: "mock", name: "Mock")
        backend.refreshDelayNanoseconds = 120_000_000
        let execution = manager([backend])
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<6 {
                group.addTask { await execution.prepare() }
            }
        }
        XCTAssertEqual(backend.refreshCount, 1, "concurrent callers must join the one initialization")
        XCTAssertEqual(execution.readiness, .ready)
    }

    func testAFailedBackendIsReportedUnavailableButInitializationCompletes() async {
        let backend = MockBackend(id: "mock", name: "Mock",
                                  note: "runtime missing", statusOnRefresh: .unavailable)
        let execution = manager([backend])
        await execution.prepare()
        XCTAssertEqual(execution.readiness, .ready)
        XCTAssertEqual(execution.backendInfos().first?.status, .unavailable)
        XCTAssertTrue(execution.refreshProblems.contains { $0.contains("runtime missing") })
    }

    func testAnExplicitBackendIsNotVetoedByTheCatalogueHeuristic() async {
        // A real backend id, because the selection switch is keyed by it.
        let backend = MockBackend(id: XboxGDKBackend.backendID, name: "Mock")
        backend.canLaunchOverride = false
        let execution = manager([backend])
        let file = DiscoveredFile(id: "game",
                                  name: "Game.exe",
                                  relativePath: "Game.exe",
                                  url: directory.appendingPathComponent("Game.exe"),
                                  size: 1,
                                  category: .executable,
                                  format: .peX64,
                                  peAnalysis: PEAnalysis(format: .peX64, subsystem: 3,
                                                         imports: [], markers: []))
        let request = LaunchRequest(titleName: "Game",
                                    file: file,
                                    backendID: XboxGDKBackend.backendID,
                                    arguments: [],
                                    environment: [:],
                                    workingDirectory: directory,
                                    prefixPath: nil)
        do {
            _ = try await execution.launch(request)
            XCTFail("the mock backend always throws")
        } catch {
            XCTAssertEqual(backend.launchCount, 1,
                           "the explicitly requested backend must be the one that decides")
            guard case LaunchError.notLaunchable(let message) = error else {
                return XCTFail("the backend own refusal must surface, got \(error)")
            }
            XCTAssertEqual(message, "reached the backend")
        }
    }

    func testPrepareAfterReadyDoesNotRefreshAgain() async {
        let backend = MockBackend(id: "mock", name: "Mock")
        let execution = manager([backend])
        await execution.prepare()
        await execution.prepare()
        XCTAssertEqual(backend.refreshCount, 1)
    }

    func testReconcileHistoryDoesNotChangeReadiness() async {
        let backend = MockBackend(id: "mock", name: "Mock")
        let execution = manager([backend])
        await execution.reconcileHistory()
        XCTAssertEqual(execution.readiness, .idle, "history is not a readiness input")
        await execution.prepare()
        await execution.reconcileHistory()
        XCTAssertEqual(execution.readiness, .ready)
    }
}