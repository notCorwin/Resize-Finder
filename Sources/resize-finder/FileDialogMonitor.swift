import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import ResizeFinderCore
import WindowAccess

private let finderBundleID = "com.apple.finder"
private let panelServiceBundleID = "com.apple.appkit.xpc.openAndSavePanelService"
private let dialogNotifications = [
    kAXSheetCreatedNotification, kAXWindowCreatedNotification,
    kAXFocusedWindowChangedNotification, kAXMainWindowChangedNotification, kAXUIElementDestroyedNotification,
]

@MainActor
final class FileDialogMonitor {
    private var config: AppConfig
    private let logger: Logger
    var onResizeEvent: ((ResizeEvent) -> Void)?

    private var activeAppHandle: AXObserverHandle?
    private var panelServiceHandles: [pid_t: AXObserverHandle] = [:]
    private var panelAttachRetryItems: [pid_t: DispatchWorkItem] = [:]
    private var pendingPanelDiscoveryWorkItem: DispatchWorkItem?
    private let pipeline: WindowResizePipeline
    private var workspaceObservers: [NSObjectProtocol] = []
    private var isStarted = false, isStopped = false

    init(config: AppConfig, dryRun: Bool, logger: Logger) {
        (self.config, self.logger) = (config, logger)
        self.pipeline = WindowResizePipeline(kindLabel: "file dialog ", dryRun: dryRun, logger: logger)
        self.pipeline.configure(
            timing: { [weak self] in self?.config.timing ?? .default },
            isRunning: { [weak self] in self.map { $0.isStarted && !$0.isStopped } ?? false },
            isEnabled: { [weak self] in self?.isEffectivelyEnabled ?? false },
            prune: { [weak self] in self?.pruneClosedPanels() },
            onResize: { [weak self] in self?.onResizeEvent?($0) }
        )
    }

    private var isEffectivelyEnabled: Bool { config.enabled && config.fileDialogs.enabled }

    func updateConfig(_ newConfig: AppConfig) {
        let wasEnabled = isEffectivelyEnabled
        config = newConfig
        guard isStarted, !isStopped else { return }
        if !wasEnabled && isEffectivelyEnabled { refreshObserversIfTrusted() }
        else if wasEnabled && !isEffectivelyEnabled { detachAllObservers() }
    }

    func start() {
        guard !isStarted, !isStopped else { return }
        isStarted = true
        registerWorkspaceObservers()
        if isEffectivelyEnabled { refreshObserversIfTrusted() }
    }

    func stop() {
        guard !isStopped else { return }
        isStopped = true
        detachAllObservers()
        workspaceObservers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        workspaceObservers.removeAll()
    }

    func refreshObserversIfTrusted() {
        guard isStarted, !isStopped, isEffectivelyEnabled, AXWindow.isTrusted(prompt: false) else { return }
        if let app = NSWorkspace.shared.frontmostApplication {
            syncActiveApp(pid: app.processIdentifier, bundleIdentifier: app.bundleIdentifier, scanNow: false)
        }
        attachToAllRunningPanelServices(scanNew: false)
    }

    private func registerWorkspaceObservers() {
        workspaceObservers = [
            AXHelper.observeWorkspace(NSWorkspace.didActivateApplicationNotification) { [weak self] app in
                guard let self, let app, self.isStarted, !self.isStopped, self.isEffectivelyEnabled, AXWindow.isTrusted(prompt: false) else { return }
                self.pruneClosedPanels()
                self.pipeline.schedulePrune()
                self.attachToAllRunningPanelServices(scanNew: true)
                if app.bundleIdentifier == panelServiceBundleID {
                    if let handle = self.panelServiceHandles[app.processIdentifier] {
                        self.scanPanelServiceWindows(handle)
                    } else {
                        self.attachPanelService(pid: app.processIdentifier, attempt: 0, scanOnAttach: true)
                    }
                    return
                }
                self.syncActiveApp(pid: app.processIdentifier, bundleIdentifier: app.bundleIdentifier, scanNow: true)
            },
            AXHelper.observeWorkspace(NSWorkspace.didLaunchApplicationNotification) { [weak self] app in
                guard let self, app?.bundleIdentifier == panelServiceBundleID, let pid = app?.processIdentifier,
                      self.isStarted, !self.isStopped, self.isEffectivelyEnabled, AXWindow.isTrusted(prompt: false)
                else { return }
                self.attachPanelService(pid: pid, attempt: 0, scanOnAttach: true)
            },
            AXHelper.observeWorkspace(NSWorkspace.didTerminateApplicationNotification) { [weak self] app in
                guard let self, let pid = app?.processIdentifier else { return }
                if self.activeAppHandle?.pid == pid { self.activeAppHandle?.invalidate(); self.activeAppHandle = nil }
                self.panelAttachRetryItems.removeValue(forKey: pid)?.cancel()
                self.panelServiceHandles.removeValue(forKey: pid)?.invalidate()
                self.pipeline.schedulePrune()
            },
            AXHelper.observeWorkspace(NSWorkspace.didWakeNotification) { [weak self] _ in
                self?.refreshAfterSystemTransition()
            },
            AXHelper.observeWorkspace(NSWorkspace.screensDidWakeNotification) { [weak self] _ in
                self?.refreshAfterSystemTransition()
            },
            AXHelper.observeWorkspace(NSWorkspace.sessionDidBecomeActiveNotification) { [weak self] _ in
                self?.refreshAfterSystemTransition()
            },
        ]
    }

    private func refreshAfterSystemTransition() {
        guard isStarted, !isStopped, isEffectivelyEnabled else { return }
        detachAllObservers()
        refreshObserversIfTrusted()
    }

    private func syncActiveApp(pid: pid_t, bundleIdentifier: String?, scanNow: Bool) {
        let eligible = pid != ProcessInfo.processInfo.processIdentifier
            && bundleIdentifier != finderBundleID && bundleIdentifier != panelServiceBundleID
            && (Bundle.main.bundleIdentifier == nil || bundleIdentifier != Bundle.main.bundleIdentifier)
        guard eligible else { activeAppHandle?.invalidate(); activeAppHandle = nil; return }

        if activeAppHandle?.pid != pid {
            activeAppHandle?.invalidate()
            activeAppHandle = makeHandle(pid: pid, isPanelService: false)
        }
        if scanNow, let active = activeAppHandle {
            if let focused = AXWindow.elementAttribute(kAXFocusedWindowAttribute, of: active.appElement) {
                enqueueWindowAndSheets(focused, isFromPanelService: false)
            }
            scanAllPanelServiceWindows()
        }
    }

    private func attachToAllRunningPanelServices(scanNew: Bool) {
        let services = NSRunningApplication.runningApplications(withBundleIdentifier: panelServiceBundleID)
        let livePIDs = Set(services.map(\.processIdentifier))
        for pid in panelServiceHandles.keys where !livePIDs.contains(pid) {
            panelServiceHandles.removeValue(forKey: pid)?.invalidate()
        }
        for pid in panelAttachRetryItems.keys where !livePIDs.contains(pid) {
            panelAttachRetryItems.removeValue(forKey: pid)?.cancel()
        }
        for app in services where panelServiceHandles[app.processIdentifier] == nil && panelAttachRetryItems[app.processIdentifier] == nil {
            attachPanelService(pid: app.processIdentifier, attempt: 0, scanOnAttach: scanNew)
        }
    }

    private func attachPanelService(pid: pid_t, attempt: Int, scanOnAttach: Bool) {
        guard isStarted, !isStopped, isEffectivelyEnabled, AXWindow.isTrusted(prompt: false) else { return }
        guard panelServiceHandles[pid] == nil else {
            if scanOnAttach, let existing = panelServiceHandles[pid] { scanPanelServiceWindows(existing) }
            return
        }
        panelAttachRetryItems.removeValue(forKey: pid)?.cancel()
        if let handle = makeHandle(pid: pid, isPanelService: true) {
            panelServiceHandles[pid] = handle
            logger.debug("Attached FileDialogMonitor to openAndSavePanelService (pid=\(pid)).")
            if scanOnAttach { scanPanelServiceWindows(handle) }
        } else if attempt < 6 {
            let item = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated {
                    self?.panelAttachRetryItems.removeValue(forKey: pid)
                    self?.attachPanelService(pid: pid, attempt: attempt + 1, scanOnAttach: scanOnAttach)
                }
            }
            panelAttachRetryItems[pid] = item
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: item)
        }
    }

    private func schedulePanelServiceDiscoveryScan() {
        pendingPanelDiscoveryWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.isStarted, !self.isStopped, self.isEffectivelyEnabled, AXWindow.isTrusted(prompt: false) else { return }
                self.pruneClosedPanels()
                self.attachToAllRunningPanelServices(scanNew: true)
                self.scanAllPanelServiceWindows()
            }
        }
        pendingPanelDiscoveryWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.14, execute: item)
    }

    private func scanAllPanelServiceWindows() {
        for handle in panelServiceHandles.values {
            scanPanelServiceWindows(handle)
        }
    }

    private func scanPanelServiceWindows(_ handle: AXObserverHandle) {
        let onScreen = AXHelper.windowIDs(forPID: handle.pid, onScreenOnly: true, normalLayerOnly: true)
        guard !onScreen.isEmpty else { return }
        for window in AXWindow.elementArrayAttribute(kAXWindowsAttribute, of: handle.appElement) {
            if let wid = AXWindow.windowID(of: window), !onScreen.contains(wid) { continue }
            enqueueWindowAndSheets(window, isFromPanelService: true)
        }
    }

    private func makeHandle(pid: pid_t, isPanelService: Bool) -> AXObserverHandle? {
        AXObserverHandle.attach(pid: pid, optional: dialogNotifications, requireAny: true) { [weak self] notification, element in
            self?.handleAXNotification(notification, element: element, pid: pid, isPanelService: isPanelService)
        }
    }

    private func detachAllObservers() {
        pendingPanelDiscoveryWorkItem?.cancel(); pendingPanelDiscoveryWorkItem = nil
        panelAttachRetryItems.values.forEach { $0.cancel() }
        panelAttachRetryItems.removeAll()
        activeAppHandle?.invalidate(); activeAppHandle = nil
        panelServiceHandles.values.forEach { $0.invalidate() }
        panelServiceHandles.removeAll()
        pipeline.reset()
    }

    private func handleAXNotification(_ notification: String, element: AXUIElement, pid: pid_t, isPanelService: Bool) {
        guard isStarted, !isStopped, isEffectivelyEnabled else { return }
        if notification == kAXUIElementDestroyedNotification {
            pipeline.handleDestroyed(element)
        } else if notification == kAXSheetCreatedNotification || notification == kAXWindowCreatedNotification {
            enqueue(element, isFromPanelService: isPanelService)
            if !isPanelService { schedulePanelServiceDiscoveryScan() }
        } else if notification == kAXFocusedWindowChangedNotification || notification == kAXMainWindowChangedNotification {
            pruneClosedPanels()
            pipeline.schedulePrune()
            if let appElement = isPanelService ? panelServiceHandles[pid]?.appElement : activeAppHandle?.appElement,
               let candidate = AXHelper.resolveFocusChangedWindow(element: element, notification: notification, appElement: appElement, allowSheet: true)
            {
                enqueueWindowAndSheets(candidate, isFromPanelService: isPanelService)
            }
            if !isPanelService {
                attachToAllRunningPanelServices(scanNew: true)
                scanAllPanelServiceWindows()
                schedulePanelServiceDiscoveryScan()
            }
        }
    }

    private func enqueueWindowAndSheets(_ window: AXUIElement, isFromPanelService: Bool) {
        enqueue(window, isFromPanelService: isFromPanelService)
        AXWindow.elementArrayAttribute("AXSheets", of: window).forEach { enqueue($0, isFromPanelService: isFromPanelService) }
    }

    private func enqueue(_ element: AXUIElement, isFromPanelService: Bool) {
        pipeline.enqueue(element) { [weak self] in
            guard let self else { return .ignored(title: nil, reason: "stopped", transient: false, rememberIgnored: false) }
            if let wid = AXWindow.windowID(of: element), !AXHelper.isWindowOnScreen(wid) {
                return .ignored(title: nil, reason: "panel window \(wid) is not on-screen yet", transient: true, rememberIgnored: false)
            }
            let snap = AXHelper.fileDialogSnapshot(of: element, isFromPanelService: isFromPanelService)
            let result = FileDialogClassifier.classify(snap)
            switch result {
            case .ignored(let reason):
                return .ignored(title: snap.title, reason: reason, transient: FileDialogClassifier.isTransientlyUnready(snap, classification: result), rememberIgnored: false)
            case .fileDialog(let classifiedIsSheet):
                let isSheet = classifiedIsSheet || !AXWindow.isAttributeSettable(kAXPositionAttribute, of: element)
                let trimmed = snap.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let title = trimmed.isEmpty ? (isSheet ? "文件选择表单" : "文件选择窗口") : trimmed
                return .matched(title: title, frame: snap.frame, isSheet: isSheet) { screen, current in
                    WindowFramePlanner.targetFrameForFileDialog(for: current, isSheet: isSheet, on: screen, config: self.config)
                }
            }
        }
    }

    private func pruneClosedPanels() {
        var visibleKeys = Set<UInt64>()
        let handles = Array(panelServiceHandles.values) + (activeAppHandle.map { [$0] } ?? [])
        for handle in handles {
            let onScreenIDs = AXHelper.windowIDs(forPID: handle.pid, onScreenOnly: true, normalLayerOnly: true)
            onScreenIDs.forEach { visibleKeys.insert(AXHelper.windowIdentityKey(forWindowID: $0)) }
            for window in AXWindow.elementArrayAttribute(kAXWindowsAttribute, of: handle.appElement) {
                if isElementVisible(window, onScreenIDs: onScreenIDs) {
                    visibleKeys.insert(pipeline.identityKey(of: window))
                }
                for sheet in AXWindow.elementArrayAttribute("AXSheets", of: window) {
                    if isElementVisible(sheet, onScreenIDs: onScreenIDs) {
                        visibleKeys.insert(pipeline.identityKey(of: sheet))
                    }
                }
            }
        }
        pipeline.prune(keeping: visibleKeys)
    }

    private func isElementVisible(_ element: AXUIElement, onScreenIDs: Set<CGWindowID>) -> Bool {
        if let wid = AXWindow.windowID(of: element) {
            return onScreenIDs.contains(wid) || AXHelper.isWindowOnScreen(wid)
        }
        guard let frame = AXWindow.frame(of: element) else { return false }
        return WindowFramePlanner.isReadyFrame(frame)
    }
}
