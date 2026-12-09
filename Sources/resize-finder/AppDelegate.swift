import AppKit
import Carbon
import Foundation
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let state: AppState
    private let startInBackground: Bool
    private let logger: Logger

    private var window: NSWindow?
    private var isQuitting = false

    init(state: AppState, startInBackground: Bool, logger: Logger) {
        self.state = state
        self.startInBackground = startInBackground
        self.logger = logger
        super.init()

        state.onHideToBackground = { [weak self] in
            self?.hideToBackground()
        }
        state.onQuitApp = { [weak self] in
            self?.quitApp()
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        setupMainMenu()
        state.monitor.start()

        let launchedAsLoginItem = Self.wasLaunchedAsLoginItem()
        let shouldStayHidden = startInBackground
            || (state.hasCompletedOnboarding && state.isAccessibilityTrusted && launchedAsLoginItem)

        if shouldStayHidden {
            logger.info("Running silently in background (loginItem=\(launchedAsLoginItem), startInBackground=\(startInBackground)).")
            NSApp.setActivationPolicy(.accessory)
        } else {
            showMainWindow()
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showMainWindow()
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        isQuitting = true
        state.monitor.stop()
    }

    func windowWillClose(_ notification: Notification) {
        guard !isQuitting else { return }
        logger.debug("Main window closed; switching to silent background mode.")
        NSApp.setActivationPolicy(.accessory)
    }

    func showMainWindow() {
        state.refreshPrimaryScreenSize()
        state.refreshLaunchAtLoginStatus()

        if NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
        }

        let window = ensureMainWindow()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func hideToBackground() {
        window?.orderOut(nil)
        NSApp.setActivationPolicy(.accessory)
    }

    func quitApp() {
        isQuitting = true
        NSApp.terminate(nil)
    }

    private func ensureMainWindow() -> NSWindow {
        if let existing = window {
            return existing
        }

        let hostingController = NSHostingController(rootView: MainAppView(state: state))
        hostingController.sizingOptions = .preferredContentSize

        let win = NSWindow(contentViewController: hostingController)
        win.title = "Resize Finder"
        win.styleMask = [.titled, .closable, .miniaturizable]
        win.isReleasedWhenClosed = false
        win.delegate = self
        win.center()

        self.window = win
        return win
    }

    private func setupMainMenu() {
        let mainMenu = NSMenu()

        // Application menu
        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu(title: "Resize Finder")
        appMenu.addItem(
            withTitle: "隐藏到后台运行",
            action: #selector(handleHideToBackground),
            keyEquivalent: "h"
        )
        appMenu.addItem(.separator())
        appMenu.addItem(
            withTitle: "退出 Resize Finder",
            action: #selector(handleQuit),
            keyEquivalent: "q"
        )
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        // Edit menu (enables Cmd+C/V/X/A in TextFields)
        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "编辑")
        editMenu.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "重做", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        // Window menu
        let windowMenuItem = NSMenuItem()
        let windowMenu = NSMenu(title: "窗口")
        windowMenu.addItem(
            withTitle: "关闭窗口（继续后台运行）",
            action: #selector(NSWindow.performClose(_:)),
            keyEquivalent: "w"
        )
        windowMenu.addItem(
            withTitle: "最小化",
            action: #selector(NSWindow.performMiniaturize(_:)),
            keyEquivalent: "m"
        )
        windowMenuItem.submenu = windowMenu
        mainMenu.addItem(windowMenuItem)

        NSApp.mainMenu = mainMenu
    }

    @objc private func handleHideToBackground() {
        hideToBackground()
    }

    @objc private func handleQuit() {
        quitApp()
    }

    private static func wasLaunchedAsLoginItem() -> Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent else {
            return false
        }
        guard event.eventID == AEEventID(kAEOpenApplication) else {
            return false
        }
        guard let propData = event.paramDescriptor(forKeyword: AEKeyword(keyAEPropData)) else {
            return false
        }
        return propData.enumCodeValue == DescType(keyAELaunchedAsLogInItem)
    }
}
