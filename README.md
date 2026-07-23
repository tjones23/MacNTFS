# MacNTFS

A small macOS app that finds external NTFS drives and mounts them **read-write**, then
opens them in the Finder.

## Why this is needed

macOS 26 mounts NTFS automatically, but **read-only**. Plugging in an NTFS drive
gives you a mount like:

```
/dev/disk13s1 on /Volumes/Media (ntfs, local, nodev, nosuid, read-only, noowners, noatime, fskit)
```

Note `fskit`: the driver is now an FSKit module rather than a kext, which is why
`/System/Library/Filesystems/ntfs.fs` contains only `ntfs.util` (a probe helper) and
`BootCampFormatter`, with no `mount_ntfs` binary. There is still no write support at
any layer, so writing to NTFS requires a third-party driver.

This app unmounts the read-only FSKit mount and remounts the volume read-write with
[`ntfs-3g`](https://github.com/tuxera/ntfs-3g) on top of macFUSE.

## Requirements

```bash
brew install --cask macfuse
brew install gromgit/fuse/ntfs-3g-mac
```

Homebrew *core* also has an `ntfs-3g` formula, but it is marked `depends_on :linux`
and will refuse to install on macOS. The `gromgit/fuse` tap is the macOS build, and
it ships a prebuilt `arm64_tahoe` bottle.

macFUSE installs a system extension; after installing it you will need to reboot and
approve it in System Settings → General → Login Items & Extensions.

### Privacy permission (required)

Grant MacNTFS access to removable volumes — System Settings → Privacy & Security →
Files and Folders (or Full Disk Access) — then **quit and reopen the app**. Privacy
grants only take effect at launch.

Without it, ntfs-3g cannot open the device and reports:

```
Error opening '/dev/disk4s1': Operation not permitted
Failed to mount '/dev/disk4s1': Operation not permitted
The NTFS partition is in an unsafe state. Please resume and shutdown
Windows fully (no hibernation or fast restarting), or mount the volume
read-only with the 'ro' mount option. (14)
```

**Ignore the hibernation advice.** ntfs-3g prints it whenever the device cannot be
opened, before it has read anything — so it says nothing about the actual state of
your filesystem. The app detects this case and reports the real cause.

> **Do not use `dd` to test for this.** `dd if=/dev/diskNsM` keeps returning
> "Operation not permitted" on a removable device even when ntfs-3g mounts that same
> device successfully. It is not a valid proxy for what the driver needs, and it will
> send you chasing a permissions problem you do not have.

## Building

```bash
./Scripts/build-app.sh
```

The project is generated from `project.yml` by [XcodeGen](https://github.com/yonaskolb/XcodeGen).
Edit `project.yml`, not the `.xcodeproj`, then run `xcodegen generate`.

To work in Xcode, open **`MacNTFS.xcodeproj`** — not a Swift package. An SPM
`executableTarget` produces a bare binary with no `Info.plist` and no
`com.apple.security.get-task-allow` entitlement, so the debugger cannot attach to it
and the app does not behave like a real app.

## How it works

| Component | Role |
| --- | --- |
| `DiskScanner` | Enumerates `IOMedia` nodes via IOKit, bridges each to a `DADisk`, and keeps the list live through DiskArbitration callbacks. |
| `DriverChain` | Locates the `ntfs-3g` executable. |
| `MountManager` | Unmounts, then remounts read-write, and reveals the volume in the Finder. |
| `PrivilegedShell` | Runs the mount as root behind the standard macOS admin prompt. |

A volume is treated as NTFS when the partition type says so (`Windows_NTFS` on MBR)
or when the filesystem probe reports `ntfs`. Mount state comes from `statfs` rather
than DiskArbitration, because `DAVolumeKind` reports what the *probe* guessed, not
which VFS actually took the mount or whether it is writable.

### Privileges

`/dev/disk4s1` and friends are `root:operator` mode 640, so mounting genuinely
requires root. Without a Developer ID certificate an `SMJobBless` privileged helper
is not possible, so the app shells out through `osascript ... with administrator
privileges` and you get one password prompt per mount.

A `NOPASSWD` sudoers rule would remove that prompt, but it is a real privilege
escalation path — anyone able to run `ntfs-3g` as root could mount a crafted NTFS
image over a system directory. It is deliberately not included.

### Mount options

```
rw,local,allow_other,auto_xattr,noappledouble,
noatime,nosuid,nodev,big_writes,uid=…,gid=…,volname=…
```

`ntfs-3g` runs as root, so something must stop every file from landing root-owned
with the Finder still refusing writes. There are two mutually exclusive ways to do
that:

| Approach | Effect |
| --- | --- |
| `uid=`/`gid=` | ntfs-3g maps ownership to the login user and enables FUSE's `default_permissions`. |
| `defer_permissions` | macFUSE skips POSIX permission checks altogether. |

**Passing both is fatal** — macFUSE refuses to mount:

```
mount_macfuse: 'default_permissions' can't be used with 'defer_permissions' (21)
```

This uses `uid=`/`gid=`, so the volume gets real ownership and `ls -l` shows the
right user. `nosuid` and `nodev` ensure a foreign NTFS volume cannot carry setuid
binaries or device nodes. `noappledouble` keeps `._` files off the drive so it stays
clean for Windows.

## Status

Verified end-to-end on macOS 26.5.2 (arm64) with a 500 GB USB NTFS drive:

```
/dev/disk4s1 on /Volumes/Media (macfuse, local, nodev, nosuid, synchronous, noatime)
drwxrwxrwx  1 tonyjones  staff  /Volumes/Media      ← write test passed
```

Detection, driver location, read-only → read-write remount, ownership mapping, and
Finder reveal all work.
