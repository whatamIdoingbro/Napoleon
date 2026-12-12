import XCTest
import Foundation
@testable import NapoleonCore

/// Executable inspection for the browser: what a chosen file really is,
/// with no execution and no claim that a valid header means "launchable".
final class ExecutableInspectionTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = try GameFixtures.makeTemporaryDirectory("inspect")
    }

    override func tearDownWithError() throws {
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    // MARK: Valid images

    func testInspectsPC64Executable() throws {
        let url = try GameFixtures.writeExecutable(named: "My Game.exe", in: directory)
        let inspection = ExecutableInspector.inspect(url)
        XCTAssertNil(inspection.problem)
        XCTAssertTrue(inspection.hasValidPESignature)
        XCTAssertTrue(inspection.isWindowsExecutable)
        XCTAssertEqual(inspection.format, .peX64)
        XCTAssertEqual(inspection.machine, 0x8664)
        XCTAssertEqual(inspection.peFormat, "PE32+")
        XCTAssertEqual(inspection.subsystem, 2)
        XCTAssertEqual(inspection.architectureLabel, "x86-64")
        XCTAssertEqual(inspection.windowsArchs, ["x86_64"])
        XCTAssertEqual(inspection.fileName, "My Game.exe")
        XCTAssertEqual(inspection.path, url.path)
        XCTAssertGreaterThan(inspection.fileSize, 0)
    }

    func testDetectsPE32X86Executable() throws {
        let url = try GameFixtures.writeExecutable(named: "Old Game.exe",
                                                   machine: 0x014C,
                                                   subsystem: 3,
                                                   in: directory)
        let inspection = ExecutableInspector.inspect(url)
        XCTAssertNil(inspection.problem)
        XCTAssertEqual(inspection.format, .peX86)
        XCTAssertEqual(inspection.peFormat, "PE32")
        XCTAssertEqual(inspection.subsystem, 3)
        XCTAssertTrue(inspection.subsystemLabel.hasPrefix("Windows CUI"), inspection.subsystemLabel)
        XCTAssertEqual(inspection.windowsArchs, ["i386"])
    }

    func testDetectsARM64Executable() throws {
        let url = try GameFixtures.writeExecutable(named: "Arm Game.exe",
                                                   machine: 0xAA64,
                                                   in: directory)
        let inspection = ExecutableInspector.inspect(url)
        XCTAssertNil(inspection.problem)
        XCTAssertEqual(inspection.format, .peArm64)
        XCTAssertEqual(inspection.windowsArchs, ["arm64"])
    }

    func testUnknownMachineIsReportedNotGuessed() throws {
        let url = try GameFixtures.writeExecutable(named: "Odd Game.exe",
                                                   machine: 0x9999,
                                                   in: directory)
        let inspection = ExecutableInspector.inspect(url)
        XCTAssertEqual(inspection.format, .unknown)
        XCTAssertNotNil(inspection.problem, "An unsupported machine is not silently accepted")
        XCTAssertNil(inspection.machine.map { _ in () }.flatMap { _ in inspection.problem == nil ? Optional(()) : nil })
        XCTAssertEqual(inspection.windowsArchs, [])
    }

    // MARK: Malformed input

    func testEmptyFileIsRefused() throws {
        let url = directory.appendingPathComponent("Empty.exe")
        try Data().write(to: url)
        let inspection = ExecutableInspector.inspect(url)
        XCTAssertEqual(inspection.problem, .emptyFile)
        XCTAssertFalse(inspection.hasValidPESignature)
    }

    func testNonPEFileIsRefused() throws {
        let url = directory.appendingPathComponent("notes.exe")
        try Data("this is not an executable".utf8).write(to: url)
        let inspection = ExecutableInspector.inspect(url)
        XCTAssertEqual(inspection.problem, .notAWindowsExecutable)
        XCTAssertFalse(inspection.isWindowsExecutable)
    }

    func testTruncatedHeaderIsRefusedWithoutCrashing() throws {
        // A DOS stub whose PE offset points far beyond the end of the file.
        var data = Data(repeating: 0, count: 0x60)
        data[0] = 0x4D; data[1] = 0x5A
        GameFixtures.put(UInt32(0x7FFF_FFF0), at: 0x3C, in: &data)
        let url = directory.appendingPathComponent("Truncated.exe")
        try data.write(to: url)
        let inspection = ExecutableInspector.inspect(url)
        XCTAssertNotNil(inspection.problem)
        XCTAssertFalse(inspection.isWindowsExecutable)
    }

    func testMegabytePEOffsetDoesNotReadOutOfBounds() throws {
        var data = GameFixtures.peData()
        GameFixtures.put(UInt32(0xFFFF_FFFF), at: 0x3C, in: &data)
        let url = directory.appendingPathComponent("Overflow.exe")
        try data.write(to: url)
        let inspection = ExecutableInspector.inspect(url)
        XCTAssertNil(inspection.machine)
        XCTAssertNotNil(inspection.problem)
    }

    func testNonWindowsMachOBinaryIsNotAWindowsExecutable() throws {
        let url = directory.appendingPathComponent("App.bin")
        try Data([0xCF, 0xFA, 0xED, 0xFE, 0x0C, 0x00, 0x00, 0x01]).write(to: url)
        let inspection = ExecutableInspector.inspect(url)
        XCTAssertEqual(inspection.format, .machOArm64)
        XCTAssertFalse(inspection.isWindowsExecutable)
        XCTAssertNotNil(inspection.problem)
    }

    // MARK: Paths and access

    func testMissingFileIsReportedAsMissing() {
        let url = directory.appendingPathComponent("Gone.exe")
        let inspection = ExecutableInspector.inspect(url)
        XCTAssertEqual(inspection.problem, .missing)
        XCTAssertFalse(inspection.isWindowsExecutable)
    }

    func testDirectoryIsNotAFile() throws {
        let url = directory.appendingPathComponent("Folder.exe", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let inspection = ExecutableInspector.inspect(url)
        XCTAssertEqual(inspection.problem, .notAFile)
    }

    func testUnicodeAndSpacesInPathArePreserved() throws {
        let name = "Русская игра — Наполеон ✓.exe"
        let url = try GameFixtures.writeExecutable(named: name, in: directory)
        let inspection = ExecutableInspector.inspect(url)
        XCTAssertNil(inspection.problem)
        XCTAssertEqual(inspection.fileName, name)
        XCTAssertEqual(inspection.path, url.path)
        XCTAssertTrue(inspection.path.hasSuffix(name))
    }

    func testPathWithSpacesResolvesItsWorkingDirectory() throws {
        let folder = directory.appendingPathComponent("Games With Spaces", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = try GameFixtures.writeExecutable(named: "A Game With Spaces.exe", in: folder)
        let inspection = ExecutableInspector.inspect(url)
        XCTAssertEqual(ExecutableInspector.defaultWorkingDirectory(for: inspection),
                       folder.path)
    }

    func testExternalVolumePathIsInspectedWithoutCopying() throws {
        // A mounted external volume is modelled as an arbitrary absolute path:
        // nothing in inspection may require the file to live under /Users, and
        // no write, move or copy may happen anywhere near it.
        let volume = try GameFixtures.makeTemporaryDirectory("volume")
        defer { try? FileManager.default.removeItem(at: volume) }
        let games = volume.appendingPathComponent("Games/Some Title", isDirectory: true)
        try FileManager.default.createDirectory(at: games, withIntermediateDirectories: true)
        let url = try GameFixtures.writeExecutable(named: "Game.exe", in: games)
        let before = try FileManager.default.contentsOfDirectory(atPath: games.path)
        let inspection = ExecutableInspector.inspect(url)
        let after = try FileManager.default.contentsOfDirectory(atPath: games.path)
        XCTAssertNil(inspection.problem)
        XCTAssertEqual(inspection.path, url.path)
        XCTAssertEqual(before, after, "Inspection must not create, copy or remove files")
    }

    // MARK: Cancellation

    func testCancelledSelectionProducesNoInspection() {
        // A dismissed picker returns no URL; the browser calls this instead of
        // fabricating an entry for a path the user never chose.
        XCTAssertNil(ExecutableInspector.resultAfterCancellation())
    }

    func testInspectionNeverExecutesTheChosenFile() throws {
        // A file that would be destructive if run: inspection must be read-only,
        // so the marker it would write stays absent.
        let marker = directory.appendingPathComponent("executed.txt")
        let script = directory.appendingPathComponent("Bomb.exe")
        var data = GameFixtures.peData()
        let payload = Data("#!/bin/sh\ntouch \(marker.path)\n".utf8)
        data.append(payload)
        try data.write(to: script)
        _ = ExecutableInspector.inspect(script)
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path),
                       "Inspection must never run the executable")
    }
}
