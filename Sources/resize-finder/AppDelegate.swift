import AppKit
import AppLifecycle
import Foundation
import LoginItems
import SettingsUI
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

        let loginItem = LoginLaunchReason(event: NSAppleEventManager.shared().currentAppleEvent) == .loginItem
        if startInBackground || (state.hasCompletedOnboarding && state.isAccessibilityTrusted && loginItem) {
            logger.info("Running silently in background (loginItem=\(loginItem), startInBackground=\(startInBackground)).")
            WindowPresentation.setActivationPolicy(.accessory)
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
        WindowPresentation.setActivationPolicy(.regular)

        let win = ensureMainWindow()
        if let contentHeight { resizeWindowToContentHeight(contentHeight, animated: false) }
        if !hasPositionedWindow { WindowPresentation.center(win); hasPositionedWindow = true }
        WindowPresentation.activateAndShow(win, switchToRegular: false)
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
        WindowPresentation.setActivationPolicy(.accessory)
    }

    private func ensureMainWindow() -> NSWindow {
        if let existing = window { return existing }
        let hosting = NSHostingController(rootView: MainAppView(state: state) { [weak self] height in
            self?.resizeWindowToContentHeight(height, animated: true)
        })
        hosting.sizingOptions = []
        let measuredHeight = hosting.sizeThatFits(in: NSSize(width: SettingsPanel.width, height: CGFloat.greatestFiniteMagnitude)).height
        let initialHeight = max(200, ceil(measuredHeight))
        let size = NSSize(width: SettingsPanel.width, height: initialHeight)
        let win = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
            backing: .buffered, defer: false
        )
        WindowPresentation.configureUtilityWindow(
            win,
            title: "Resize Finder",
            collectionBehavior: [.managed, .moveToActiveSpace]
        )
        win.backgroundColor = .windowBackgroundColor
        let titlebarHeight = win.frame.height - win.contentLayoutRect.height
        win.contentViewController = hosting
        win.delegate = self
        let finalHeight = contentHeight.map { max(200, ceil($0)) } ?? initialHeight
        win.setContentSize(NSSize(width: SettingsPanel.width, height: finalHeight + titlebarHeight))
        window = win
        WindowPresentation.center(win)
        hasPositionedWindow = true
        return win
    }

    private func resizeWindowToContentHeight(_ contentHeight: CGFloat, animated: Bool) {
        guard contentHeight > 0 else { return }
        self.contentHeight = contentHeight
        guard let win = window else { return }
        let current = win.frame
        let titlebarHeight = current.height - win.contentLayoutRect.height
        let targetSize = NSSize(width: SettingsPanel.width, height: ceil(contentHeight) + titlebarHeight)
        guard abs(current.height - targetSize.height) > 0.5 || abs(current.width - targetSize.width) > 0.5 else { return }
        var originY = current.maxY - targetSize.height
        if let visible = (win.screen ?? NSScreen.main)?.visibleFrame {
            originY = max(visible.minY, min(originY, visible.maxY - targetSize.height))
        }
        let newFrame = NSRect(origin: NSPoint(x: current.origin.x, y: originY), size: targetSize)
        win.setFrame(newFrame, display: true, animate: animated && win.isVisible)
    }

    private func setupMainMenu() {
        NSApp.mainMenu = AppMenu.make(
            appTitle: "Resize Finder",
            appEntries: [
                .item(title: "隐藏到后台运行", action: #selector(hideToBackground), keyEquivalent: "h"),
                .separator,
                .item(title: "退出 Resize Finder", action: #selector(quitApp), keyEquivalent: "q"),
            ],
            editTitle: "编辑",
            editEntries: AppMenu.standardEditEntries(
                undo: "撤销", redo: "重做", cut: "剪切", copy: "拷贝", paste: "粘贴", selectAll: "全选"
            ),
            windowTitle: "窗口",
            windowEntries: AppMenu.standardWindowEntries(close: "关闭窗口（继续后台运行）", minimize: "最小化"),
            assignWindowsMenu: true
        )
    }
}
