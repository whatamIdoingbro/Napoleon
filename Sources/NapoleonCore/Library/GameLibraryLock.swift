import Foundation
import Darwin

/// A held `flock` on the library lock file. Exclusive so a second writer
/// waits instead of interleaving, and released by `deinit` as well as
/// explicitly.
final class GameLibraryLock {
    private let fd: Int32
    private var released = false

    private init(fd: Int32) { self.fd = fd }

    static func acquire(_ url: URL) throws -> GameLibraryLock {
        let fd = open(url.path, O_CREAT | O_RDWR, 0o644)
        guard fd >= 0 else {
            throw GameLibraryError.libraryUnavailable("cannot open the library lock file")
        }
        guard flock(fd, LOCK_EX) == 0 else {
            close(fd)
            throw GameLibraryError.libraryUnavailable("cannot lock the library file")
        }
        return GameLibraryLock(fd: fd)
    }

    func release() {
        guard !released else { return }
        released = true
        _ = flock(fd, LOCK_UN)
        close(fd)
    }

    deinit { release() }
}
