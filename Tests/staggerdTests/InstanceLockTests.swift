import Foundation
import Testing
@testable import staggerd

/// These tests point the lock at a scratch directory, so they run one at a time and never
/// touch the lock of a staggerd that is really running.
@Suite(.serialized) final class InstanceLockTests {
    let dir: String

    init() {
        _ = headless
        dir = makeScratchDirectory() + "/lock"
        InstanceLock.directoryOverride = dir
    }

    deinit {
        InstanceLock.directoryOverride = nil
        try? FileManager.default.removeItem(atPath: (dir as NSString).deletingLastPathComponent)
    }

    private func mode(_ path: String) -> mode_t {
        var st = stat()
        return lstat(path, &st) == 0 ? st.st_mode & 0o777 : 0
    }

    @Test func lockIsNotInSharedTmpByDefault() {
        InstanceLock.directoryOverride = nil
        defer { InstanceLock.directoryOverride = dir }
        let real = InstanceLock.directory
        #expect(!real.hasPrefix("/tmp/") && !real.hasPrefix("/private/tmp/"))
        // The parent is the per-user temporary directory: ours, and closed to everyone else.
        var st = stat()
        #expect(stat((real as NSString).deletingLastPathComponent, &st) == 0)
        #expect(st.st_uid == getuid())
        #expect(st.st_mode & 0o077 == 0)
    }

    @Test func refusesADirectoryThatIsNotPrivate() throws {
        let fm = FileManager.default
        // A symlink where the directory should be: could lead anywhere.
        let target = dir + "-target"
        try fm.createDirectory(atPath: target, withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: dir, withDestinationPath: target)
        #expect(!InstanceLock.prepareDirectory())
        #expect(InstanceLock.take() == nil)
        try fm.removeItem(atPath: dir)

        // A plain file in its place.
        fm.createFile(atPath: dir, contents: nil)
        #expect(!InstanceLock.prepareDirectory())
        try fm.removeItem(atPath: dir)

        // Our own directory with loose permissions is tightened, not trusted as it is.
        try fm.createDirectory(atPath: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o777])
        chmod(dir, 0o777)
        #expect(InstanceLock.prepareDirectory())
        #expect(mode(dir) == 0o700)

        // Somebody else's directory.
        #expect(!InstanceLock.directoryIsPrivate("/"))
        #expect(!InstanceLock.directoryIsPrivate("/tmp"))
    }

    @Test func onlyOneHolderGetsTheLock() throws {
        let first = try #require(InstanceLock.take())
        #expect(InstanceLock.take() == nil)
        #expect(mode(InstanceLock.path) == 0o600)
        // Nothing but the lock file is created: no socket, nothing to connect to.
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir) == ["staggerd.lock"])
        close(first)
        // The lock belongs to the open file, and a child that another test is starting at
        // this moment holds a copy of our descriptor until it execs. So the lock can outlive
        // close() by an instant: wait for it rather than expect it at once.
        var second = InstanceLock.take()
        let deadline = Date().addingTimeInterval(5)
        while second == nil, Date() < deadline {
            usleep(1000)
            second = InstanceLock.take()
        }
        close(try #require(second))
    }

    @Test func aSymlinkAtTheLockPathIsNotFollowed() throws {
        #expect(InstanceLock.prepareDirectory())
        let elsewhere = dir + "-elsewhere"
        try FileManager.default.createSymbolicLink(atPath: InstanceLock.path, withDestinationPath: elsewhere)
        #expect(InstanceLock.take() == nil)
        #expect(!FileManager.default.fileExists(atPath: elsewhere))
    }
}
