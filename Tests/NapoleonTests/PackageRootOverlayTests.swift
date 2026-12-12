import XCTest
import Foundation
@testable import NapoleonCore

/// The package-root mirror is what lets the title find its license archive
/// without touching a single game file. These tests keep it a plan-first,
/// link-only operation that never destroys a working mirror for a missing
/// package.
final class PackageRootOverlayTests: XCTestCase {
    private var scratch: URL!

    override func setUpWithError() throws {
        scratch = try GameFixtures.makeTemporaryDirectory("overlay")
    }

    override func tearDownWithError() throws {
        if let scratch { try? FileManager.default.removeItem(at: scratch) }
    }

    private func makePackage() throws -> URL {
        let package = scratch.appendingPathComponent("package", isDirectory: true)
        let manager = FileManager.default
        try manager.createDirectory(at: package.appendingPathComponent("pack/maps"),
                                    withIntermediateDirectories: true)
        try Data("exe".utf8).write(to: package.appendingPathComponent("game.exe"))
        try Data("licenses".utf8).write(to: package.appendingPathComponent("core_licenses_data.rpf"))
        try Data("map".utf8).write(to: package.appendingPathComponent("pack/maps/city.rpf"))
        let licenseSource = package.appendingPathComponent("pack/core_licenses_data/core_licenses_data.rpf")
        try manager.createDirectory(at: licenseSource.deletingLastPathComponent(),
                                    withIntermediateDirectories: true)
        try Data("pack licenses".utf8).write(to: licenseSource)
        return package
    }

    func testPlanLinksTopLevelEntriesAndPackEntries() throws {
        let package = try makePackage()
        let links = try PackageRootOverlay().plan(package: package)
        let byPath = Dictionary(uniqueKeysWithValues: links.map { ($0.path, $0.target) })

        XCTAssertEqual(byPath["game.exe"], package.appendingPathComponent("game.exe").path)
        XCTAssertEqual(byPath["core_licenses_data.rpf"],
                       package.appendingPathComponent("core_licenses_data.rpf").path)
        XCTAssertEqual(byPath["pack/maps"], package.appendingPathComponent("pack/maps").path)
        XCTAssertEqual(byPath["pack/core_licenses_data"],
                       package.appendingPathComponent("pack/core_licenses_data").path)
        XCTAssertEqual(byPath[PackageRootOverlay.licenseArchivePath],
                       package.appendingPathComponent("core_licenses_data.rpf").path)
        XCTAssertFalse(links.contains { $0.path == "pack" },
                       "pack is mirrored entry by entry, never as one link")
    }

    func testPlanOmitsTheLicenseMappingWithoutItsSource() throws {
        let package = scratch.appendingPathComponent("bare", isDirectory: true)
        try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
        try Data("exe".utf8).write(to: package.appendingPathComponent("game.exe"))
        let links = try PackageRootOverlay().plan(package: package)
        XCTAssertFalse(links.contains { $0.path == PackageRootOverlay.licenseArchivePath })
    }

    func testPlanThrowsForAMissingPackage() {
        let missing = scratch.appendingPathComponent("gone", isDirectory: true)
        XCTAssertThrowsError(try PackageRootOverlay().plan(package: missing)) { error in
            guard case PackageRootOverlay.OverlayError.packageMissing(let path) = error else {
                return XCTFail("unexpected error: \(error)")
            }
            XCTAssertEqual(path, missing.standardizedFileURL.path)
        }
    }

    func testMaterializeCreatesResolvableLinksUnderTheBase() throws {
        let package = try makePackage()
        let base = scratch.appendingPathComponent("overlays", isDirectory: true)
        let root = try PackageRootOverlay().materialize(package: package, base: base)

        XCTAssertTrue(root.path.hasPrefix(base.standardizedFileURL.path + "/"))
        XCTAssertEqual(root.lastPathComponent, PackageRootOverlay.root(forPackage: package,
                                                                       base: base).lastPathComponent)
        let license = root.appendingPathComponent(PackageRootOverlay.licenseArchivePath)
        XCTAssertEqual(try String(contentsOf: license, encoding: .utf8), "licenses")
        let exe = root.appendingPathComponent("game.exe")
        XCTAssertEqual(try String(contentsOf: exe, encoding: .utf8), "exe")
        // The mirror holds links only.
        let entries = try FileManager.default.contentsOfDirectory(atPath: root.path)
        XCTAssertEqual(Set(entries), ["game.exe", "core_licenses_data.rpf", "pack"])
    }

    func testMaterializeRebuildsWithoutDuplicatingStaleLinks() throws {
        let package = try makePackage()
        let base = scratch.appendingPathComponent("overlays", isDirectory: true)
        let overlay = PackageRootOverlay()
        let root = try overlay.materialize(package: package, base: base)
        try FileManager.default.createSymbolicLink(
            atPath: root.appendingPathComponent("stale.link").path,
            withDestinationPath: "/nonexistent")
        _ = try overlay.materialize(package: package, base: base)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("stale.link").path),
                       "a rebuild must not keep an entry the package no longer has")
    }

    func testAMissingPackageNeverDestroysAWorkingMirror() throws {
        let package = try makePackage()
        let base = scratch.appendingPathComponent("overlays", isDirectory: true)
        let overlay = PackageRootOverlay()
        let root = try overlay.materialize(package: package, base: base)
        let marker = root.appendingPathComponent("game.exe")
        XCTAssertTrue(FileManager.default.fileExists(atPath: marker.path))

        try FileManager.default.removeItem(at: package)
        XCTAssertThrowsError(try overlay.materialize(package: package, base: base)) { error in
            guard case PackageRootOverlay.OverlayError.packageMissing = error else {
                return XCTFail("expected packageMissing, got \(error)")
            }
        }
        // The link survives even though its target is gone: check the link
        // itself, not a followed path.
        XCTAssertNoThrow(try FileManager.default.destinationOfSymbolicLink(atPath: marker.path),
                         "the previous mirror is still the last known-good one")
    }

    func testRootIsStablePerPackageAndDistinctBetweenPackages() {
        let base = scratch.appendingPathComponent("overlays", isDirectory: true)
        let a = PackageRootOverlay.root(forPackage: URL(fileURLWithPath: "/games/a"), base: base)
        let b = PackageRootOverlay.root(forPackage: URL(fileURLWithPath: "/games/b"), base: base)
        let again = PackageRootOverlay.root(forPackage: URL(fileURLWithPath: "/games/a"), base: base)
        XCTAssertEqual(a, again)
        XCTAssertNotEqual(a, b)
        XCTAssertTrue(a.path.hasPrefix(base.standardizedFileURL.path + "/"))
    }
}
