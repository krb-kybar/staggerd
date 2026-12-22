import Foundation
import Testing
@testable import staggerd

@Suite struct SpawnTests {
    let dir: String

    init() {
        _ = headless
        dir = makeScratchDirectory()
    }

    /// Runs a command through the spawner and waits for its exit status.
    private func run(_ command: String, env: [String: String] = Spawner.environment()) -> Int32? {
        let done = DispatchSemaphore(value: 0)
        final class Box: @unchecked Sendable { var status: Int32 = -1 }
        let box = Box()
        guard Spawner.run(command, environment: env, onExit: {
            box.status = $0
            done.signal()
        }) != nil else { return nil }
        guard done.wait(timeout: .now() + 20) == .success else { return nil }
        return (box.status & 0x7f) == 0 ? (box.status >> 8) & 0xff : -1
    }

    @Test func thisSystemCanStartCommandsWithoutOurPermissions() {
        // If this fails, exec refuses to run anything rather than hand out the Accessibility grant.
        #expect(Spawner.canDropPermissions)
    }

    @Test func runsShellCommands() throws {
        #expect(run("exit 7") == 7)
        let out = dir + "/out file"
        #expect(run("printf '%s' hello > \(Sanitize.shellQuote(out))") == 0)
        #expect(try String(contentsOfFile: out, encoding: .utf8) == "hello")
        #expect(Spawner.run("") == nil)
        #expect(Spawner.run("a\0b") == nil)
    }

    @Test func childrenAreReapedEvenWhenTheyExitAtOnce() {
        for _ in 0..<20 { #expect(run("true") == 0) }
    }

    @Test func childGetsACleanEnvironmentAndNoDescriptors() throws {
        let env = Spawner.environment(["PATH": "/custom/bin", "DYLD_INSERT_LIBRARIES": "/tmp/evil.dylib",
                                       "DYLD_LIBRARY_PATH": "/tmp", "KEEP": "1"])
        #expect(env["DYLD_INSERT_LIBRARIES"] == nil && env["DYLD_LIBRARY_PATH"] == nil)
        #expect(env["KEEP"] == "1")
        #expect(env["PATH"] == "/custom/bin:" + Spawner.extraPath)

        let out = dir + "/env"
        #expect(run("/usr/bin/env > \(Sanitize.shellQuote(out))", env: env) == 0)
        let seen = try String(contentsOfFile: out, encoding: .utf8)
        #expect(seen.contains("KEEP=1"))
        #expect(!seen.contains("DYLD_"))

        // A descriptor we hold open without close-on-exec must still not reach the child.
        let fd = open("/dev/null", O_RDONLY)
        #expect(fd > 2)
        defer { close(fd) }
        #expect(fcntl(fd, F_GETFD) & FD_CLOEXEC == 0)
        #expect(run("[ ! -e /dev/fd/\(fd) ]") == 0)
        #expect(run("[ -e /dev/fd/1 ]") == 0)
    }

    @Test func signalsIgnoredByStaggerdAreNotIgnoredByChildren() {
        // The daemon ignores SIGTERM/SIGINT/SIGPIPE; a child that inherited that could not be stopped.
        let old = signal(SIGTERM, SIG_IGN)
        defer { signal(SIGTERM, old) }
        #expect(run("kill -TERM $$; sleep 5; exit 0") == -1) // killed by the signal, not exit 0
    }

    /// There is no flag, from any source, that makes exec keep staggerd's permissions.
    @Test func noCommandCanAskForStaggerdsPermissions() {
        // The old opt-in is now just text handed to the shell, which rejects it.
        #expect(Spawner.command(fromExecArguments: "--inherit-permissions true") == "--inherit-permissions true")
        #expect(run("--inherit-permissions true") != 0)
    }

    /// Only checks that the call can be found. Calling it would lock this screen.
    @Test func lockCommandIsAvailableOnThisSystem() {
        #expect(ScreenLock.isAvailable)
        let h = HeadlessWM()
        #expect(h.wm.run("lock") == "ok") // headless: accepted, not performed
    }
}
