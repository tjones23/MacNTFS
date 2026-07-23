import Foundation
import AppKit

/// macOS privacy permissions that affect mounting.
enum SystemAccess {

    /// Opens System Settings directly on the Full Disk Access list.
    static func openFullDiskAccessSettings() {
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!
        NSWorkspace.shared.open(url)
    }

    /// True when a driver failure looks like macOS privacy protection rather than a
    /// problem with the volume.
    ///
    /// Deliberately keyed off the error text alone. Probing a TCC-protected path is
    /// *not* a valid proxy here: `dd if=/dev/diskNsM` keeps returning EPERM on a
    /// removable device even when ntfs-3g mounts that same device successfully, so
    /// a probe-based check reports a problem that does not exist.
    static func looksLikeMissingDiskAccess(_ message: String) -> Bool {
        message.contains("Operation not permitted")
    }
}
