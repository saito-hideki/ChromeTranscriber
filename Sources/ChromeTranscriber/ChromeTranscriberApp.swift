import SwiftUI
import AppKit

@main
struct ChromeTranscriberApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var controller = TranscriptionController()

    var body: some Scene {
        WindowGroup("Chrome 文字起こし") {
            ContentView()
                .environmentObject(controller)
                .frame(minWidth: 420, minHeight: 360)
        }
        .defaultSize(width: 560, height: 680)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // swift run など .app 以外から起動したときも通常のアプリとして前面に出す
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}
