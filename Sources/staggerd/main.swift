import AppKit

let usage = """
staggerd \(staggerdVersion) – an i3-style tiling window manager for macOS

Usage:
  staggerd                       start the window manager (normally via staggerd.app)
  staggerd msg <command>         send a command to the running instance
  staggerd-msg <command>         same as above (symlink installed by install.sh)
  staggerd --check-config        parse the config file and report errors
  staggerd --print-default-config
  staggerd --version

Commands (as in i3): focus, move, workspace, split, layout, fullscreen, floating,
kill, resize, mode, balance, exec, lock, reload, restart, exit, get_workspaces, get_tree.
Config file: ~/.config/staggerd/config  (override with $STAGGERD_CONFIG)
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
        WindowManager.shared.ipc.stop()
        KeyRemap.clear()
    }
}

// Writing to a closed terminal or socket must not kill the window manager.
signal(SIGPIPE, SIG_IGN)

let arguments = CommandLine.arguments
let invokedName = (arguments.first.map { ($0 as NSString).lastPathComponent }) ?? "staggerd"

if invokedName == "staggerd-msg" {
    exit(IPCClient.send(arguments.dropFirst().joined(separator: " ")))
}

if arguments.count > 1 {
    switch arguments[1] {
    case "msg":
        exit(IPCClient.send(arguments.dropFirst(2).joined(separator: " ")))
    case "--version", "-v":
        print("staggerd \(staggerdVersion)")
        exit(0)
    case "--help", "-h":
        print(usage)
        exit(0)
    case "--print-default-config":
        print(Config.defaultConfig)
        exit(0)
    case "--check-config":
        let c = Config.load()
        if c.errors.isEmpty {
            print("\(Config.path.path): OK")
            exit(0)
        }
        for e in c.errors { print(e) }
        exit(1)
    default:
        break
    }
}

if IPCClient.legacyServerIsRunning() {
    FileHandle.standardError.write(Data("an older staggerd is still running; quit it first (pkill -x staggerd)\n".utf8))
    exit(1)
}

// One instance per user: a lock file decides, so two instances started at the same moment
// cannot both win, and a stale socket is no obstacle.
if !WindowManager.shared.ipc.acquireLock() {
    let why = IPCClient.isServerRunning()
        ? "staggerd is already running"
        : "staggerd could not take its lock in \(IPCPaths.directory) (already running, or the directory is not private to you)"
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
