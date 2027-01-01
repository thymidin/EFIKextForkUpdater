import AppKit
import Combine
import SwiftUI
import UserNotifications

@main
enum Main {
    @MainActor static func main() {
        if CommandLine.arguments.contains("--version") { print(SelfUpdate.version); return }
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate, UNUserNotificationCenterDelegate {
    private let model = Model.shared
    private var item: NSStatusItem!
    private var window: NSWindow?
    private let mountItem = NSMenuItem(title: "", action: #selector(toggleEFI), keyEquivalent: "")
    private let openItem = NSMenuItem(title: L("Ouvrir l'EFI dans le Finder", "Open the EFI in Finder"), action: #selector(openEFI), keyEquivalent: "")
    private var timer: Timer?
    private var watching: AnyCancellable?

    func applicationDidFinishLaunching(_ notification: Notification) {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.image = NSImage(systemSymbolName: "shippingbox", accessibilityDescription: "EFIKextForkUpdater")
        let menu = NSMenu()
        menu.addItem(withTitle: L("Ouvrir EFIKextForkUpdater", "Open EFIKextForkUpdater"), action: #selector(showWindow), keyEquivalent: "").target = self
        menu.addItem(withTitle: L("Vérifier maintenant", "Check Now"), action: #selector(checkNow), keyEquivalent: "").target = self
        menu.addItem(.separator())
        mountItem.target = self
        openItem.target = self
        menu.addItem(mountItem)
        menu.addItem(openItem)
        menu.autoenablesItems = false
        menu.delegate = self
        menu.addItem(.separator())
        menu.addItem(withTitle: L("Quitter", "Quit"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.menu = menu
        NSApp.mainMenu = editMenu()
        UNUserNotificationCenter.current().delegate = self

        watching = model.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in
            MainActor.assumeIsolated { self?.showCount() }
        }
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { _ in
                Task { @MainActor in await Model.shared.refreshMount() }
            }
        }
        Task { await model.refreshMount() }
        let event = NSAppleEventManager.shared().currentAppleEvent
        let atLogin = event?.eventID == AEEventID(kAEOpenApplication)
            && event?.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue == OSType(keyAELaunchedAsLogInItem)
        // Relancée après s'être mise à jour seule : pas de fenêtre.
        let quietly = CommandLine.arguments.contains("--quietly")
        // À l'ouverture, showWindow relit l'EFI. En arrière-plan, l'appli ne demande jamais de mot de passe.
        if !atLogin && !quietly { showWindow() } else { Task { await model.check(notify: true) } }

        timer = Timer.scheduledTimer(withTimeInterval: 6 * 3600, repeats: true) { _ in
            Task { @MainActor in await Model.shared.check(notify: true) }
        }
    }

    private func showCount() {
        let count = model.updates.count
        item.button?.title = count > 0 ? " \(count)" : ""
        item.button?.image = NSImage(systemSymbolName: count > 0 ? "shippingbox.fill" : "shippingbox", accessibilityDescription: "EFIKextForkUpdater")
        item.button?.imagePosition = .imageLeading
    }

    /// Sans ce menu, copier et coller ne marchent pas dans les champs.
    private func editMenu() -> NSMenu {
        let main = NSMenu(), appItem = NSMenuItem(), editItem = NSMenuItem()
        let app = NSMenu(), edit = NSMenu(title: L("Édition", "Edit"))
        app.addItem(withTitle: L("Fermer la fenêtre", "Close Window"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        app.addItem(withTitle: L("Quitter", "Quit"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        edit.addItem(withTitle: L("Couper", "Cut"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: L("Copier", "Copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: L("Coller", "Paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: L("Tout sélectionner", "Select All"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        appItem.submenu = app
        editItem.submenu = edit
        main.addItem(appItem)
        main.addItem(editItem)
        return main
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        mountItem.title = model.efiMount == nil ? L("Monter l'EFI…", "Mount the EFI…") : L("Démonter l'EFI", "Unmount the EFI")
        mountItem.isEnabled = model.busy == nil
        openItem.isHidden = model.efiMount == nil
    }

    @objc private func toggleEFI() {
        Task {
            if model.efiMount == nil { await model.mountEFI() } else { await model.unmountEFI() }
            if model.message != nil || !model.choices.isEmpty { showWindow() }
        }
    }

    @objc private func openEFI() { model.openEFI() }

    @objc private func checkNow() {
        if model.windowIsOpen { Task { await model.recheck() } } else { showWindow() }
    }

    @objc func showWindow() {
        if window == nil {
            let new = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 680),
                               styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            new.title = "EFIKextForkUpdater"
            new.contentView = NSHostingView(rootView: MainView(model: model))
            new.isReleasedWhenClosed = false
            new.delegate = self
            new.center()
            window = new
        }
        if !model.windowIsOpen { Task { await model.opened() } }
        model.windowIsOpen = true
        NSApp.setActivationPolicy(.regular)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowDidBecomeKey(_ notification: Notification) { Task { await model.cameBack() } }

    func windowWillClose(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        model.windowIsOpen = false
        Task { await model.autoUpdateSelf() }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool { showWindow(); return true }

    /// Ne jamais quitter pendant une écriture sur l'EFI.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if model.isWriting { NSSound.beep(); return .terminateCancel }
        return .terminateNow
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        Task { @MainActor in self.showWindow() }
        completionHandler()
    }
}
