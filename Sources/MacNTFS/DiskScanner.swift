import Foundation
import DiskArbitration
import IOKit
import IOKit.storage

// MARK: - DiskArbitration C callbacks
//
// These live at file scope, not as inline closures inside `DiskScanner.start()`.
// A closure formed inside a method of a `@MainActor` type inherits MainActor
// isolation, and DiskArbitration invokes it on its own dispatch queue — which
// trips `swift_task_checkIsolated` and kills the app with SIGTRAP as soon as the
// first callback fires. Closures cannot be marked `nonisolated`, but file-scope
// functions are nonisolated by default, so the isolation check never applies.

private func diskAppearedCallback(_ disk: DADisk, _ context: UnsafeMutableRawPointer?) {
    DiskScanner.bounce(context)
}

private func diskDisappearedCallback(_ disk: DADisk, _ context: UnsafeMutableRawPointer?) {
    DiskScanner.bounce(context)
}

private func diskDescriptionChangedCallback(
    _ disk: DADisk,
    _ keys: CFArray,
    _ context: UnsafeMutableRawPointer?
) {
    DiskScanner.bounce(context)
}

/// GPT partition type used by Windows for NTFS (and also exFAT/FAT32, so it is
/// only treated as NTFS when the filesystem probe agrees).
private let microsoftBasicDataGUID = "EBD0A0A2-B9E5-4433-87C0-68B6B72699C7"
/// MBR partition type. Unambiguous.
private let mbrNTFSContent = "Windows_NTFS"

/// Discovers NTFS partitions on external devices and keeps the list live as
/// drives are plugged in, unplugged, mounted, and unmounted.
@MainActor
final class DiskScanner: ObservableObject {
    @Published private(set) var volumes: [NTFSVolume] = []

    private var session: DASession?
    private var isWatching = false
    private let queue = DispatchQueue(label: "com.macntfs.diskarb")

    /// Creates the DiskArbitration session on first use.
    ///
    /// `rescan()` needs a session too, so this is lazy rather than something only
    /// `start()` sets up — otherwise a rescan before `start()` would silently
    /// report no drives at all.
    @discardableResult
    private func ensureSession() -> DASession? {
        if let session { return session }
        guard let created = DASessionCreate(kCFAllocatorDefault) else { return nil }
        session = created
        return created
    }

    /// Begins watching for drives appearing, disappearing, and changing state.
    func start() {
        guard !isWatching, let session = ensureSession() else { return }
        isWatching = true

        // Route callbacks through our own queue rather than the main run loop so a
        // slow refresh can never wedge the UI.
        DASessionSetDispatchQueue(session, queue)

        let ctx = Unmanaged.passUnretained(self).toOpaque()
        // Matching nil means "every disk"; we filter in `rescan` instead, because a
        // volume can become interesting only *after* it mounts.
        //
        // The handlers are file-scope functions rather than inline closures on
        // purpose — see the note above `diskCallback`.
        DARegisterDiskAppearedCallback(session, nil, diskAppearedCallback, ctx)
        DARegisterDiskDisappearedCallback(session, nil, diskDisappearedCallback, ctx)
        DARegisterDiskDescriptionChangedCallback(session, nil, nil, diskDescriptionChangedCallback, ctx)

        rescan()
    }

    func stop() {
        guard let session, isWatching else { return }
        DASessionSetDispatchQueue(session, nil)
        isWatching = false
    }

    /// Callbacks arrive on `queue`; hop to the main actor before touching state.
    nonisolated fileprivate static func bounce(_ ctx: UnsafeMutableRawPointer?) {
        guard let ctx else { return }
        let scanner = Unmanaged<DiskScanner>.fromOpaque(ctx).takeUnretainedValue()
        Task { @MainActor in scanner.rescan() }
    }

    /// Walks every IOMedia leaf node and keeps the external NTFS ones.
    ///
    /// DiskArbitration has no "list all disks" call, so the enumeration has to come
    /// from IOKit and get bridged into DADisk objects for their descriptions.
    func rescan() {
        guard let session = ensureSession() else { return }

        var found: [NTFSVolume] = []
        var iter: io_iterator_t = 0
        guard IOServiceGetMatchingServices(
            kIOMainPortDefault, IOServiceMatching(kIOMediaClass), &iter
        ) == KERN_SUCCESS else { return }
        defer { IOObjectRelease(iter) }

        var service = IOIteratorNext(iter)
        while service != 0 {
            defer {
                IOObjectRelease(service)
                service = IOIteratorNext(iter)
            }
            guard let disk = DADiskCreateFromIOMedia(kCFAllocatorDefault, session, service),
                  let desc = DADiskCopyDescription(disk) as? [String: Any],
                  let volume = Self.makeVolume(from: desc)
            else { continue }
            found.append(volume)
        }

        found.sort { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
        if found != volumes { volumes = found }
    }

    /// Turns a DiskArbitration description into an `NTFSVolume`, or nil when the
    /// partition is not an external NTFS one.
    private static func makeVolume(from desc: [String: Any]) -> NTFSVolume? {
        guard let bsdName = desc[kDADiskDescriptionMediaBSDNameKey as String] as? String else { return nil }

        // Whole-disk nodes (disk4) describe the device, not a filesystem; only leaf
        // partitions (disk4s1) can hold NTFS.
        let isLeaf = desc[kDADiskDescriptionMediaLeafKey as String] as? Bool ?? false
        guard isLeaf else { return nil }

        // "External" means not an internal device. Removable/ejectable alone would
        // miss external SSDs in enclosures, which are neither.
        let isInternal = desc[kDADiskDescriptionDeviceInternalKey as String] as? Bool ?? true
        guard !isInternal else { return nil }

        let content = desc[kDADiskDescriptionMediaContentKey as String] as? String ?? ""
        let volumeKind = desc[kDADiskDescriptionVolumeKindKey as String] as? String

        // MBR is decisive. GPT reuses one GUID across NTFS/exFAT/FAT32, so there we
        // defer to the filesystem probe that DiskArbitration ran via ntfs.util.
        let isNTFS: Bool
        if content.caseInsensitiveCompare(mbrNTFSContent) == .orderedSame {
            isNTFS = true
        } else if volumeKind?.caseInsensitiveCompare("ntfs") == .orderedSame {
            isNTFS = true
        } else if content.caseInsensitiveCompare(microsoftBasicDataGUID) == .orderedSame {
            // Unmounted and unprobed: nothing here proves it is NTFS, so skip it
            // rather than offer a mount that would fail.
            isNTFS = false
        } else {
            isNTFS = false
        }
        guard isNTFS else { return nil }

        let mountPoint = (desc[kDADiskDescriptionVolumePathKey as String] as? URL)?.path
        let vendor = (desc[kDADiskDescriptionDeviceVendorKey as String] as? String ?? "")
            .trimmingCharacters(in: .whitespaces)
        let model = (desc[kDADiskDescriptionDeviceModelKey as String] as? String ?? "")
            .trimmingCharacters(in: .whitespaces)
        let mount = mountInfo(for: mountPoint)

        return NTFSVolume(
            bsdName: bsdName,
            volumeName: desc[kDADiskDescriptionVolumeNameKey as String] as? String ?? "",
            deviceDescription: [vendor, model].filter { !$0.isEmpty }.joined(separator: " "),
            deviceProtocol: desc[kDADiskDescriptionDeviceProtocolKey as String] as? String ?? "",
            size: desc[kDADiskDescriptionMediaSizeKey as String] as? UInt64 ?? 0,
            mountPoint: mountPoint,
            mountKind: mount.fsType,
            state: mount.state
        )
    }

    /// Asks the kernel about a mount point.
    ///
    /// `DAVolumePath` says *whether* a volume is mounted, and `DAVolumeKind` reports
    /// what the filesystem probe guessed — neither says whether it is writable or
    /// which VFS actually took the mount. statfs answers both.
    private static func mountInfo(for mountPoint: String?) -> (state: VolumeState, fsType: String?) {
        guard let mountPoint else { return (.unmounted, nil) }
        var fs = statfs()
        guard statfs(mountPoint, &fs) == 0 else { return (.unmounted, nil) }

        let fsType = withUnsafePointer(to: fs.f_fstypename) {
            $0.withMemoryRebound(to: CChar.self, capacity: Int(MFSTYPENAMELEN)) { String(cString: $0) }
        }
        let state: VolumeState = (fs.f_flags & UInt32(MNT_RDONLY)) != 0 ? .readOnly : .readWrite
        return (state, fsType)
    }
}
