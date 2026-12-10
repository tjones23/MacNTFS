import SwiftUI

@main
struct MacNTFSApp: App {
    @StateObject private var scanner = DiskScanner()
    @StateObject private var mounter = MountManager()
    @State private var sleepGuard = SleepGuard()
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        WindowGroup("MacNTFS") {
            ContentView()
                .environmentObject(scanner)
                .environmentObject(mounter)
                .onAppear {
                    // Detach FUSE volumes before sleep; see SleepGuard for why.
                    sleepGuard.volumesProvider = { scanner.volumes }
                    sleepGuard.onChange = { scanner.rescan() }
                    sleepGuard.start()
                }
        }
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(after: .newItem) {
                Button("Rescan Drives") { scanner.rescan() }
                    .keyboardShortcut("r", modifiers: .command)
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Single-window utility: quitting with the window is the expected behaviour.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }
}
