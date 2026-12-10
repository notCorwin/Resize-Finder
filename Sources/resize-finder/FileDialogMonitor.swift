import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import ResizeFinderCore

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
        guard isStarted, !isStopped, isEffectivelyEnabled, AXHelper.isTrusted(prompt: false) else { return }
        if let app = NSWorkspace.shared.frontmostApplication {
            syncActiveApp(pid: app.processIdentifier, bundleIdentifier: app.bundleIdentifier, scanNow: false)
        }
        attachToAllRunningPanelServices()
    }

    private func registerWorkspaceObservers() {
        workspaceObservers = [
            AXHelper.observeWorkspace(NSWorkspace.didActivateApplicationNotification) { [weak self] app in
                guard let self, let app, self.isStarted, !self.isStopped, self.isEffectivelyEnabled, AXHelper.isTrusted(prompt: false) else { return }
                self.pipeline.schedulePrune()
                self.attachToAllRunningPanelServices()
                self.syncActiveApp(pid: app.processIdentifier, bundleIdentifier: app.bundleIdentifier, scanNow: true)
            },
            AXHelper.observeWorkspace(NSWorkspace.didLaunchApplicationNotification) { [weak self] app in
                guard let self, app?.bundleIdentifier == panelServiceBundleID, let pid = app?.processIdentifier,
                      self.isStarted, !self.isStopped, self.isEffectivelyEnabled, AXHelper.isTrusted(prompt: false),
                      self.panelServiceHandles[pid] == nil, let handle = self.makeHandle(pid: pid, isPanelService: true)
                else { return }
                self.panelServiceHandles[pid] = handle
                self.logger.debug("Attached FileDialogMonitor to openAndSavePanelService (pid=\(pid)).")
            },
            AXHelper.observeWorkspace(NSWorkspace.didTerminateApplicationNotification) { [weak self] app in
                guard let self, let pid = app?.processIdentifier else { return }
                if self.activeAppHandle?.pid == pid { self.activeAppHandle?.invalidate(); self.activeAppHandle = nil }
                self.panelServiceHandles.removeValue(forKey: pid)?.invalidate()
            },
            AXHelper.observeWorkspace(NSWorkspace.didWakeNotification) { [weak self] _ in
                guard let self, self.isStarted, !self.isStopped, self.isEffectivelyEnabled else { return }
                self.detachAllObservers(); self.refreshObserversIfTrusted()
            },
        ]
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
        if scanNow, let active = activeAppHandle, let focused = AXHelper.elementAttribute(kAXFocusedWindowAttribute, of: active.appElement) {
            enqueueWindowAndSheets(focused, isFromPanelService: false)
        }
    }

    private func attachToAllRunningPanelServices() {
        let services = NSRunningApplication.runningApplications(withBundleIdentifier: panelServiceBundleID)
        let livePIDs = Set(services.map(\.processIdentifier))
        for pid in panelServiceHandles.keys where !livePIDs.contains(pid) { panelServiceHandles.removeValue(forKey: pid)?.invalidate() }
        for app in services where panelServiceHandles[app.processIdentifier] == nil {
            if let handle = makeHandle(pid: app.processIdentifier, isPanelService: true) { panelServiceHandles[app.processIdentifier] = handle }
        }
    }

    private func makeHandle(pid: pid_t, isPanelService: Bool) -> AXObserverHandle? {
        AXObserverHandle.attach(pid: pid, optional: dialogNotifications, requireAny: true) { [weak self] notification, element in
            self?.handleAXNotification(notification, element: element, pid: pid, isPanelService: isPanelService)
        }
    }

    private func detachAllObservers() {
        activeAppHandle?.invalidate(); activeAppHandle = nil
        panelServiceHandles.values.forEach { $0.invalidate() }
        panelServiceHandles.removeAll()
        pipeline.reset()
    }

    private func handleAXNotification(_ notification: String, element: AXUIElement, pid: pid_t, isPanelService: Bool) {
        guard isStarted, !isStopped, isEffectivelyEnabled else { return }
        if notification == kAXUIElementDestroyedNotification { pipeline.handleDestroyed(element) }
        else if notification == kAXSheetCreatedNotification || notification == kAXWindowCreatedNotification { enqueue(element, isFromPanelService: isPanelService) }
        else if (notification == kAXFocusedWindowChangedNotification || notification == kAXMainWindowChangedNotification),
                let appElement = isPanelService ? panelServiceHandles[pid]?.appElement : activeAppHandle?.appElement,
                let candidate = AXHelper.resolveFocusChangedWindow(element: element, notification: notification, appElement: appElement, allowSheet: true)
        { enqueueWindowAndSheets(candidate, isFromPanelService: isPanelService) }
    }

    private func enqueueWindowAndSheets(_ window: AXUIElement, isFromPanelService: Bool) {
        enqueue(window, isFromPanelService: isFromPanelService)
        AXHelper.elementArrayAttribute("AXSheets", of: window).forEach { enqueue($0, isFromPanelService: isFromPanelService) }
    }

    private func enqueue(_ element: AXUIElement, isFromPanelService: Bool) {
        pipeline.enqueue(element) { [weak self] in
            guard let self else { return .ignored(title: nil, reason: "stopped", transient: false, rememberIgnored: false) }
            let snap = AXHelper.fileDialogSnapshot(of: element, isFromPanelService: isFromPanelService)
            let result = FileDialogClassifier.classify(snap)
            switch result {
            case .ignored(let reason):
                return .ignored(title: snap.title, reason: reason, transient: FileDialogClassifier.isTransientlyUnready(snap, classification: result), rememberIgnored: false)
            case .fileDialog(let isSheet):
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
        for handle in Array(panelServiceHandles.values) + (activeAppHandle.map { [$0] } ?? []) {
            AXHelper.windowIDs(forPID: handle.pid, onScreenOnly: true).forEach { visibleKeys.insert(AXHelper.windowIdentityKey(forWindowID: $0)) }
            for window in AXHelper.elementArrayAttribute(kAXWindowsAttribute, of: handle.appElement) {
                visibleKeys.insert(AXHelper.windowIdentityKey(of: window))
                AXHelper.elementArrayAttribute("AXSheets", of: window).forEach { visibleKeys.insert(AXHelper.windowIdentityKey(of: $0)) }
            }
        }
        pipeline.prune(keeping: visibleKeys)
    }
}
