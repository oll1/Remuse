import RemuxCore
import SwiftUI

@main
struct RemuxApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate

    var body: some Scene {
        Window("Remuse", id: "main") {
            ContentView(model: delegate.model)
        }
        .defaultSize(width: 960, height: 640)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Add Files…") {
                    if delegate.model.tab == .info { return delegate.model.info.choose() }
                    delegate.model.tab = .convert
                    delegate.model.chooseFiles()
                }.keyboardShortcut("o")
            }
            CommandGroup(before: .toolbar) {
                Button("Convert") { delegate.model.tab = .convert }.keyboardShortcut("1")
                Button("Rip") { delegate.model.tab = .rip }.keyboardShortcut("2")
                Button("Info") { delegate.model.tab = .info }.keyboardShortcut("3")
                Divider()
            }
        }
        Settings { SettingsView(model: delegate.model) }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model: QueueModel

    private var touchBar: QueueTouchBar?
    private var dockIcon: DockIcon?

    override init() {
        OldName.moveData()
        model = QueueModel()
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        SubtitleStore.removeOld()
        model.tools.check()
        model.updates.checkIfDue()
        let bar = QueueTouchBar(model: model)
        touchBar = bar
        NSApp.touchBar = bar.makeTouchBar()
        dockIcon = DockIcon(model: model)
    }

    /// Something may have been installed in the meantime
    func applicationDidBecomeActive(_ notification: Notification) {
        model.tools.check()
        model.updates.checkIfDue()
        model.findDeleted()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        model.tab = .convert
        model.add(urls)
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let isRipping = model.disc.isRipping
        guard model.isRunning || isRipping else { return .terminateNow }
        let alert = NSAlert()
        let isChecking = !isRipping && !model.isConverting
        alert.messageText = isRipping ? "A disc is still being ripped" : isChecking ? "Copies are still being checked" : "A conversion is still running"
        alert.informativeText = isRipping ? "If you quit now, the current title has to be ripped again."
            : isChecking ? "If you quit now, the remaining copies are not checked and their originals are kept." : "If you quit now, the current file has to be converted again."
        alert.addButton(withTitle: isRipping ? "Keep Ripping" : isChecking ? "Keep Checking" : "Keep Converting")
        alert.addButton(withTitle: "Quit")
        guard alert.runModal() == .alertSecondButtonReturn else {
            // The window may just have been closed
            NSApp.windows.first { $0.canBecomeMain }?.makeKeyAndOrderFront(nil)
            return .terminateCancel
        }
        Task {
            await model.disc.stopAndWait()
            await model.stopAndWait()
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    // MakeMKV would go on reading the disc on its own
    func applicationWillTerminate(_ notification: Notification) { model.disc.stop() }
}
