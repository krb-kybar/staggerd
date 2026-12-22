import Foundation

/// One staggerd per user: a lock file decides, so two instances started at the same moment
/// cannot both win.
///
/// The file lives in a directory only the owner can enter (mode 0700, owner checked, no
/// symlink), not in the world-writable /tmp where another user could squat on the name.
/// staggerd listens on nothing: there is no socket and no other way to send it commands
/// from outside.
enum InstanceLock {
    /// Tests point this at a scratch directory.
    static var directoryOverride: String?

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
            base = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches").path
        }
        return (base as NSString).appendingPathComponent("io.github.staggerd")
    }

    static var path: String { (directory as NSString).appendingPathComponent("staggerd.lock") }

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

    /// Takes the lock and returns the descriptor that holds it, or nil when another holder
    /// has it or the directory is not private. The lock lasts until the descriptor is closed.
    static func take() -> Int32? {
        guard prepareDirectory() else { return nil }
        let f = open(path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard f >= 0 else { return nil }
        if flock(f, LOCK_EX | LOCK_NB) != 0 {
            close(f)
            return nil
        }
        return f
    }

    private static var held: Int32 = -1

    /// Takes the lock for the life of this process. False when another staggerd holds it.
    static func acquire() -> Bool {
        if held >= 0 { return true }
        guard let f = take() else { return false }
        held = f
        return true
    }
}
