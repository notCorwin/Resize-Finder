import AppKit
import Carbon
import Foundation
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private static let terminationReason = "Resize Finder monitors Finder windows in the background"

    private let state: AppState
    private let startInBackground: Bool
    private let logger: Logger

    private var window: NSWindow?
    private var contentHeight: CGFloat?
    private var hasPositionedWindow = false
    private var isQuitting = false

    init(state: AppState, startInBackground: Bool, logger: Logger) {
        self.state = state
        self.startInBackground = startInBackground
        self.logger = logger
        super.init()
        state.onCommitPendingEdits = { [weak self] in self?.commitPendingEdits() }
        state.onHideToBackground = { [weak self] in self?.hideToBackground() }
        state.onQuitApp = { [weak self] in self?.quitApp() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        ProcessInfo.processInfo.disableAutomaticTermination(Self.terminationReason)
        ProcessInfo.processInfo.disableSuddenTermination()
        setupMainMenu()
        state.monitor.start()

        let loginItem = Self.wasLaunchedAsLoginItem()
        if startInBackground || (state.hasCompletedOnboarding && state.isAccessibilityTrusted && loginItem) {
            logger.info("Running silently in background (loginItem=\(loginItem), startInBackground=\(startInBackground)).")
            NSApp.setActivationPolicy(.accessory)
        } else {
            showMainWindow()
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showMainWindow()
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        isQuitting = true
        state.monitor.stop()
        ProcessInfo.processInfo.enableSuddenTermination()
        ProcessInfo.processInfo.enableAutomaticTermination(Self.terminationReason)
    }

    func windowWillClose(_ notification: Notification) {
        guard !isQuitting else { return }
        commitPendingEdits()
        logger.debug("Main window closed; switching to silent background mode.")
        enterBackgroundMode()
    }

    func windowDidResignKey(_ notification: Notification) {
        commitPendingEdits()
    }

    func windowDidMiniaturize(_ notification: Notification) {
        state.setMainWindowVisible(false)
    }

    func windowDidDeminiaturize(_ notification: Notification) {
        state.setMainWindowVisible(true)
    }

    func showMainWindow() {
        state.refreshLaunchAtLoginStatus()
        state.setMainWindowVisible(true)
        if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }

        let win = ensureMainWindow()
        if let contentHeight { resizeWindowToContentHeight(contentHeight, animated: false) }
        if !hasPositionedWindow { centerWindow(win); hasPositionedWindow = true }
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc func hideToBackground() {
        commitPendingEdits()
        window?.orderOut(nil)
        enterBackgroundMode()
    }

    @objc func quitApp() {
        commitPendingEdits()
        isQuitting = true
        NSApp.terminate(nil)
    }

    private func commitPendingEdits() {
        guard let win = window, win.firstResponder is NSTextView else { return }
        win.makeFirstResponder(nil)
    }

    private func enterBackgroundMode() {
        state.setMainWindowVisible(false)
        hasPositionedWindow = false
        NSApp.setActivationPolicy(.accessory)
    }

    private func ensureMainWindow() -> NSWindow {
        if let existing = window { return existing }
        let hosting = NSHostingController(rootView: MainAppView(state: state) { [weak self] height in
            self?.resizeWindowToContentHeight(height, animated: true)
        })
        hosting.sizingOptions = []
        let measuredHeight = hosting.sizeThatFits(in: NSSize(width: 540, height: CGFloat.greatestFiniteMagnitude)).height
        let initialHeight = max(200, ceil(measuredHeight))
        let size = NSSize(width: 540, height: initialHeight)
        let win = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
            backing: .buffered, defer: false
        )
        win.title = "Resize Finder"
        win.titlebarSeparatorStyle = .none
        win.titlebarAppearsTransparent = true
        win.backgroundColor = .windowBackgroundColor
        let titlebarHeight = win.frame.height - win.contentLayoutRect.height
        win.contentViewController = hosting
        win.isMovableByWindowBackground = true
        win.isReleasedWhenClosed = false
        win.collectionBehavior = [.managed, .moveToActiveSpace]
        win.delegate = self
        let finalHeight = contentHeight.map { max(200, ceil($0)) } ?? initialHeight
        win.setContentSize(NSSize(width: 540, height: finalHeight + titlebarHeight))
        window = win
        centerWindow(win)
        hasPositionedWindow = true
        return win
    }

    private func resizeWindowToContentHeight(_ contentHeight: CGFloat, animated: Bool) {
        guard contentHeight > 0 else { return }
        self.contentHeight = contentHeight
        guard let win = window else { return }
        let current = win.frame
        let titlebarHeight = current.height - win.contentLayoutRect.height
        let targetSize = NSSize(width: 540, height: ceil(contentHeight) + titlebarHeight)
        guard abs(current.height - targetSize.height) > 0.5 || abs(current.width - targetSize.width) > 0.5 else { return }
        var originY = current.maxY - targetSize.height
        if let visible = (win.screen ?? NSScreen.main)?.visibleFrame {
            originY = max(visible.minY, min(originY, visible.maxY - targetSize.height))
        }
        let newFrame = NSRect(origin: NSPoint(x: current.origin.x, y: originY), size: targetSize)
        win.setFrame(newFrame, display: true, animate: animated && win.isVisible)
    }

    private func centerWindow(_ win: NSWindow) {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? win.screen ?? NSScreen.main ?? NSScreen.screens.first
        guard let visible = screen?.visibleFrame else { win.center(); return }
        win.setFrameOrigin(NSPoint(
            x: (visible.minX + (visible.width - win.frame.width) / 2).rounded(),
            y: (visible.minY + (visible.height - win.frame.height) / 2).rounded()
        ))
    }

    private func setupMainMenu() {
        let mainMenu = NSMenu()
        func addSubmenu(_ title: String, entries: [(String, Selector, String)?]) -> NSMenu {
            let item = NSMenuItem(), menu = NSMenu(title: title)
            for entry in entries {
                if let (name, action, key) = entry { menu.addItem(withTitle: name, action: action, keyEquivalent: key) }
                else { menu.addItem(.separator()) }
            }
            item.submenu = menu
            mainMenu.addItem(item)
            return menu
        }
        _ = addSubmenu("Resize Finder", entries: [("隐藏到后台运行", #selector(hideToBackground), "h"), nil, ("退出 Resize Finder", #selector(quitApp), "q")])
        _ = addSubmenu("编辑", entries: [
            ("撤销", Selector(("undo:")), "z"), ("重做", Selector(("redo:")), "Z"), nil,
            ("剪切", #selector(NSText.cut(_:)), "x"), ("拷贝", #selector(NSText.copy(_:)), "c"),
            ("粘贴", #selector(NSText.paste(_:)), "v"), ("全选", #selector(NSText.selectAll(_:)), "a"),
        ])
        NSApp.windowsMenu = addSubmenu("窗口", entries: [
            ("关闭窗口（继续后台运行）", #selector(NSWindow.performClose(_:)), "w"),
            ("最小化", #selector(NSWindow.performMiniaturize(_:)), "m"),
        ])
        NSApp.mainMenu = mainMenu
    }

    private static func wasLaunchedAsLoginItem() -> Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent,
              event.eventID == AEEventID(kAEOpenApplication),
              let prop = event.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))
        else { return false }
        return prop.enumCodeValue == DescType(keyAELaunchedAsLogInItem)
    }
}
