import Foundation
import AppKit

/// Unmounts FUSE-backed NTFS volumes before the machine sleeps.
///
/// Background: macFUSE's kernel extension can leave `IOMediaBSDClient` unable to
/// quiesce when the system sleeps with a FUSE volume still mounted. The watchdog
/// then panics the machine:
///
///     panic: busy timeout[1], (60s): 'IOMediaBSDClient' @IOService.cpp:5986
///
/// Detaching the volume first removes the mount the kext would otherwise have to
/// tear down mid-sleep.
///
/// This narrows the window; it does not close it. The fault is in the kext, and no
/// userspace code can make a kext panic impossible — in particular this cannot help
/// when the app is not running, or when the volume is too busy to unmount in the
/// short grace period the system allows before sleeping.
@MainActor
final class SleepGuard {
    /// Supplies the volumes to detach. Set by the app once the scanner exists.
    var volumesProvider: () -> [NTFSVolume] = { [] }
    /// Called after unmounting so the UI can refresh.
    var onChange: () -> Void = {}

    private var observer: NSObjectProtocol?

    func start() {
        guard observer == nil else { return }
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.detachBeforeSleep() }
        }
    }

    func stop() {
        guard let observer else { return }
        NSWorkspace.shared.notificationCenter.removeObserver(observer)
        self.observer = nil
    }

    private func detachBeforeSleep() {
        // Only FUSE-backed mounts are implicated. macOS's own read-only FSKit mount
        // is not, and unmounting it would be a pointless annoyance.
        let atRisk = volumesProvider().filter { $0.isFUSEBacked && $0.mountPoint != nil }
        guard !atRisk.isEmpty else { return }

        for volume in atRisk {
            // Run synchronously: the system does not wait on async work here, and a
            // detached task would very likely lose the race with sleep.
            _ = try? Shell.run("/usr/sbin/diskutil", ["unmount", volume.devicePath])
            Self.reapOrphanedDriver(for: volume.devicePath)
        }
        onChange()
    }

    /// Kills an ntfs-3g process still holding a device after its mount is gone.
    ///
    /// An orphaned FUSE daemon keeps the IOMedia object busy, which is exactly the
    /// state that produces the quiesce timeout. We saw a real instance of this
    /// earlier: a driver process still running for a device that no longer existed.
    nonisolated static func reapOrphanedDriver(for devicePath: String) {
        guard let output = try? Shell.run("/bin/ps", ["-Ao", "pid=,command="]) else { return }
        for line in output.split(separator: "\n") {
            let text = String(line)
            guard text.contains("ntfs-3g"), text.contains(devicePath) else { continue }
            guard let pid = Int32(text.trimmingCharacters(in: .whitespaces)
                .prefix(while: \.isNumber)) else { continue }
            // Still mounted means it is doing its job; leave it alone.
            if isMounted(devicePath) { return }
            kill(pid, SIGTERM)
        }
    }

    private nonisolated static func isMounted(_ devicePath: String) -> Bool {
        guard let mounts = try? Shell.run("/sbin/mount", []) else { return false }
        return mounts.contains(devicePath + " on ")
    }
}
