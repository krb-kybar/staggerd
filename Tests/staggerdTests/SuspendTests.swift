import AppKit
import Testing
@testable import staggerd

@Suite struct SuspendTests {
    private func describe(_ n: Node) -> String {
        if let w = n as? WindowNode { return "\(w.window.id)" }
        guard let c = n as? Container else { return "?" }
        return "\(c.layout.rawValue)(" + c.children.map { "\(describe($0)):\(Int(($0.fraction * 100).rounded()))" }.joined(separator: " ") + ")"
    }

    private func state(_ wm: WindowManager) -> [String] {
        wm.workspaces.map { "\($0.name)@\($0.screenID) \(describe($0)) f\($0.floating.map { $0.id }) focus \($0.lastFocusedWindow?.id ?? 0)" }
            + wm.monitors.map { "\($0.id) shows \($0.workspace.name)" } + ["focused \(wm.focusedMonitorID)"]
    }

    /// Windows on three workspaces, one of them hidden, with a nested split and a float.
    private func desk() -> HeadlessWM {
        let h = HeadlessWM()
        h.addWindow()
        h.addWindow()
        _ = h.wm.run("split v")
        h.addWindow()
        _ = h.wm.run("workspace 3")
        h.addWindow()
        h.addWindow(floating: true)
        _ = h.wm.run("workspace 2")
        h.addWindow()
        return h
    }

    @Test func layoutSurvivesWindowsVanishingJustBeforeTheLock() {
        let h = desk()
        let before = state(h.wm)
        for w in Array(h.wm.windows.values) { h.wm.removeWindow(w) }
        #expect(h.wm.windows.isEmpty)
        h.wm.suspend()
        #expect(state(h.wm) == before)
        h.checkInvariants("suspend")
        h.wm.resume()
        #expect(state(h.wm) == before)
    }

    @Test func windowsClosedLongBeforeTheLockStayClosed() {
        let h = desk()
        h.wm.removeWindow(h.wm.windows[1]!)
        let before = state(h.wm)
        h.wm.suspend(now: Date().addingTimeInterval(60))
        #expect(state(h.wm) == before)
        #expect(h.wm.windows[1] == nil)
    }

    @Test func newWindowsAreKeptWhenTheLayoutIsRestored() {
        let h = desk()
        for w in Array(h.wm.windows.values) { h.wm.removeWindow(w) }
        let new = h.addWindow()
        h.wm.suspend()
        #expect(h.wm.windows.count == 7)
        #expect(h.wm.windows[new.id] === new)
        h.checkInvariants("suspend with a new window")
    }

    @Test func missingWindowsGetTimeToComeBackAfterUnlocking() {
        let h = desk()
        let now = Date()
        h.wm.suspend(now: now)
        h.wm.resume(now: now)
        #expect(!h.wm.mayRemoveMissing(1, now: now.addingTimeInterval(1)))
        #expect(h.wm.mayRemoveMissing(1, now: now.addingTimeInterval(60)))
        h.wm.unconfirmed.remove(1) // reported by its app
        #expect(h.wm.mayRemoveMissing(1, now: now.addingTimeInterval(1)))
    }

    @Test func returningMonitorShowsTheSameWorkspace() {
        let h = HeadlessWM()
        let wm = h.wm
        wm.focusedMonitorID = 2
        h.addWindow() // workspace 2
        _ = wm.run("workspace 5")
        h.addWindow()
        let screens = wm.monitors.map { (id: $0.id, frame: $0.frame, visibleFrame: $0.visibleFrame) }
        wm.updateMonitors([screens[0]])
        wm.applyLayoutNow()
        wm.updateMonitors([]) // all displays gone for a moment
        #expect(wm.monitors.count == 1)
        wm.updateMonitors(screens)
        wm.applyLayoutNow()
        #expect(wm.monitors.map { $0.workspace.name } == ["1", "5"])
        h.checkInvariants("monitor returned")
    }

    @Test func parkedWindowsFollowTheirMonitor() {
        let h = HeadlessWM(monitors: 1)
        let w = h.addWindow()
        _ = h.wm.run("workspace 2")
        #expect(w.hiddenOffscreen)
        let small = CGRect(x: 0, y: 0, width: 1000, height: 700)
        h.wm.updateMonitors([(id: 1, frame: small, visibleFrame: small)])
        #expect(w.expectedFrame?.origin == CGPoint(x: 999, y: 699))
    }

    @Test func theLogNamesWindowsByNumberOnly() {
        let w = HeadlessWM().addWindow(app: "Secret")
        #expect(w.logName == "window #\(w.id)")
    }

    @Test func commandAIsLeftToApps() {
        let c = Config()
        c.parse(Config.builtIn)
        #expect(c.errors.isEmpty)
        #expect(!Config.builtIn.contains("\nbindsym $mod+a "))
    }
}
