import SwiftUI

@main
struct MacNTFSApp: App {
    @StateObject private var scanner = DiskScanner()
    @StateObject private var mounter = MountManager()
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        WindowGroup("MacNTFS") {
            ContentView()
                .environmentObject(scanner)
                .environmentObject(mounter)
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
