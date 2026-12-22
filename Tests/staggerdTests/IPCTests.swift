import Foundation
import Testing
@testable import staggerd

/// These tests point the socket at a scratch directory, so they run one at a time and never
/// touch the socket of a staggerd that is really running.
@Suite(.serialized) final class IPCTests {
    let dir: String
    var servers: [IPCServer] = []
    let calls = Calls()

    final class Calls: @unchecked Sendable {
        private let lock = NSLock()
        private var seen: [String] = []
        func add(_ s: String) { lock.lock(); seen.append(s); lock.unlock() }
        var all: [String] { lock.lock(); defer { lock.unlock() }; return seen }
    }

    init() {
        _ = headless
        dir = makeScratchDirectory() + "/ipc"
        IPCPaths.directoryOverride = dir
    }

    deinit {
        for s in servers { s.stop() }
        IPCPaths.directoryOverride = nil
        try? FileManager.default.removeItem(atPath: (dir as NSString).deletingLastPathComponent)
    }

    private func startServer(_ answer: @escaping (String) -> String = { "echo:" + $0 }) -> IPCServer {
        let calls = self.calls
        let server = IPCServer { command in
            calls.add(command)
            return answer(command)
        }
        #expect(server.start())
        servers.append(server)
        return server
    }

    private func rawConnect() -> Int32 {
        var addr = IPCPaths.address(for: IPCPaths.socket)!
        let s = socket(AF_UNIX, SOCK_STREAM, 0)
        let rc = withUnsafePointer(to: &addr) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(s, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        #expect(rc == 0)
        var on: Int32 = 1
        setsockopt(s, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        return s
    }

    private func mode(_ path: String) -> mode_t {
        var st = stat()
        #expect(lstat(path, &st) == 0)
        return st.st_mode & 0o777
    }

    @Test func roundTripAndPermissions() {
        _ = startServer()
        #expect(IPCClient.request("get_version") == "echo:get_version\n")
        #expect(IPCClient.request("  padded \n") == "echo:padded\n")
        #expect(IPCClient.isServerRunning())
        // Only the owner may enter the directory or connect to the socket.
        #expect(mode(dir) == 0o700)
        #expect(mode(IPCPaths.socket) == 0o600)
        #expect(!IPCPaths.socket.hasPrefix("/tmp/"))
    }

    @Test func socketIsNotInSharedTmpByDefault() {
        IPCPaths.directoryOverride = nil
        defer { IPCPaths.directoryOverride = dir }
        let real = IPCPaths.directory
        #expect(!real.hasPrefix("/tmp/") && !real.hasPrefix("/private/tmp/"))
        #expect(IPCPaths.address(for: IPCPaths.socket) != nil, "socket path too long: \(IPCPaths.socket)")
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
        #expect(!IPCPaths.prepareDirectory())
        #expect(!IPCServer { $0 }.start())
        #expect(IPCClient.request("x") == nil)
        try fm.removeItem(atPath: dir)

        // A plain file in its place.
        fm.createFile(atPath: dir, contents: nil)
        #expect(!IPCPaths.prepareDirectory())
        try fm.removeItem(atPath: dir)

        // Our own directory with loose permissions is tightened, not trusted as it is.
        try fm.createDirectory(atPath: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o777])
        chmod(dir, 0o777)
        #expect(IPCPaths.prepareDirectory())
        #expect(mode(dir) == 0o700)

        // Somebody else's directory.
        #expect(!IPCPaths.directoryIsPrivate("/"))
        #expect(!IPCPaths.directoryIsPrivate("/tmp"))
    }

    @Test func pathsThatDoNotFitAreRefusedNotTruncated() {
        #expect(IPCPaths.address(for: "/" + String(repeating: "a", count: 103)) == nil)
        #expect(IPCPaths.address(for: "/" + String(repeating: "a", count: 102)) != nil)
        #expect(IPCPaths.address(for: "/a\0b") == nil)
        #expect(IPCPaths.address(for: "") == nil)
    }

    @Test func oversizedCommandsAreRejectedUnrun() {
        _ = startServer()
        let s = rawConnect()
        defer { close(s) }
        IPCPaths.configure(s, timeoutSeconds: 10)
        // The server stops reading once the limit is passed, so the write may be cut short.
        IPCPaths.writeAll(s, [UInt8](repeating: UInt8(ascii: "a"), count: IPCPaths.maxMessageBytes + 4096))
        shutdown(s, SHUT_WR)
        let answer = String(decoding: IPCPaths.readAll(s, limit: 1 << 20) ?? [], as: UTF8.self)
        #expect(answer.hasPrefix("error:") || answer.isEmpty)
        #expect(calls.all.isEmpty)
        #expect(IPCClient.send(String(repeating: "a", count: IPCPaths.maxMessageBytes + 1)) == 2)
        #expect(IPCClient.request("still alive") == "echo:still alive\n")
    }

    /// The old server died of SIGPIPE here, leaving every hidden window parked off-screen.
    @Test func clientHangingUpEarlyDoesNotKillTheServer() {
        _ = startServer { _ in String(repeating: "x", count: 4 << 20) }
        for _ in 0..<5 {
            let s = rawConnect()
            IPCPaths.writeAll(s, Array("get_tree".utf8))
            shutdown(s, SHUT_WR)
            close(s) // gone before the 4 MB answer is written
        }
        #expect(IPCClient.request("x")?.utf8.count == (4 << 20) + 1)
    }

    /// An answer that does not arrive whole is "no answer", not an empty success.
    @Test func truncatedAnswerIsNotReportedAsSuccess() {
        _ = startServer { _ in String(repeating: "x", count: (16 << 20) + 10) }
        #expect(IPCClient.request("x") == nil)
    }

    @Test func silentClientDoesNotBlockOthersAndHalfCommandsAreNotRun() {
        _ = startServer()
        let stalled = rawConnect()
        defer { close(stalled) }
        IPCPaths.writeAll(stalled, Array("exec echo half".utf8)) // never finished, never shut down
        let start = Date()
        #expect(IPCClient.request("next") == "echo:next\n")
        #expect(Date().timeIntervalSince(start) < 8)
        #expect(calls.all == ["next"])
    }

    @Test func onlyOneInstanceGetsTheLock() {
        let a = IPCServer { $0 }
        let b = IPCServer { $0 }
        #expect(a.acquireLock())
        #expect(a.acquireLock())
        #expect(!b.acquireLock())
        #expect(mode(IPCPaths.lock) == 0o600)
    }

    @Test func stopRemovesTheSocketAndANewServerCanStart() {
        let first = startServer()
        first.stop()
        #expect(!FileManager.default.fileExists(atPath: IPCPaths.socket))
        #expect(IPCClient.request("x") == nil)
        #expect(!IPCClient.isServerRunning())
        _ = startServer { "second:" + $0 }
        #expect(IPCClient.request("x") == "second:x\n")
    }

    @Test func fuzzRawBytes() {
        // The handler is a headless window manager, as in the real server.
        let h = HeadlessWM()
        for _ in 0..<3 { h.addWindow() }
        let lock = NSLock()
        _ = startServer { command in
            lock.lock()
            defer { lock.unlock() }
            return h.wm.run(command)
        }
        var rng = Fuzz.rng(8)
        for _ in 0..<(300 * Fuzz.scale) {
            let s = rawConnect()
            var bytes = [UInt8]()
            for _ in 0..<Int.random(in: 0...200, using: &rng) { bytes.append(UInt8.random(in: 0...255, using: &rng)) }
            if Bool.random(using: &rng) { bytes += Array(Fuzz.string(&rng).utf8) }
            IPCPaths.configure(s, timeoutSeconds: 10)
            IPCPaths.writeAll(s, bytes)
            if Int.random(in: 0..<10, using: &rng) > 0 { shutdown(s, SHUT_WR) } else { close(s); continue }
            let answer = String(decoding: IPCPaths.readAll(s, limit: 1 << 22) ?? [], as: UTF8.self)
            #expect(!Fuzz.hasControlCharacters(answer, multiline: true), "answer carries control characters: \(answer.unicodeScalars.prefix(80).map { String($0.value, radix: 16) })")
            close(s)
        }
        lock.lock()
        h.checkInvariants("raw IPC fuzz")
        lock.unlock()
        #expect(IPCClient.request("get_version")?.hasPrefix("staggerd ") == true)
    }
}
