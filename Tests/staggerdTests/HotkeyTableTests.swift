import CoreGraphics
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
