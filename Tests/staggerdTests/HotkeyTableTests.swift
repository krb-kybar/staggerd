import CoreGraphics
import Foundation
import Testing
@testable import staggerd

@Suite struct HotkeyTableTests {
    private let bindings = [
        KeyBinding(modifiers: [.maskCommand], keyCode: 0x22, command: "launcher all"),
        KeyBinding(modifiers: [.maskCommand, .maskShift], keyCode: 0x0C, command: "kill"),
    ]

    @Test func matchesKeyAndExactModifiers() {
        let t = HotkeyTable(bindings: bindings, launcherOpen: false)
        #expect(t.command(code: 0x0C, flags: [.maskCommand, .maskShift]) == "kill")
        #expect(t.command(code: 0x0C, flags: [.maskCommand]) == nil)
        #expect(t.command(code: 0x0D, flags: [.maskCommand, .maskShift]) == nil)
        // Flags that are not modifiers we bind on (caps lock, numeric pad) are ignored.
        #expect(t.command(code: 0x0C, flags: [.maskCommand, .maskShift, .maskAlphaShift, .maskNumericPad]) == "kill")
    }

    @Test func openLauncherKeepsEveryKeyButItsOwn() {
        let t = HotkeyTable(bindings: bindings, launcherOpen: true)
        #expect(t.command(code: 0x0C, flags: [.maskCommand, .maskShift]) == nil)
        #expect(t.command(code: 0x22, flags: [.maskCommand]) == "launcher all")
    }

    @Test func emptyTableSwallowsNothing() {
        #expect(HotkeyTable().command(code: 0x22, flags: [.maskCommand]) == nil)
    }
}

@Suite struct KeyRouterTests {
    private let i: UInt16 = 0x22, q: UInt16 = 0x0C, h: UInt16 = 0x04, s: UInt16 = 0x01

    private func router(launcherOpen: Bool = false) -> KeyRouter {
        var r = KeyRouter()
        r.table = HotkeyTable(bindings: [
            KeyBinding(modifiers: [.maskCommand], keyCode: i, command: "launcher all"),
            KeyBinding(modifiers: [.maskCommand], keyCode: q, command: "kill"),
            KeyBinding(modifiers: [.maskCommand], keyCode: h, command: "focus left"),
        ], launcherOpen: launcherOpen)
        return r
    }

    private func key(_ code: UInt16, _ flags: CGEventFlags = [], isRepeat: Bool = false) throws -> CGEvent {
        let e = try #require(CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true))
        e.flags = flags
        e.setIntegerValueField(.keyboardEventAutorepeat, value: isRepeat ? 1 : 0)
        return e
    }

    private func codes(_ events: [CGEvent]) -> [UInt16] {
        events.map { UInt16($0.getIntegerValueField(.keyboardEventKeycode)) }
    }

    @Test func onlyDirectionalCommandsRepeat() {
        for c in ["focus left", "move Down", "move right 20 px", "resize grow width 10 px", "focus left; focus up"] {
            #expect(HotkeyTable.isRepeatable(c), "\(c)")
        }
        for c in ["kill", "focus left; kill", "move container to workspace 3", "focus mode_toggle", "workspace next",
                  "exec true", "launcher all", "lock", "floating toggle", ""] {
            #expect(!HotkeyTable.isRepeatable(c), "\(c)")
        }
    }

    @Test func holdingKillClosesOneWindow() throws {
        var r = router()
        #expect(r.route(try key(q, .maskCommand), now: 0) == .run("kill", hold: nil))
        r.commandFinished()
        for n in 1...20 {
            // Swallowed, not passed on: the app must not see Cmd+Q either.
            #expect(r.route(try key(q, .maskCommand, isRepeat: true), now: Double(n)) == .swallow)
        }
        #expect(r.route(try key(q, .maskCommand), now: 30) == .run("kill", hold: nil))
    }

    @Test func repeatsDoNotQueueUpBehindABusyMainThread() throws {
        var r = router()
        #expect(r.route(try key(h, .maskCommand), now: 0) == .run("focus left", hold: nil))
        #expect(r.route(try key(h, .maskCommand, isRepeat: true), now: 0.1) == .swallow)
        r.commandFinished()
        #expect(r.route(try key(h, .maskCommand, isRepeat: true), now: 0.2) == .run("focus left", hold: nil))
        // Repeats of a key that is not bound are none of our business.
        #expect(r.route(try key(s, isRepeat: true), now: 0.3) == .pass)
    }

    @Test func keysTypedWhileTheLauncherOpensAreHeldInOrder() throws {
        var r = router()
        guard case .run("launcher all", let hold?) = r.route(try key(i, .maskCommand), now: 0) else {
            Issue.record("the launcher key did not start a hold")
            return
        }
        #expect(r.route(try key(i, .maskCommand, isRepeat: true), now: 0.1) == .swallow)
        #expect(r.route(try key(s), now: 0.2) == .swallow)
        // Bindings are for the launcher too while it opens, as they are once it is open.
        #expect(r.route(try key(q, .maskCommand), now: 0.3) == .swallow)
        #expect(r.route(try key(0x24, .maskShift), now: 0.4) == .swallow)
        let keys = r.endHold(hold, now: 0.5)
        #expect(codes(keys) == [s, q, 0x24])
        #expect(keys.last?.flags.contains(.maskShift) == true)
        #expect(r.endHold(hold, now: 0.5).isEmpty)
        #expect(r.route(try key(s), now: 0.6) == .pass)
    }

    @Test func aHoldEndsByItselfAndItsKeysAreDropped() throws {
        var r = router()
        guard case .run(_, let hold?) = r.route(try key(i, .maskCommand), now: 0) else {
            Issue.record("no hold")
            return
        }
        #expect(r.route(try key(s), now: 1) == .swallow)
        #expect(r.route(try key(s), now: KeyRouter.holdLimit) == .pass)
        #expect(r.endHold(hold, now: KeyRouter.holdLimit).isEmpty)
    }

    /// What the timer does: it ends the hold, and the late command then finds nothing.
    @Test func anExpiredHoldKeepsNoKeys() throws {
        var r = router()
        guard case .run(_, let hold?) = r.route(try key(i, .maskCommand), now: 0) else {
            Issue.record("no hold")
            return
        }
        let typed = try key(s)
        #expect(r.route(typed, now: 1) == .swallow)
        #expect(r.endHold(hold, now: KeyRouter.holdLimit).isEmpty)
        #expect(r.endHold(hold, now: 1).isEmpty)
        #expect(r.route(typed, now: 1) == .pass)
    }

    @Test func pressingTheLauncherKeyAgainCancelsTheHold() throws {
        var r = router()
        guard case .run(_, let first?) = r.route(try key(i, .maskCommand), now: 0) else {
            Issue.record("no hold")
            return
        }
        #expect(r.route(try key(s), now: 0.1) == .swallow)
        #expect(r.route(try key(i, .maskCommand), now: 0.2) == .run("launcher all", hold: nil))
        #expect(r.route(try key(s), now: 0.3) == .pass)
        // A third press starts a new hold, which the first command must not end.
        guard case .run(_, let third?) = r.route(try key(i, .maskCommand), now: 0.4) else {
            Issue.record("no second hold")
            return
        }
        #expect(r.route(try key(s), now: 0.5) == .swallow)
        #expect(r.endHold(first, now: 0.6).isEmpty)
        #expect(codes(r.endHold(third, now: 0.6)) == [s])
    }

    @Test func closingTheLauncherHoldsNothing() throws {
        var r = router(launcherOpen: true)
        #expect(r.route(try key(i, .maskCommand), now: 0) == .run("launcher all", hold: nil))
        #expect(r.route(try key(s), now: 0.1) == .pass)
    }

    @Test func heldKeysAreBounded() throws {
        var r = router()
        guard case .run(_, let hold?) = r.route(try key(i, .maskCommand), now: 0) else {
            Issue.record("no hold")
            return
        }
        for _ in 0..<(KeyRouter.maxHeldKeys + 50) { #expect(r.route(try key(s), now: 1) == .swallow) }
        #expect(r.endHold(hold, now: 1).count == KeyRouter.maxHeldKeys)
    }
}

/// These use a made-up lock state: the real screen is never locked.
@Suite struct LockConfirmationTests {
    private func confirm(tries: Int, lockedAfter: Int) async -> (locked: Bool, checks: Int) {
        final class Counter: @unchecked Sendable { var n = 0 }
        let counter = Counter()
        let queue = DispatchQueue(label: "lock-test")
        let locked = await withCheckedContinuation { c in
            queue.async {
                ScreenLock.confirm(tries: tries, interval: 0.001, queue: queue, isLocked: {
                    counter.n += 1
                    return counter.n > lockedAfter
                }, done: { c.resume(returning: $0) })
            }
        }
        return (locked, counter.n)
    }

    @Test func aScreenThatLocksIsNotReported() async {
        let atOnce = await confirm(tries: 5, lockedAfter: 0)
        #expect(atOnce.locked && atOnce.checks == 1)
        let late = await confirm(tries: 5, lockedAfter: 3)
        #expect(late.locked && late.checks == 4)
    }

    @Test func aScreenThatStaysOpenIsReported() async {
        let never = await confirm(tries: 5, lockedAfter: .max)
        #expect(!never.locked && never.checks == 5)
    }
}

@Suite struct LauncherChoiceTests {
    private let items: [Launcher.Item] = [
        .app(name: "Safari", url: URL(fileURLWithPath: "/Applications/Safari.app")), .command("git"), .command("ls"),
    ]

    @Test func aProgramNameMayBeFollowedByArguments() {
        #expect(Launcher.program(in: items, typed: "git status")?.name == "git")
        #expect(Launcher.program(in: items, typed: "ls")?.name == "ls")
    }

    @Test func textThatNamesNoProgramIsNotRun() {
        for text in ["", " ", "gti status", "git; true", "$(ls)", "Safari now", "GIT status"] {
            #expect(Launcher.program(in: items, typed: text) == nil, "\(text)")
        }
    }
}
