import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var scanner: DiskScanner
    @EnvironmentObject private var mounter: MountManager

    /// When on, a drive that appears already read-write opens in the Finder without
    /// a click. Mounting is never automatic — that needs a password.
    @AppStorage("autoRevealReadWrite") private var autoReveal = false

    /// Volumes already revealed this session, so toggling auto-open does not
    /// reopen the same window repeatedly.
    @State private var revealed: Set<String> = []

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content
            Divider()
            footer
        }
        .frame(minWidth: 520, minHeight: 400)
        .onAppear { scanner.start() }
        .onChange(of: scanner.volumes) { _, volumes in autoRevealIfNeeded(volumes) }
        .alert(
            "Could not mount the drive",
            isPresented: Binding(
                get: { mounter.lastError != nil },
                set: { if !$0 { mounter.lastError = nil } }
            )
        ) {
            if mounter.errorIsMissingDiskAccess {
                Button("Open Full Disk Access Settings") {
                    SystemAccess.openFullDiskAccessSettings()
                    mounter.lastError = nil
                }
            }
            Button("OK", role: .cancel) { mounter.lastError = nil }
        } message: {
            Text(mounter.lastError ?? "")
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: "externaldrive.connected.to.line.below")
                .font(.system(size: 26))
                .foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 2) {
                Text("External NTFS Drives").font(.headline)
                Text(driverSummary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                scanner.rescan()
                mounter.refreshDriver()
            } label: {
                Label("Rescan", systemImage: "arrow.clockwise")
            }
        }
        .padding(16)
    }

    @ViewBuilder
    private var content: some View {
        if scanner.volumes.isEmpty {
            emptyState
        } else {
            ScrollView {
                LazyVStack(spacing: 10) {
                    ForEach(scanner.volumes) { volume in
                        VolumeRow(volume: volume)
                    }
                }
                .padding(16)
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Spacer()
            Image(systemName: "externaldrive.badge.questionmark")
                .font(.system(size: 40))
                .foregroundStyle(.secondary)
            Text("No external NTFS drives found").font(.headline)
            Text("Plug in an NTFS-formatted USB drive — it will appear here automatically.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 340)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var footer: some View {
        HStack {
            Toggle("Open read-write drives in Finder automatically", isOn: $autoReveal)
                .toggleStyle(.checkbox)
                .font(.callout)
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private var driverSummary: String {
        guard let driver = mounter.driver else {
            return "No write driver — run: \(DriverChain.installHint)"
        }
        return "Write driver: \(driver.name) at \(driver.executable)"
    }

    private func autoRevealIfNeeded(_ volumes: [NTFSVolume]) {
        guard autoReveal else { return }
        for volume in volumes where volume.state == .readWrite {
            guard let mountPoint = volume.mountPoint, !revealed.contains(volume.id) else { continue }
            revealed.insert(volume.id)
            mounter.reveal(mountPoint)
        }
        // Forget volumes that went away so reconnecting the drive opens it again.
        revealed.formIntersection(Set(volumes.map(\.id)))
    }
}

private struct VolumeRow: View {
    let volume: NTFSVolume
    @EnvironmentObject private var scanner: DiskScanner
    @EnvironmentObject private var mounter: MountManager

    private var isBusy: Bool { mounter.busyVolumeID == volume.id }

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: "externaldrive.fill")
                .font(.system(size: 28))
                .foregroundStyle(volume.state == .readWrite ? Color.accentColor : .secondary)

            VStack(alignment: .leading, spacing: 3) {
                Text(volume.displayName).font(.system(size: 14, weight: .semibold))
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
                HStack(spacing: 5) {
                    Image(systemName: volume.state.symbol)
                    Text(statusText)
                }
                .font(.caption)
                .foregroundStyle(volume.state == .readWrite ? Color.green : .secondary)
            }

            Spacer()

            if isBusy {
                ProgressView().controlSize(.small)
            } else {
                actions
            }
        }
        .padding(12)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))
    }

    @ViewBuilder
    private var actions: some View {
        HStack(spacing: 8) {
            if volume.state == .readWrite {
                Button("Open in Finder") { mounter.reveal(volume.mountPoint ?? "/Volumes") }
                    .buttonStyle(.borderedProminent)

                // Already writable, but possibly courtesy of some other driver.
                // Offer an explicit takeover rather than silently remounting.
                Menu {
                    Button("Remount with ntfs-3g") { mount(force: true) }
                        .disabled(mounter.driver == nil)
                } label: {
                    Image(systemName: "ellipsis")
                }
                .menuStyle(.borderlessButton)
                .frame(width: 24)
            } else {
                Button(volume.state == .readOnly ? "Remount Read-Write" : "Mount Read-Write") { mount() }
                    .buttonStyle(.borderedProminent)
                    .disabled(mounter.driver == nil)
            }

            if volume.mountPoint != nil {
                Button {
                    Task { await mounter.eject(volume, rescan: scanner.rescan) }
                } label: {
                    Image(systemName: "eject.fill")
                }
                .help("Unmount so the drive can be removed safely")
            }
        }
    }

    private func mount(force: Bool = false) {
        Task { await mounter.mountReadWriteAndReveal(volume, force: force, rescan: scanner.rescan) }
    }

    private var subtitle: String {
        var parts = [volume.formattedSize, volume.bsdName]
        if !volume.deviceProtocol.isEmpty { parts.append(volume.deviceProtocol) }
        if !volume.deviceDescription.isEmpty { parts.append(volume.deviceDescription) }
        return parts.joined(separator: " · ")
    }

    private var statusText: String {
        guard let mountPoint = volume.mountPoint else { return volume.state.label }
        let via = volume.isFUSEBacked ? " · via FUSE" : ""
        return "\(volume.state.label) at \(mountPoint)\(via)"
    }
}
