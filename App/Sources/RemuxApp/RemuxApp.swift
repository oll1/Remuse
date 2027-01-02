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
            CommandGroup(after: .appInfo) {
                UpdateCommands(updates: delegate.model.updates) { delegate.showWindow() }
                Button("Install Missing Programs…") { delegate.showInstallHelp() }
            }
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
        model = QueueModel()
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        SubtitleStore.removeOld()
        UpdateModel.removeOld()
        model.tools.check()
        model.updates.checkIfDue()
        let bar = QueueTouchBar(model: model)
        touchBar = bar
        NSApp.touchBar = bar.makeTouchBar()
        dockIcon = DockIcon(model: model)
        // "Convert with Remuse" and "Show Info in Remuse" in Finder. Only the app from the installer has them, see build.sh.
        if Bundle.main.object(forInfoDictionaryKey: "NSServices") != nil { NSApp.servicesProvider = self }
    }

    @discardableResult func showWindow() -> NSWindow? {
        let window = NSApp.windows.first { $0.identifier?.rawValue.hasPrefix("main") == true }
        window?.deminiaturize(nil)
        window?.makeKeyAndOrderFront(nil)
        return window
    }

    func showInstallHelp() {
        model.tools.check()
        guard let window = showWindow() else { return }
        // Another sheet has to be closed first
        if window.attachedSheet == nil { model.tools.showsHelp = true } else if !model.tools.showsHelp { NSSound.beep() }
    }

    /// Something may have been installed in the meantime
    func applicationDidBecomeActive(_ notification: Notification) {
        model.tools.check()
        model.updates.checkIfDue()
        model.findDeleted()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for case let link? in urls.map(AppLink.init) {
            switch link {
            case .convert(let files): convert(files)
            case .info(let files): model.showInfo(files)
            }
        }
        let files = urls.filter(\.isFileURL)
        if !files.isEmpty { convert(files) }
    }
    private func convert(_ files: [URL]) {
        model.tab = .convert
        model.add(files)
    }

    // The names are in Info.plist
    @objc func convertFiles(_ board: NSPasteboard, userData: String, error: AutoreleasingUnsafeMutablePointer<NSString>) { take(board, error, convert) }
    @objc func showInfo(_ board: NSPasteboard, userData: String, error: AutoreleasingUnsafeMutablePointer<NSString>) { take(board, error, model.showInfo) }
    private func take(_ board: NSPasteboard, _ error: AutoreleasingUnsafeMutablePointer<NSString>, _ action: ([URL]) -> Void) {
        let files = (board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []).map(\.standardizedFileURL)
        guard !files.isEmpty else { error.pointee = "Remuse got no files."; return }
        action(files)
        NSApp.activate(ignoringOtherApps: true)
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
