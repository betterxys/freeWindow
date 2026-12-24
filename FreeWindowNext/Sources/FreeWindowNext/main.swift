import AppKit
import Darwin
import Foundation

/// Single-instance guard (B6): bundleId check + flock on ~/.freewindow/next.instance.lock (NEVER touches legacy LocalCollectorInstanceLease!).
private func acquireSingleInstanceLock() -> Int32? {
    let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".freewindow", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let lockPath = dir.appendingPathComponent("next.instance.lock").path
    let fd = open(lockPath, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
    guard fd >= 0 else { return nil }
    if flock(fd, LOCK_EX | LOCK_NB) != 0 {
        close(fd)
        return nil
    }
    return fd
}

let existing = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "com.freewindow.next")
if existing.count > 1 {
    fputs("[FreeWindowNext] Already running; exiting duplicate instance.\n", stderr)
    exit(0)
}

guard let _lockFD = acquireSingleInstanceLock() else {
    fputs("[FreeWindowNext] Instance lock held; exiting duplicate instance.\n", stderr)
    exit(0)
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = AppDelegate()
app.delegate = delegate
app.run()
