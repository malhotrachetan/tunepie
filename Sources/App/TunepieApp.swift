import AppKit
import Combine
import SwiftUI

@main
struct TunepieApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        // Everything lives in the menu bar and the floating panel.
        Settings { EmptyView() }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let model = AppModel()
    private var statusItem: NSStatusItem!
    private var panel: PanelController!
    private var settingsWindow: NSWindow?
    private var pickMenuItem: NSMenuItem!
    private var cancellables: Set<AnyCancellable> = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        panel = PanelController(model: model)
        HotKey.onPress = { [weak self] in self?.hotKeyPressed() }
        model.applyHotKey()
        setUpStatusItem()

        model.$hotKeyPreset
            .sink { [weak self] preset in self?.pickMenuItem?.title = "Add Playing Song…  \(preset.title)" }
            .store(in: &cancellables)

        if model.isDemo && !ProcessInfo.processInfo.arguments.contains("--onboarding") {
            panel.show()
        } else if !model.showsOnboarding {
            Task { await model.refreshPlaylists(force: true) }
        } else {
            showSettings()
        }
    }

    private func setUpStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem.button {
            button.image = Brand.menuBarIcon
            button.image?.accessibilityDescription = "Tunepie"
            if button.image == nil { button.title = "♪" }
        }
        let menu = NSMenu()
        pickMenuItem = NSMenuItem(title: "Add Playing Song…", action: #selector(openPicker), keyEquivalent: "")
        pickMenuItem.target = self
        menu.addItem(pickMenuItem)
        menu.addItem(.separator())
        let settings = NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
        settings.target = self
        menu.addItem(settings)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit Tunepie", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        statusItem.menu = menu
    }

    private func hotKeyPressed() {
        if model.isConnected && model.onboardingComplete { panel.toggle() } else { showSettings() }
    }

    @objc private func openPicker() { hotKeyPressed() }
    @objc private func openSettings() { showSettings() }

    func showSettings() {
        if settingsWindow == nil {
            let host = NSHostingController(rootView: RootView(model: model) { [weak self] in
                self?.settingsWindow?.close()
            })
            host.sizingOptions = [.preferredContentSize]
            let window = NSWindow(contentViewController: host)
            window.title = ""
            window.titlebarAppearsTransparent = true
            window.styleMask = [.titled, .closable, .fullSizeContentView]
            window.isMovableByWindowBackground = true
            window.isReleasedWhenClosed = false
            settingsWindow = window
            model.setPresentationWindow(window)
        }
        settingsWindow?.center()
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }
}
