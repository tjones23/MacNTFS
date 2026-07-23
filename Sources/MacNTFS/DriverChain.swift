import Foundation

/// The `ntfs-3g` binary that performs read-write NTFS mounts.
struct NTFSDriver: Equatable {
    /// Absolute path to the `ntfs-3g` executable.
    let executable: String

    var name: String { "ntfs-3g" }

    /// Builds the privileged shell command that mounts `device` at `mountPoint`.
    ///
    /// `ntfs-3g` runs as root, so something has to stop every file from landing
    /// root-owned and leaving the Finder unable to write. There are two mutually
    /// exclusive ways to do that, and combining them is fatal:
    ///
    ///   * `uid=`/`gid=` — ntfs-3g maps ownership to the login user and turns on
    ///     FUSE's `default_permissions`.
    ///   * `defer_permissions` — macFUSE skips POSIX checks entirely.
    ///
    /// Passing both makes macFUSE bail out with
    /// "'default_permissions' can't be used with 'defer_permissions' (21)".
    /// We use the first: it yields real ownership, so `ls -l` shows the right user.
    func mountCommand(
        device: String,
        mountPoint: String,
        volumeName: String,
        uid: uid_t,
        gid: gid_t
    ) -> String {
        let options = [
            "rw",
            "local",                // show up under Locations in the Finder sidebar
            "allow_other",          // the mount runs as root; let the login user in
            "auto_xattr",           // store macOS extended attributes in NTFS streams
            "noappledouble",        // skip ._ turds so Windows sees a clean drive
            "noatime",
            "nosuid",               // never honour setuid bits from a foreign volume
            "nodev",                // ...or device nodes
            "big_writes",
            "uid=\(uid)",
            "gid=\(gid)",
            "volname=\(volumeName)",
        ].joined(separator: ",")

        return [
            Shell.shellQuote(executable),
            Shell.shellQuote(device),
            Shell.shellQuote(mountPoint),
            "-o", Shell.shellQuote(options),
        ].joined(separator: " ")
    }
}

/// Locates the installed `ntfs-3g` driver.
///
/// macOS 26 ships no NTFS write support of its own — `/System/Library/Filesystems/ntfs.fs`
/// contains only the `ntfs.util` probe and the Boot Camp formatter, with no
/// `mount_ntfs` binary — so writing NTFS requires ntfs-3g on top of macFUSE.
enum DriverChain {

    /// Homebrew prefixes for both architectures, plus the manual-install location.
    private static let searchPaths = [
        "/opt/homebrew/bin/ntfs-3g",
        "/usr/local/bin/ntfs-3g",
        "/opt/homebrew/sbin/ntfs-3g",
        "/usr/local/sbin/ntfs-3g",
    ]

    static func locate() -> NTFSDriver? {
        guard let path = searchPaths.first(where: { FileManager.default.isExecutableFile(atPath: $0) })
        else { return nil }
        return NTFSDriver(executable: path)
    }

    static var isMacFUSEInstalled: Bool {
        FileManager.default.fileExists(atPath: "/Library/Filesystems/macfuse.fs")
    }

    /// Shown in the UI when a prerequisite is missing.
    static var installHint: String {
        if !isMacFUSEInstalled {
            return "brew install --cask macfuse   (then reboot and allow the system extension)"
        }
        return "brew install gromgit/fuse/ntfs-3g-mac"
    }
}
