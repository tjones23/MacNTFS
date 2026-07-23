import Foundation

/// How an NTFS volume is currently usable.
enum VolumeState: Equatable {
    /// Not mounted at all — no driver has claimed it.
    case unmounted
    /// Mounted, but the filesystem is read-only. Finder will refuse writes.
    case readOnly
    /// Mounted read-write. This is the goal state.
    case readWrite

    var label: String {
        switch self {
        case .unmounted: return "Not mounted"
        case .readOnly: return "Read-only"
        case .readWrite: return "Read & write"
        }
    }

    var symbol: String {
        switch self {
        case .unmounted: return "eject.circle"
        case .readOnly: return "lock.circle"
        case .readWrite: return "checkmark.circle.fill"
        }
    }
}

/// An NTFS partition discovered on an external device.
struct NTFSVolume: Identifiable, Equatable {
    /// e.g. "disk4s1" — stable for the life of the connection, so it works as the identity.
    let bsdName: String
    /// Label written into the NTFS filesystem, e.g. "Media".
    let volumeName: String
    /// Human-readable device, e.g. "General USB Flash Disk".
    let deviceDescription: String
    /// Transport, e.g. "USB".
    let deviceProtocol: String
    /// Partition size in bytes.
    let size: UInt64
    /// Where it is mounted right now, or nil when unmounted.
    let mountPoint: String?
    /// Whichever VFS is backing the mount, e.g. "macfuse" or "ntfs".
    let mountKind: String?
    let state: VolumeState

    var id: String { bsdName }

    var devicePath: String { "/dev/\(bsdName)" }

    var displayName: String { volumeName.isEmpty ? bsdName : volumeName }

    var formattedSize: String {
        let f = ByteCountFormatter()
        f.countStyle = .file
        return f.string(fromByteCount: Int64(size))
    }

    /// True when the mount is backed by FUSE, which is the only way to get NTFS
    /// writes on modern macOS. Useful for explaining *why* a volume is writable.
    var isFUSEBacked: Bool { mountKind == "macfuse" || mountKind == "osxfuse" }
}
