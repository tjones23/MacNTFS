import Foundation
import AppKit

enum MountError: LocalizedError {
    case noDriver
    case mountPointUnavailable(String)

    var errorDescription: String? {
        switch self {
        case .noDriver:
            return """
            No NTFS write driver found. macOS cannot write to NTFS on its own. Install one with:

            \(DriverChain.installHint)
            """
        case .mountPointUnavailable(let path):
            return "Could not find a free mount point near \(path)."
        }
    }
}

/// Mounts NTFS volumes read-write with ntfs-3g and reveals them in the Finder.
@MainActor
final class MountManager: ObservableObject {
    @Published private(set) var busyVolumeID: String?
    @Published var lastError: String?
    /// Set when the failure was really a missing Full Disk Access grant, so the
    /// alert can offer to open the right settings pane.
    @Published var errorIsMissingDiskAccess = false

    /// Driver detected at launch. Re-read via `refreshDriver()` after an install.
    @Published private(set) var driver: NTFSDriver? = DriverChain.locate()

    func refreshDriver() { driver = DriverChain.locate() }

    /// Brings `volume` to a read-write state, then opens it in the Finder.
    ///
    /// An already-writable volume is opened without touching the mount, since there
    /// is no reason to disturb a driver that is working. Pass `force` to take the
    /// volume over with ntfs-3g anyway.
    func mountReadWriteAndReveal(
        _ volume: NTFSVolume,
        force: Bool = false,
        rescan: @escaping () -> Void
    ) async {
        if !force, volume.state == .readWrite, let mountPoint = volume.mountPoint {
            reveal(mountPoint)
            return
        }

        guard let driver else {
            lastError = MountError.noDriver.localizedDescription
            return
        }

        busyVolumeID = volume.id
        defer { busyVolumeID = nil }

        do {
            let mountPoint = try await Task.detached {
                try Self.performMount(volume: volume, driver: driver)
            }.value

            // The DiskArbitration callback will fire on its own, but rescanning now
            // means the UI is correct by the time the Finder window opens.
            rescan()
            reveal(mountPoint)
        } catch ShellError.cancelled {
            // The user dismissed the password prompt; not worth an error banner.
        } catch {
            let message = error.localizedDescription
            if SystemAccess.looksLikeMissingDiskAccess(message) {
                errorIsMissingDiskAccess = true
                lastError = """
                macOS blocked access to /dev/\(volume.bsdName).

                Grant MacNTFS access to removable volumes (or Full Disk Access), then \
                quit and reopen the app — privacy grants only take effect at launch.

                If ntfs-3g also claims the partition is in an unsafe state and needs \
                Windows shut down properly, ignore that: it prints the same advice \
                whenever the device cannot be opened, before reading the filesystem.
                """
            } else {
                errorIsMissingDiskAccess = false
                lastError = message
            }
        }
    }

    /// Unmounts any existing mount, then mounts read-write. Returns the mount
    /// point. Runs off the main actor.
    private nonisolated static func performMount(volume: NTFSVolume, driver: NTFSDriver) throws -> String {
        let mountPoint = try chooseMountPoint(for: volume)

        var steps: [String] = []
        // Any existing mount owns the device and must release it first. `|| true`
        // keeps an already-unmounted volume from failing the whole chain.
        if volume.mountPoint != nil {
            steps.append("/usr/sbin/diskutil unmount \(Shell.shellQuote(volume.devicePath)) || true")
        }
        steps.append("/bin/mkdir -p \(Shell.shellQuote(mountPoint))")
        steps.append(driver.mountCommand(
            device: volume.devicePath,
            mountPoint: mountPoint,
            volumeName: volume.displayName,
            // Capture the *login* user's ids, not root's — the mount runs under sudo.
            uid: getuid(),
            gid: getgid()
        ))

        try Shell.runPrivileged(
            steps.joined(separator: " && "),
            prompt: "MacNTFS needs your administrator password to mount “\(volume.displayName)” with read and write access."
        )
        return mountPoint
    }

    /// Picks `/Volumes/<name>`, adding a numeric suffix if that path is taken by a
    /// different volume.
    private nonisolated static func chooseMountPoint(for volume: NTFSVolume) throws -> String {
        // Strip characters that would break out of /Volumes or confuse the Finder.
        let sanitized = volume.displayName
            .components(separatedBy: CharacterSet(charactersIn: "/:\0"))
            .joined(separator: "-")
            .trimmingCharacters(in: .whitespaces)
        let base = sanitized.isEmpty ? volume.bsdName : sanitized

        let fm = FileManager.default
        for suffix in 0...20 {
            let candidate = suffix == 0 ? "/Volumes/\(base)" : "/Volumes/\(base) \(suffix)"
            // The volume's own mount point counts as free: this runs before the
            // unmount, so the path is occupied by the very volume we are about to
            // release. Without this a read-only drive at /Volumes/Media would come
            // back as "/Volumes/Media 1".
            if candidate == volume.mountPoint { return candidate }
            if !fm.fileExists(atPath: candidate) { return candidate }
            // An empty leftover directory from a previous mount is fine to reuse.
            if let contents = try? fm.contentsOfDirectory(atPath: candidate), contents.isEmpty {
                return candidate
            }
        }
        throw MountError.mountPointUnavailable("/Volumes/\(base)")
    }

    /// Unmounts a volume so the drive can be pulled safely.
    func eject(_ volume: NTFSVolume, rescan: @escaping () -> Void) async {
        busyVolumeID = volume.id
        defer { busyVolumeID = nil }
        do {
            _ = try await Task.detached {
                try Shell.run("/usr/sbin/diskutil", ["unmount", volume.devicePath])
            }.value
            rescan()
        } catch {
            lastError = error.localizedDescription
        }
    }

    func reveal(_ mountPoint: String) {
        NSWorkspace.shared.open(URL(fileURLWithPath: mountPoint))
    }
}
