import Foundation

/// A tiny i3-msg equivalent over a Unix socket: the client sends one command, the server
/// answers with the result and closes the connection.
enum IPCPaths {
    static var socket: String { "/tmp/staggerd-\(getuid()).sock" }

    static func address() -> sockaddr_un {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let path = socket
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path) - 1
        path.withCString { cstr in
            withUnsafeMutableBytes(of: &addr.sun_path) { buf in
                let n = min(Int(strlen(cstr)), maxLen)
                buf.copyBytes(from: UnsafeRawBufferPointer(start: cstr, count: n))
            }
        }
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        return addr
    }
}

final class IPCServer {
    private var fd: Int32 = -1

    func start() {
        let path = IPCPaths.socket
        unlink(path)
        let sock = socket(AF_UNIX, SOCK_STREAM, 0)
        guard sock >= 0 else {
            logMsg("ipc: socket() failed")
            return
        }
        var addr = IPCPaths.address()
        let size = socklen_t(MemoryLayout<sockaddr_un>.size)
        let bound = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(sock, $0, size) }
        }
        guard bound == 0, listen(sock, 16) == 0 else {
            logMsg("ipc: could not listen on", path)
            close(sock)
            return
        }
        chmod(path, 0o600)
        fd = sock
        let thread = Thread { IPCServer.acceptLoop(sock) }
        thread.name = "staggerd-ipc"
        thread.start()
    }

    func stop() {
        guard fd >= 0 else { return }
        close(fd)
        fd = -1
        unlink(IPCPaths.socket)
    }

    private static func acceptLoop(_ listenFD: Int32) {
        while true {
            let client = accept(listenFD, nil, nil)
            if client < 0 {
                if errno == EINTR { continue }
                return
            }
            var data = Data()
            let bufSize = 4096
            var buf = [UInt8](repeating: 0, count: bufSize)
            while data.count < 1_000_000 {
                let n = read(client, &buf, bufSize)
                if n <= 0 { break }
                data.append(buf, count: n)
            }
            let command = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            var response = ""
            DispatchQueue.main.sync {
                response = WindowManager.shared.run(command)
            }
            response += "\n"
            response.withCString { p in _ = write(client, p, strlen(p)) }
            close(client)
        }
    }
}

enum IPCClient {
    private static func connectToServer() -> Int32? {
        let sock = socket(AF_UNIX, SOCK_STREAM, 0)
        guard sock >= 0 else { return nil }
        var addr = IPCPaths.address()
        let size = socklen_t(MemoryLayout<sockaddr_un>.size)
        let res = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(sock, $0, size) }
        }
        if res != 0 {
            close(sock)
            return nil
        }
        return sock
    }

    static func isServerRunning() -> Bool {
        guard let sock = connectToServer() else { return false }
        shutdown(sock, SHUT_WR) // empty command: server answers "ok"
        let bufSize = 64
        var buf = [UInt8](repeating: 0, count: bufSize)
        _ = read(sock, &buf, bufSize)
        close(sock)
        return true
    }

    /// Sends a command to the running staggerd and prints the answer. Returns the process exit code.
    static func send(_ message: String) -> Int32 {
        guard !message.isEmpty else {
            print("usage: staggerd-msg <command>   e.g. staggerd-msg workspace 2")
            return 2
        }
        guard let sock = connectToServer() else {
            FileHandle.standardError.write("staggerd is not running (no socket at \(IPCPaths.socket))\n".data(using: .utf8)!)
            return 1
        }
        message.withCString { p in _ = write(sock, p, strlen(p)) }
        shutdown(sock, SHUT_WR)
        var data = Data()
        let bufSize = 4096
        var buf = [UInt8](repeating: 0, count: bufSize)
        while true {
            let n = read(sock, &buf, bufSize)
            if n <= 0 { break }
            data.append(buf, count: n)
        }
        close(sock)
        let response = String(decoding: data, as: UTF8.self)
        print(response, terminator: "")
        let trimmed = response.trimmingCharacters(in: .whitespacesAndNewlines)
        let failed = trimmed.hasPrefix("unknown") || trimmed.contains(": expected") || trimmed.hasPrefix("staggerd is not ready")
        return failed ? 1 : 0
    }
}
