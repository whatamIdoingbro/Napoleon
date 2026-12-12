import XCTest
import Foundation
@testable import NapoleonCore

/// Library view preferences and first-run onboarding.
///
/// Each test uses a private `UserDefaults` suite, so the real app preferences
/// on this Mac are never read or written.
final class GameLibraryPreferencesTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suiteName: String!

    override func setUpWithError() throws {
        suiteName = "napoleon.tests." + UUID().uuidString
        defaults = UserDefaults(suiteName: suiteName)
        XCTAssertNotNil(defaults)
    }

    override func tearDownWithError() throws {
        if let suiteName { UserDefaults.standard.removePersistentDomain(forName: suiteName) }
    }

    // MARK: View state

    func testDefaultsAreDocumentedDefaults() {
        let preferences = GameLibraryPreferences(defaults: defaults)
        XCTAssertEqual(preferences.sortOrder, .alphabetical)
        XCTAssertEqual(preferences.filter, .all)
        XCTAssertEqual(preferences.search, "")
    }

    func testPreferencesSurviveARestart() {
        var preferences = GameLibraryPreferences()
        preferences.sortOrder = .lastLaunched
        preferences.filter = .readyForLaunch
        preferences.search = "hades"
        preferences.write(to: defaults)
        let reread = GameLibraryPreferences(defaults: defaults)
        XCTAssertEqual(reread, preferences)
    }

    func testUnknownStoredValuesFallBackInsteadOfCrashing() {
        defaults.set("not-a-sort-order", forKey: GameLibraryPreferencesKeys.sortOrder)
        defaults.set("not-a-filter", forKey: GameLibraryPreferencesKeys.filter)
        let preferences = GameLibraryPreferences(defaults: defaults)
        XCTAssertEqual(preferences.sortOrder, .alphabetical)
        XCTAssertEqual(preferences.filter, .all)
    }

    func testClearRestoresDefaults() {
        var preferences = GameLibraryPreferences()
        preferences.search = "x"
        preferences.write(to: defaults)
        GameLibraryPreferences.clear(in: defaults)
        XCTAssertEqual(GameLibraryPreferences(defaults: defaults), GameLibraryPreferences())
    }

    // MARK: Onboarding

    func testFirstRunIsReportedBeforeAnyDismissal() {
        XCTAssertTrue(OnboardingFlow.isFirstRun(defaults: defaults))
        XCTAssertEqual(OnboardingFlow.completedStep(defaults: defaults), .welcome)
    }

    func testCompletionIsPersistedAndEndsTheFirstRun() {
        OnboardingFlow.markCompleted(defaults: defaults)
        XCTAssertFalse(OnboardingFlow.isFirstRun(defaults: defaults))
        XCTAssertFalse(OnboardingFlow.isFirstRun(defaults: defaults), "a returning user is not asked again")
    }

    func testStepProgressIsRemembered() {
        OnboardingFlow.record(.backends, defaults: defaults)
        XCTAssertEqual(OnboardingFlow.completedStep(defaults: defaults), .backends)
    }

    func testResetRearmsOnboarding() {
        OnboardingFlow.markCompleted(defaults: defaults)
        OnboardingFlow.reset(defaults: defaults)
        XCTAssertTrue(OnboardingFlow.isFirstRun(defaults: defaults))
    }

    func testSkippingAndFinishingAreTheSamePersistedState() {
        OnboardingFlow.markCompleted(defaults: defaults)
        XCTAssertFalse(OnboardingFlow.isFirstRun(defaults: defaults))
        XCTAssertNil(defaults.string(forKey: GameLibraryPreferencesKeys.onboardingStep))
    }

    func testStepsAreOrderedAndCounted() {
        let steps = OnboardingFlow.Step.allCases
        XCTAssertEqual(steps.count, 5)
        XCTAssertEqual(steps.first, .welcome)
        XCTAssertEqual(steps.last, .completion)
        XCTAssertEqual(steps.map { $0.index }, [0, 1, 2, 3, 4])
    }

    func testRuntimeFactsStateTheTruthForBothCases() {
        let empty = OnboardingFlow.RuntimeFacts(hasAnyRuntime: false, hasSelection: false, runtimesDirExists: false)
        XCTAssertTrue(empty.summary.contains("will not install"), empty.summary)
        let selected = OnboardingFlow.RuntimeFacts(hasAnyRuntime: true, hasSelection: true, runtimesDirExists: true)
        XCTAssertTrue(selected.summary.contains("installed and one is selected"), selected.summary)
        let unselected = OnboardingFlow.RuntimeFacts(hasAnyRuntime: true, hasSelection: false, runtimesDirExists: true)
        XCTAssertTrue(unselected.summary.contains("none is selected"), unselected.summary)
    }
}

/// The launch history the library shows, built from real `LaunchRecord` values.
final class LaunchHistoryRowsTests: XCTestCase {
    private func record(state: String,
                        exitCode: Int32?,
                        date: TimeInterval,
                        path: String = "/tmp/game.exe",
                        name: String = "Game") -> LaunchRecord {
        LaunchRecord(date: Date(timeIntervalSince1970: date),
                     gameName: name,
                     executablePath: path,
                     backendID: "wine",
                     backendName: "Wine",
                     runtimeDescription: "fixture runtime",
                     arguments: [],
                     workingDirectory: "/tmp",
                     pid: 42,
                     launchDuration: 12,
                     exitCode: exitCode,
                     terminationReason: nil,
                     errorText: nil,
                     state: state,
                     runtimeID: "wine-11.23-REFERENCE_X86_64-napoleon.1.aaaaaaaa",
                     environmentSummary: ["WINEPREFIX": "<redacted>"])
    }

    private func entry(path: String = "/tmp/game.exe") -> GameEntry {
        GameEntry(displayName: "Game",
                  executablePath: path,
                  executableFileName: "game.exe",
                  peMachine: 0x8664,
                  detectedFormat: "PE32+",
                  detectedArchitecture: "x86-64",
                  peFormat: "PE32+",
                  windowsArchs: ["x86_64"],
                  backend: .xboxGDK)
    }

    func testRowsForATitleAreNewestFirstAndLimited() {
        let records = [record(state: "exited", exitCode: 0, date: 100),
                       record(state: "exited", exitCode: 1, date: 300),
                       record(state: "exited", exitCode: 0, date: 200)]
        let rows = LaunchHistoryQuery.rows(for: entry(), records: records, limit: 2)
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows.map { $0.record.date.timeIntervalSince1970 }, [300, 200])
    }

    func testOnlyATrueZeroExitIsASuccess() {
        let success = LaunchHistoryRow(record: record(state: "exited", exitCode: 0, date: 1))
        let failure = LaunchHistoryRow(record: record(state: "exited", exitCode: 1, date: 1))
        let crashed = LaunchHistoryRow(record: record(state: "failed", exitCode: nil, date: 1))
        XCTAssertTrue(success.isRecordedSuccess)
        XCTAssertFalse(failure.isRecordedSuccess)
        XCTAssertFalse(crashed.isRecordedSuccess)
    }

    func testUnknownArchitectureStaysUnknown() {
        let row = LaunchHistoryRow(record: record(state: "exited", exitCode: 0, date: 1))
        XCTAssertEqual(row.architectureLabel, "Unknown")
    }

    func testSummarySaysNothingWasAttemptedRatherThanInventingAResult() {
        let summary = LaunchHistoryQuery.summary(for: entry(), rows: [])
        XCTAssertTrue(summary.contains("Never launched"), summary)
    }

    func testSummaryCountsOnlyRecordedOutcomes() {
        let rows = [record(state: "exited", exitCode: 0, date: 100),
                    record(state: "exited", exitCode: 1, date: 300)].map(LaunchHistoryRow.init)
        let summary = LaunchHistoryQuery.summary(for: entry(), rows: rows)
        XCTAssertTrue(summary.contains("2 recorded launches"), summary)
        XCTAssertTrue(summary.contains("1 exited cleanly"), summary)
    }

    func testEnvironmentSummaryIsShownAsStoredAndStaysRedacted() {
        let row = LaunchHistoryRow(record: record(state: "exited", exitCode: 0, date: 1))
        XCTAssertEqual(row.environmentLines, ["WINEPREFIX=<redacted>"])
    }

    func testOrphanedRecordsAreReportedSeparately() {
        let records = [record(state: "exited", exitCode: 0, date: 1, path: "/tmp/a.exe"),
                       record(state: "exited", exitCode: 0, date: 2, path: "/tmp/b.exe")]
        let orphans = LaunchHistoryQuery.orphaned(records: records, entries: [entry(path: "/tmp/a.exe")])
        XCTAssertEqual(orphans.count, 1)
        XCTAssertEqual(orphans.first?.record.executablePath, "/tmp/b.exe")
    }
}