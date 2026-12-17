import SwiftUI
import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        ToolManager.shared.startup()
    }

    /// Closing the window quits the app, unless something is still downloading.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        AppModel.shared.runningCount == 0
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let n = AppModel.shared.runningCount
        guard n > 0 else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "Downloads are still in progress"
        alert.informativeText = n == 1 ? "If you quit now, the unfinished download will be stopped."
                                       : "If you quit now, \(n) unfinished downloads will be stopped."
        alert.addButton(withTitle: "Keep Downloading")
        alert.addButton(withTitle: "Quit")
        return alert.runModal() == .alertSecondButtonReturn ? .terminateNow : .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) {
        AppModel.shared.cancelAllForQuit()
    }
}

struct YTDownloaderApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var model = AppModel.shared
    @StateObject private var tools = ToolManager.shared

    init() {
        Prefs.registerDefaults()
        AppModel.cleanTemporaryFiles()
    }

    var body: some Scene {
        Window("YT Downloader", id: "main") {
            ContentView()
                .environmentObject(model)
                .environmentObject(tools)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 760, height: 760)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandGroup(after: .appInfo) {
                Button("Update Download Engine…") { ToolManager.shared.updateEngine(manual: true) }
                    .disabled(!tools.tools.isComplete)
            }
        }
    }
}
