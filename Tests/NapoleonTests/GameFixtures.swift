import XCTest
import Foundation
@testable import NapoleonCore

// MARK: - Synthetic PE fixtures (§15.51)
//
// Every executable used by the game-library tests is built here in memory:
// a real game, a real prefix and a real runtime are never involved.

enum GameFixtures {
    /// A minimal but structurally valid PE image.
    static func peData(machine: UInt16 = 0x8664,
                       magic: UInt16? = nil,
                       subsystem: UInt16 = 2,
                       totalSize: Int = 0x400) -> Data {
        var data = Data(repeating: 0, count: max(totalSize, 0x200))
        let pe = (magic ?? (machine == 0x014C ? 0x10B : 0x20B))
        data[0] = 0x4D; data[1] = 0x5A
        put(UInt32(0x80), at: 0x3C, in: &data)
        data[0x80] = 0x50; data[0x81] = 0x45; data[0x82] = 0; data[0x83] = 0
        put(machine, at: 0x84, in: &data)
        put(UInt16(1), at: 0x86, in: &data)
        put(UInt16(240), at: 0x94, in: &data)
        put(pe, at: 0x98, in: &data)
        put(subsystem, at: 0x98 + 68, in: &data)
        if data.count > totalSize { data = data.prefix(totalSize) }
        return data
    }

    static func put<T: FixedWidthInteger>(_ value: T, at offset: Int, in data: inout Data) {
        guard offset >= 0, offset + MemoryLayout<T>.size <= data.count else { return }
        withUnsafeBytes(of: value.littleEndian) { bytes in
            for (index, byte) in bytes.enumerated() { data[offset + index] = byte }
        }
    }

    /// Writes a synthetic executable into `directory` and returns its URL.
    @discardableResult
    static func writeExecutable(named name: String = "Fixture Game.exe",
                                machine: UInt16 = 0x8664,
                                subsystem: UInt16 = 2,
                                in directory: URL) throws -> URL {
        let url = directory.appendingPathComponent(name)
        try peData(machine: machine, subsystem: subsystem).write(to: url)
        return url
    }

    static func makeTemporaryDirectory(_ label: String = "game") throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("napoleon-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// A stand-in backend list. Availability comes from these values and
    /// nothing else, so a test can state exactly what the machine "has".
    static func backends(native: BackendStatus = .ready,
                         gdk: BackendStatus = .unavailable) -> [BackendInfo] {
        [
            BackendInfo(id: NativeMacBackend.backendID, name: "Native macOS execution",
                        status: native, formats: ["Mach-O"], note: "fixture"),
            BackendInfo(id: XboxGDKBackend.backendID, name: XboxGDKBackend.backendName,
                        status: gdk, formats: ["PE"], note: "fixture"),
        ]
    }

    static let windowsArchs = ["x86_64"]
}