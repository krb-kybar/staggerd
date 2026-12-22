import Foundation

/// A tiny i3-msg equivalent over a Unix socket: the client sends one command, the server
/// answers with the result and closes the connection.
///
/// Anything that can write to the socket controls the window manager and can run shell
/// commands (`exec`), so the socket is kept away from other users:
///  - it lives in a directory only the owner can enter (mode 0700, owner checked, no symlink),
///    not in the world-writable /tmp where another user could squat on the name;
///  - both ends check with getpeereid() that the other end runs as the same user.
enum IPCPaths {
    /// Tests point this at a scratch directory.
    static var directoryOverride: String?

    static let maxMessageBytes = 64 * 1024

    /// The per-user temporary directory (/var/folders/…/T). Unlike $TMPDIR it cannot be
    /// redirected through the environment, and it is the same for launchd and for a shell.
    static var directory: String {
        if let directoryOverride { return directoryOverride }
        var buf = [CChar](repeating: 0, count: Int(PATH_MAX))
        let n = confstr(_CS_DARWIN_USER_TEMP_DIR, &buf, buf.count)
        let base: String
        if n > 0, n <= buf.count {
            base = String(cString: buf)
        } else {
            base = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/staggerd").path
        }
        return (base as NSString).appendingPathComponent("io.github.staggerd")
    }

    static var socket: String { (directory as NSString).appendingPathComponent("staggerd.sock") }
    static var lock: String { (directory as NSString).appendingPathComponent("staggerd.lock") }

    /// Creates the directory if needed and checks that only this user can get into it.
    static func prepareDirectory() -> Bool {
        let dir = directory
        if mkdir(dir, 0o700) != 0 && errno != EEXIST { return false }
        return directoryIsPrivate(dir)
    }

    static func directoryIsPrivate(_ dir: String) -> Bool {
        var st = stat()
        // lstat: a symlink here could point into a directory someone else controls.
        guard lstat(dir, &st) == 0 else { return false }
        guard (st.st_mode & S_IFMT) == S_IFDIR, st.st_uid == getuid() else { return false }
        if st.st_mode & 0o077 != 0 {
            guard chmod(dir, 0o700) == 0 else { return false }
        }
        return true
    }

    /// nil when the path does not fit into sockaddr_un (it must never be cut short: a
    /// truncated path is a different file).
    static func address(for path: String) -> sockaddr_un? {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        let capacity = MemoryLayout.size(ofValue: addr.sun_path)
        guard !bytes.isEmpty, bytes.count < capacity, !bytes.contains(0) else { return nil }
        withUnsafeMutableBytes(of: &addr.sun_path) { buf in
            buf.copyBytes(from: bytes)
        }
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        return addr
    }

    /// True when the process at the other end of `fd` runs as this user.
    static func peerIsSameUser(_ fd: Int32) -> Bool {
        var uid: uid_t = 0
        var gid: gid_t = 0
        return getpeereid(fd, &uid, &gid) == 0 && uid == getuid()
    }

    static func configure(_ fd: Int32, timeoutSeconds: Int) {
        var tv = timeval(tv_sec: timeoutSeconds, tv_usec: 0)
        let len = socklen_t(MemoryLayout<timeval>.size)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, len)
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, len)
        // A peer that hangs up early must not kill us with SIGPIPE.
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
    }

    /// Writes all of `bytes`; false if the peer went away or stalled.
    @discardableResult
    static func writeAll(_ fd: Int32, _ bytes: [UInt8]) -> Bool {
        var offset = 0
        while offset < bytes.count {
            let n = bytes[offset...].withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
            if n < 0 && errno == EINTR { continue }
            if n <= 0 { return false }
            offset += n
        }
        return true
    }

    /// Reads until end of stream. nil when more than `limit` bytes arrive, or when the read
    /// fails or times out (a half-received command must not be run).
    static func readAll(_ fd: Int32, limit: Int) -> [UInt8]? {
        var data: [UInt8] = []
        var buf = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = read(fd, &buf, buf.count)
            if n < 0 && errno == EINTR { continue }
            if n < 0 { return nil }
            if n == 0 { break }
            data.append(contentsOf: buf[0..<n])
            if data.count > limit { return nil }
        }
        return data
    }
}

final class IPCServer {
    private var fd: Int32 = -1
    private var wakeFD: Int32 = -1
    private var lockFD: Int32 = -1
    private var boundPath: String?
    private let handler: (String) -> String

    /// `handler` gets one command and returns the answer. It is called on the IPC thread.
    init(handler: @escaping (String) -> String) {
        self.handler = handler
    }

    /// Takes the single-instance lock. False when another staggerd holds it.
    func acquireLock() -> Bool {
        if lockFD >= 0 { return true }
        guard IPCPaths.prepareDirectory() else { return false }
        let f = open(IPCPaths.lock, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard f >= 0 else { return false }
        if flock(f, LOCK_EX | LOCK_NB) != 0 {
            close(f)
            return false
        }
        lockFD = f
        return true
    }

    @discardableResult
    func start() -> Bool {
        guard fd < 0 else { return true }
        // A client that hangs up before reading its answer must not kill the window manager
        // (it would die with windows still parked off-screen). SO_NOSIGPIPE alone is not
        // enough: macOS refuses to set it on a socket whose peer has already gone.
        signal(SIGPIPE, SIG_IGN)
        guard IPCPaths.prepareDirectory() else {
            logMsg("ipc: \(IPCPaths.directory) is not a private directory of this user; IPC disabled")
            return false
        }
        let path = IPCPaths.socket
        guard var addr = IPCPaths.address(for: path) else {
            logMsg("ipc: socket path is too long:", path)
            return false
        }
        unlink(path)
        let sock = socket(AF_UNIX, SOCK_STREAM, 0)
        guard sock >= 0 else {
            logMsg("ipc: socket() failed")
            return false
        }
        _ = fcntl(sock, F_SETFD, FD_CLOEXEC)
        let size = socklen_t(MemoryLayout<sockaddr_un>.size)
        // The socket is born with mode 0600 instead of being narrowed after the fact.
        let oldMask = umask(0o177)
        let bound = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(sock, $0, size) }
        }
        umask(oldMask)
        guard bound == 0, listen(sock, 16) == 0 else {
            logMsg("ipc: could not listen on", path)
            close(sock)
            return false
        }
        var pipeFDs: [Int32] = [-1, -1]
        guard pipe(&pipeFDs) == 0 else {
            close(sock)
            unlink(path)
            return false
        }
        _ = fcntl(pipeFDs[0], F_SETFD, FD_CLOEXEC)
        _ = fcntl(pipeFDs[1], F_SETFD, FD_CLOEXEC)
        _ = fcntl(sock, F_SETFL, O_NONBLOCK)
        fd = sock
        wakeFD = pipeFDs[1]
        boundPath = path
        let handler = self.handler
        let wakeRead = pipeFDs[0]
        let thread = Thread { IPCServer.acceptLoop(sock, wakeRead, handler) }
        thread.name = "staggerd-ipc"
        thread.start()
        return true
    }

    /// Stops listening. The accept thread owns the listening socket and closes it when it
    /// sees the wake pipe close; nothing waits for it, so this is safe to call from a command
    /// that the thread itself is in the middle of serving (`exit`).
    func stop() {
        guard fd >= 0 else { return }
        if let boundPath { unlink(boundPath) }
        boundPath = nil
        close(wakeFD)
        wakeFD = -1
        fd = -1
    }

    private static func acceptLoop(_ listenFD: Int32, _ wakeFD: Int32, _ handler: (String) -> String) {
        defer {
            close(listenFD)
            close(wakeFD)
        }
        while true {
            var fds = [pollfd(fd: listenFD, events: Int16(POLLIN), revents: 0),
                       pollfd(fd: wakeFD, events: Int16(POLLIN), revents: 0)]
            let n = poll(&fds, 2, -1)
            if n < 0 {
                if errno == EINTR { continue }
                return
            }
            if fds[1].revents != 0 { return }
            guard fds[0].revents & Int16(POLLIN) != 0 else {
                if fds[0].revents != 0 { return }
                continue
            }
            let client = accept(listenFD, nil, nil)
            if client < 0 { continue }
            // The accepted socket inherits O_NONBLOCK from the listener; timeouts are used instead.
            _ = fcntl(client, F_SETFL, 0)
            serve(client, handler)
            close(client)
        }
    }

    private static func serve(_ client: Int32, _ handler: (String) -> String) {
        // One slow or silent client must not block the others for long.
        IPCPaths.configure(client, timeoutSeconds: 2)
        guard IPCPaths.peerIsSameUser(client) else {
            logMsg("ipc: refused a connection from another user")
            return
        }
        guard let bytes = IPCPaths.readAll(client, limit: IPCPaths.maxMessageBytes) else {
            IPCPaths.writeAll(client, Array("error: command too long or incomplete\n".utf8))
            return
        }
        let command = String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        let response = handler(command) + "\n"
        IPCPaths.writeAll(client, Array(response.utf8))
    }
}

enum IPCClient {
    private static func connectToServer() -> Int32? {
        let path = IPCPaths.socket
        guard IPCPaths.directoryIsPrivate(IPCPaths.directory), var addr = IPCPaths.address(for: path) else { return nil }
        let sock = socket(AF_UNIX, SOCK_STREAM, 0)
        guard sock >= 0 else { return nil }
        IPCPaths.configure(sock, timeoutSeconds: 10)
        let size = socklen_t(MemoryLayout<sockaddr_un>.size)
        let res = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(sock, $0, size) }
        }
        // Never talk to a socket some other user is listening on.
        if res != 0 || !IPCPaths.peerIsSameUser(sock) {
            close(sock)
            return nil
        }
        return sock
    }

    /// True when a staggerd from before the socket moved is still listening in /tmp. It
    /// takes no lock file, so without this check a second window manager would start next
    /// to it. Nothing is sent to that socket.
    static func legacyServerIsRunning() -> Bool {
        guard var addr = IPCPaths.address(for: "/tmp/staggerd-\(getuid()).sock") else { return false }
        let sock = socket(AF_UNIX, SOCK_STREAM, 0)
        guard sock >= 0 else { return false }
        defer { close(sock) }
        let res = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(sock, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        return res == 0 && IPCPaths.peerIsSameUser(sock)
    }

    static func isServerRunning() -> Bool {
        guard let sock = connectToServer() else { return false }
        shutdown(sock, SHUT_WR) // empty command: server answers "ok"
        _ = IPCPaths.readAll(sock, limit: 64)
        close(sock)
        return true
    }

    /// Sends `message` and returns the answer, or nil when no server is listening or the
    /// answer did not arrive whole (timeout, over the size limit): an unknown outcome must
    /// not look like an empty, successful one.
    static func request(_ message: String) -> String? {
        guard let sock = connectToServer() else { return nil }
        defer { close(sock) }
        guard IPCPaths.writeAll(sock, Array(message.utf8)) else { return nil }
        shutdown(sock, SHUT_WR)
        guard let bytes = IPCPaths.readAll(sock, limit: 16 * 1024 * 1024) else { return nil }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// Sends a command to the running staggerd and prints the answer. Returns the process exit code.
    static func send(_ message: String) -> Int32 {
        guard !message.isEmpty else {
            print("usage: staggerd-msg <command>   e.g. staggerd-msg workspace 2")
            return 2
        }
        guard message.utf8.count <= IPCPaths.maxMessageBytes else {
            FileHandle.standardError.write(Data("command too long\n".utf8))
            return 2
        }
        guard let response = request(message) else {
            FileHandle.standardError.write(Data("staggerd is not running or did not answer (socket: \(IPCPaths.socket))\n".utf8))
            return 1
        }
        print(response, terminator: "")
        let trimmed = response.trimmingCharacters(in: .whitespacesAndNewlines)
        let failed = trimmed.hasPrefix("unknown") || trimmed.hasPrefix("error:") || trimmed.contains(": expected")
            || trimmed.hasPrefix("staggerd is not ready")
        return failed ? 1 : 0
    }
}
