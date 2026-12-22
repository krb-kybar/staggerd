import AppKit

let usage = """
staggerd \(staggerdVersion) – an i3-style tiling window manager for macOS

Usage:
  staggerd                       start the window manager (normally via staggerd.app)
  staggerd --check-config        parse the built-in config and report errors
  staggerd --print-config        print the built-in config
  staggerd --version

Commands for key bindings (as in i3): focus, move, workspace, split, layout, fullscreen,
floating, kill, resize, mode, balance, exec, lock, launcher, reload, restart, exit.
The config is compiled in (Sources/staggerd/BuiltinConfig.swift); staggerd reads no config
file and accepts no commands from other programs.
"""

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var trustTimer: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        if AXIsProcessTrusted() {
            WindowManager.shared.start()
            return
        }
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        logMsg("waiting for Accessibility permission (System Settings → Privacy & Security → Accessibility)")
        trustTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] t in
            if AXIsProcessTrusted() {
                t.invalidate()
                self?.trustTimer = nil
                logMsg("Accessibility permission granted")
                WindowManager.shared.start()
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        WindowManager.shared.restoreAllWindows()
        KeyRemap.clear()
    }
}

// Writing to a closed terminal must not kill the window manager.
signal(SIGPIPE, SIG_IGN)

let arguments = CommandLine.arguments

if arguments.count > 1 {
    switch arguments[1] {
    case "--version", "-v":
        print("staggerd \(staggerdVersion)")
        exit(0)
    case "--help", "-h":
        print(usage)
        exit(0)
    case "--print-config":
        print(Config.builtIn)
        exit(0)
    case "--check-config":
        let c = Config()
        c.parse(Config.builtIn)
        if c.errors.isEmpty {
            print("built-in config: OK")
            exit(0)
        }
        for e in c.errors { print(e) }
        exit(1)
    case "msg":
        FileHandle.standardError.write(Data("staggerd no longer accepts commands from other programs (the socket was removed)\n".utf8))
        exit(2)
    default:
        break
    }
}

// One instance per user: a lock file decides, so two instances started at the same moment
// cannot both win.
if !InstanceLock.acquire() {
    let why = "staggerd is already running, or its lock directory \(InstanceLock.directory) is not private to you"
    FileHandle.standardError.write(Data("\(why)\n".utf8))
    exit(1)
}

// Restore windows on Ctrl-C / `kill` / launchctl stop.
signal(SIGTERM, SIG_IGN)
signal(SIGINT, SIG_IGN)
let signalSources: [DispatchSourceSignal] = [SIGTERM, SIGINT].map { sig in
    let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
    source.setEventHandler { WindowManager.shared.quit() }
    source.resume()
    return source
}

let application = NSApplication.shared
let appDelegate = AppDelegate()
application.delegate = appDelegate
application.setActivationPolicy(.accessory)
application.run()
