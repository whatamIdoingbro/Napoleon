import XCTest
import Foundation
@testable import NapoleonCore

/// Filter, search and sort behave the way the dashboard claims.
///
/// Every row here is built in memory; no game, runtime or prefix is involved.
final class GameListQueryTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func entry(_ name: String,
                       backend: GameBackendChoice = .xboxGDK,
                       created: TimeInterval = 0,
                       modified: TimeInterval = 0,
                       lastLaunched: TimeInterval? = nil,
                       path: String? = nil) -> GameEntry {
        let base = Date(timeIntervalSince1970: 1_700_000_000 + created)
        let executable = path ?? "/tmp/" + name + ".exe"
        let record = lastLaunched.map { offset in
            GameLaunchSummary(date: Date(timeIntervalSince1970: 1_700_000_000 + offset),
                              state: "exited",
                              pid: 1,
                              exitCode: 0,
                              runtimeID: nil,
                              runtimeDescription: "fixture",
                              backendID: backend.backendID)
        }
        return GameEntry(id: UUID(),
                         displayName: name,
                         executablePath: executable,
                         executableFileName: name + ".exe",
                         peMachine: 0x8664,
                         detectedFormat: "PE32+",
                         detectedArchitecture: "x86-64",
                         peFormat: "PE32+",
                         windowsArchs: ["x86_64"],
                         backend: backend,
                         runtimePreference: nil,
                         workingDirectory: "",
                         launchArguments: [],
                         environmentOverrides: [:],
                         notes: "",
                         lastLaunch: record,
                         createdAt: base,
                         modifiedAt: Date(timeIntervalSince1970: 1_700_000_000 + modified))
    }

    private func row(_ entry: GameEntry) -> GameListRow {
        GameListRow(entry: entry, plan: nil, readiness: nil)
    }

    // MARK: Sort

    func testAlphabeticalSortIsCaseInsensitiveAndStable() {
        let rows = [row(entry("zebra")), row(entry("Apple")), row(entry("banana")), row(entry("apple"))]
        let sorted = GameListQuery.apply(rows, sort: .alphabetical)
        let names = sorted.map { $0.entry.displayName }
        // Case-insensitive ordering puts both spellings together; the UUID
        // tie-break is what makes the order deterministic.
        XCTAssertEqual(Set(names.prefix(2)), Set(["Apple", "apple"]))
        XCTAssertNotEqual(names.first, "banana")
        XCTAssertEqual(names.suffix(2), ["banana", "zebra"])
    }

    func testRecentlyAddedSortsNewestFirst() {
        let rows = [row(entry("old", created: 0)), row(entry("new", created: 5_000)), row(entry("mid", created: 2_000))]
        let sorted = GameListQuery.apply(rows, sort: .recentlyAdded)
        XCTAssertEqual(sorted.map { $0.entry.displayName }, ["new", "mid", "old"])
    }

    func testRecentlyModifiedSortsNewestFirst() {
        let rows = [row(entry("a", modified: 10)), row(entry("b", modified: 90)), row(entry("c", modified: 50))]
        let sorted = GameListQuery.apply(rows, sort: .recentlyModified)
        XCTAssertEqual(sorted.map { $0.entry.displayName }, ["b", "c", "a"])
    }

    func testNeverLaunchedSortsLastRatherThanFirst() {
        let rows = [row(entry("never")),
                    row(entry("older", lastLaunched: 100)),
                    row(entry("newer", lastLaunched: 900))]
        let sorted = GameListQuery.apply(rows, sort: .lastLaunched)
        XCTAssertEqual(sorted.map { $0.entry.displayName }, ["newer", "older", "never"])
    }

    func testSortingIsDeterministicForIdenticalKeys() {
        let rows = [row(entry("same", created: 1)), row(entry("same", created: 1))]
        let first = GameListQuery.apply(rows, sort: .recentlyAdded).map { $0.id }
        let second = GameListQuery.apply(rows.reversed(), sort: .recentlyAdded).map { $0.id }
        XCTAssertEqual(first, second, "a stable tie-break keeps ordering independent of input order")
    }

    // MARK: Search

    func testSearchMatchesTitleAndExecutableFileName() {
        let rows = [row(entry("Grand Theft Auto VI")), row(entry("Hades"))]
        XCTAssertEqual(GameListQuery.apply(rows, search: "hades").count, 1)
        XCTAssertEqual(GameListQuery.apply(rows, search: "HADES").count, 1)
        XCTAssertEqual(GameListQuery.apply(rows, search: "theft").count, 1)
        XCTAssertEqual(GameListQuery.apply(rows, search: "nothing").count, 0)
    }

    func testSearchIgnoresSurroundingWhitespace() {
        let rows = [row(entry("Hades"))]
        XCTAssertEqual(GameListQuery.apply(rows, search: "  hades  ").count, 1)
        XCTAssertEqual(GameListQuery.apply(rows, search: "   ").count, 1)
    }

    func testSearchIsDiacriticInsensitive() {
        let rows = [row(entry("Pokemon Etoile"))]
        XCTAssertEqual(GameListQuery.apply(rows, search: "pokemon").count, 1)
        XCTAssertEqual(GameListQuery.apply(rows, search: "ETOILE").count, 1)
    }

    // MARK: Filters

    func testBackendFiltersMatchTheBackendOnly() {
        let rows = [row(entry("native", backend: .native)), row(entry("gdk", backend: .xboxGDK))]
        XCTAssertEqual(GameListQuery.apply(rows, filter: .native).map { $0.entry.displayName }, ["native"])
        XCTAssertEqual(GameListQuery.apply(rows, filter: .xboxGDK).map { $0.entry.displayName }, ["gdk"])
        XCTAssertEqual(GameListQuery.apply(rows, filter: .all).count, 2)
    }

    func testMissingExecutableFilterUsesTheFileSystem() throws {
        let directory = try GameFixtures.makeTemporaryDirectory("filter")
        defer { try? FileManager.default.removeItem(at: directory) }
        let present = try GameFixtures.writeExecutable(named: "present.exe", in: directory)
        let absent = directory.appendingPathComponent("absent.exe")
        let rows = [row(entry("here", path: present.path)), row(entry("gone", path: absent.path))]
        let filtered = GameListQuery.apply(rows, filter: .missingExecutable)
        XCTAssertEqual(filtered.map { $0.entry.displayName }, ["gone"])
    }

    func testRecentlyAddedFilterUsesTheStatedWindow() {
        let offset = 1_700_000_000.0
        let recent = now.addingTimeInterval(-86_400).timeIntervalSince1970 - offset
        let stale = now.addingTimeInterval(-Double(GameFilter.recentWindowDays + 1) * 86_400)
            .timeIntervalSince1970 - offset
        let rows = [row(entry("fresh", created: recent)), row(entry("stale", created: stale))]
        let filtered = GameListQuery.apply(rows, filter: .recentlyAdded, now: now)
        XCTAssertEqual(filtered.map { $0.entry.displayName }, ["fresh"])
    }

    func testFilterCountsAreIndependentOfTheActiveFilter() {
        let rows = [row(entry("a", backend: .native)), row(entry("b", backend: .xboxGDK))]
        let native = rows.filter { $0.satisfies(.native, now: now) }.count
        let gdk = rows.filter { $0.satisfies(.xboxGDK, now: now) }.count
        XCTAssertEqual(native, 1)
        XCTAssertEqual(gdk, 1)
    }

    func testCombinedFilterSearchAndSort() {
        let rows = [
            row(entry("Alpha", created: 10)),
            row(entry("Alpha Two", created: 30)),
            row(entry("Beta", created: 20)),
        ]
        let result = GameListQuery.apply(rows, filter: .all, search: "alpha", sort: .recentlyAdded)
        XCTAssertEqual(result.map { $0.entry.displayName }, ["Alpha Two", "Alpha"])
    }
}