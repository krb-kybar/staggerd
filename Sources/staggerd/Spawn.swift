import Foundation

/// Starts shell commands.
///
/// macOS charges what a child process does to its "responsible process", which for anything
/// staggerd starts would be staggerd. Every program launched from a key binding or from the
/// launcher would then be allowed to use staggerd's Accessibility
/// grant: read other apps' windows and send keystrokes. So children are started with that
/// responsibility disclaimed (the same call Chromium, VS Code and Terminal use): they are
/// judged by their own identity and their own grants.
///
/// There is deliberately no way to opt a command out of this.
enum Spawner {
    static let extraPath = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"

    private typealias DisclaimFn = @convention(c) (UnsafeMutablePointer<posix_spawnattr_t?>, Int32) -> Int32
    // RTLD_DEFAULT is ((void *) -2) on Darwin.
    private static let disclaim: DisclaimFn? = {
        guard let p = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_spawnattrs_setdisclaim") else { return nil }
        return unsafeBitCast(p, to: DisclaimFn.self)
    }()

    /// Whether this macOS lets us start children without our permissions.
    static var canDropPermissions: Bool { disclaim != nil }

    /// The shell command that follows `exec`: i3's `--no-startup-id` is accepted and
    /// dropped, the rest is kept verbatim.
    static func command(fromExecArguments text: String) -> String {
        let flag = "--no-startup-id"
        var rest = text.trimmingCharacters(in: .whitespaces)
        while rest.hasPrefix(flag) {
            let after = rest.dropFirst(flag.count)
            guard after.isEmpty || after.first == " " || after.first == "\t" else { break }
            rest = after.trimmingCharacters(in: .whitespaces)
        }
        return rest
    }

    static func environment(_ base: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        var env = base
        env["PATH"] = (env["PATH"].map { "\($0):" } ?? "") + extraPath
        // Never hand a dynamic-linker override on to a child.
        for key in env.keys where key.hasPrefix("DYLD_") { env[key] = nil }
        return env
    }

    /// Runs `command` with /bin/sh, without staggerd's permissions. Returns the child's pid,
    /// or nil when it could not be started. If this macOS cannot drop the permissions, the
    /// command is refused rather than run with them.
    @discardableResult
    static func run(_ command: String, environment env: [String: String] = environment(),
                    onExit: ((Int32) -> Void)? = nil) -> pid_t? {
        guard !command.isEmpty, !command.utf8.contains(0) else { return nil }

        var attr: posix_spawnattr_t?
        guard posix_spawnattr_init(&attr) == 0 else { return nil }
        defer { posix_spawnattr_destroy(&attr) }
        var actions: posix_spawn_file_actions_t?
        guard posix_spawn_file_actions_init(&actions) == 0 else { return nil }
        defer { posix_spawn_file_actions_destroy(&actions) }

        // Children get default signal handling (staggerd itself ignores SIGTERM/SIGINT/SIGPIPE),
        // their own process group, and none of our file descriptors.
        var allSignals = sigset_t()
        sigfillset(&allSignals)
        var noSignals = sigset_t()
        sigemptyset(&noSignals)
        posix_spawnattr_setsigdefault(&attr, &allSignals)
        posix_spawnattr_setsigmask(&attr, &noSignals)
        posix_spawnattr_setpgroup(&attr, 0)
        let flags = POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT
        posix_spawnattr_setflags(&attr, Int16(flags))
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&actions, 1, "/dev/null", O_WRONLY, 0)
        posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", O_WRONLY, 0)

        guard let disclaim, disclaim(&attr, 1) == 0 else {
            // The command itself is never logged: text typed into the launcher may hold secrets.
            logMsg("exec refused: cannot start a command without staggerd's permissions on this macOS")
            return nil
        }

        let argv: [UnsafeMutablePointer<CChar>?] = ["/bin/sh", "-c", command].map { strdup($0) } + [nil]
        let envp: [UnsafeMutablePointer<CChar>?] = env
            .filter { !$0.key.isEmpty && !$0.key.contains("=") && !$0.key.utf8.contains(0) && !$0.value.utf8.contains(0) }
            .map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer {
            for p in argv { free(p) }
            for p in envp { free(p) }
        }

        var pid: pid_t = 0
        let rc = posix_spawn(&pid, "/bin/sh", &actions, &attr, argv, envp)
        guard rc == 0 else {
            logMsg("exec failed:", String(cString: strerror(rc)))
            return nil
        }
        reap(pid, onExit)
        return pid
    }

    /// Collects the exit status so finished children do not pile up as zombies.
    private static func reap(_ pid: pid_t, _ onExit: ((Int32) -> Void)?) {
        let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .global())
        source.setEventHandler {
            var status: Int32 = 0
            while waitpid(pid, &status, 0) < 0 && errno == EINTR {}
            source.cancel()
            onExit?(status)
        }
        source.resume()
    }
}
