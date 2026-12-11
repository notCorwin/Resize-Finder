import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import ResizeFinderCore

private let finderBundleIdentifier = "com.apple.finder"

struct ResizeEvent: Sendable, Equatable {
    let title: String
    let fromFrame, toFrame: CGRect
    let timestamp: Date
}

struct OpenFinderWindow: Identifiable, Equatable, Sendable {
    let id: UInt64
    let title: String
    let width: Int
    let height: Int
}

struct MonitorStatus: Sendable, Equatable {
    let isTrusted, isAttached: Bool
    let finderPID: pid_t?
}

@MainActor
final class FinderWindowMonitor {
    private var config: AppConfig
    private let dryRun, promptIfUntrusted: Bool
    private let logger: Logger

    var onStatusChange: ((MonitorStatus) -> Void)?
    var onResizeEvent: ((ResizeEvent) -> Void)?
    var onScreensChange: (() -> Void)?
    var onWindowsChanged: (() -> Void)?

    private var observerHandle: AXObserverHandle?
    private let pipeline: WindowResizePipeline
    private let fileDialogMonitor: FileDialogMonitor
    private var permissionTimer: Timer?
    private var attachRetryWorkItem: DispatchWorkItem?
    private var backgroundActivity: NSObjectProtocol?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var didLogMissingPermission = false, hasPromptedForPermission = false, isStopped = false

    init(config: AppConfig, dryRun: Bool, promptIfUntrusted: Bool = true, logger: Logger) {
        (self.config, self.dryRun, self.promptIfUntrusted, self.logger) = (config, dryRun, promptIfUntrusted, logger)
        self.pipeline = WindowResizePipeline(kindLabel: "", dryRun: dryRun, logger: logger)
        self.fileDialogMonitor = FileDialogMonitor(config: config, dryRun: dryRun, logger: logger)
        self.fileDialogMonitor.onResizeEvent = { [weak self] in self?.onResizeEvent?($0) }
        self.pipeline.configure(
            timing: { [weak self] in self?.config.timing ?? .default },
            isRunning: { [weak self] in self.map { !$0.isStopped } ?? false },
            isEnabled: { [weak self] in self?.config.enabled ?? false },
            prune: { [weak self] in self?.pruneClosedWindows() },
            onResize: { [weak self] in self?.onResizeEvent?($0) }
        )
    }

    var currentStatus: MonitorStatus {
        MonitorStatus(isTrusted: AXHelper.isTrusted(prompt: false), isAttached: observerHandle != nil, finderPID: observerHandle?.pid)
    }

    func updateConfig(_ newConfig: AppConfig) {
        config = newConfig
        fileDialogMonitor.updateConfig(newConfig)
        logger.debug("Updated monitor config (enabled=\(newConfig.enabled), sizing=\(newConfig.sizing.mode.rawValue), placement=\(newConfig.placement.mode.rawValue), fileDialogs=\(newConfig.fileDialogs.enabled)).")
    }

    func start() {
        guard !isStopped else { return }
        backgroundActivity = backgroundActivity ?? ProcessInfo.processInfo.beginActivity(
            options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical],
            reason: "Monitor Finder windows for automatic resizing"
        )
        logger.info("Starting Finder window monitor (enabled=\(config.enabled), dryRun=\(dryRun), sizing=\(config.sizing.mode.rawValue), placement=\(config.placement.mode.rawValue), fileDialogs=\(config.fileDialogs.enabled))")
        registerWorkspaceObservers()
        fileDialogMonitor.start()
        ensureTrustedAndAttach()
    }

    func stop() {
        guard !isStopped else { return }
        isStopped = true
        permissionTimer?.invalidate(); permissionTimer = nil
        fileDialogMonitor.stop()
        detachObserver()
        if let activity = backgroundActivity { ProcessInfo.processInfo.endActivity(activity); backgroundActivity = nil }
        for token in workspaceObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(token)
            NotificationCenter.default.removeObserver(token)
        }
        workspaceObservers.removeAll()
        logger.info("Stopped Finder window monitor.")
    }

    func requestAccessibilityPermission(openSettings: Bool = false) {
        hasPromptedForPermission = true
        _ = AXHelper.isTrusted(prompt: true)
        if openSettings { Self.openAccessibilitySettings() }
        ensureTrustedAndAttach()
    }

    static func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") { NSWorkspace.shared.open(url) }
    }

    func listOpenBrowserWindows() -> [OpenFinderWindow] {
        guard AXHelper.isTrusted(prompt: false), let pid = runningFinderPID() else { return [] }
        let appElement = observerHandle?.appElement ?? AXUIElementCreateApplication(pid)
        var seen = Set<UInt64>()
        return AXHelper.elementArrayAttribute(kAXWindowsAttribute, of: appElement).compactMap { window in
            let id = AXHelper.windowIdentityKey(of: window)
            guard seen.insert(id).inserted else { return nil }
            let snap = AXHelper.snapshot(of: window)
            guard WindowClassifier.classify(snap, config: config.filtering).isBrowserWindow,
                  let frame = snap.frame,
                  frame.width > 0, frame.height > 0 else { return nil }
            let title = snap.title?.isEmpty == false ? snap.title! : "Finder"
            return OpenFinderWindow(id: id, title: title, width: Int(frame.width.rounded()), height: Int(frame.height.rounded()))
        }
    }

    private func runningFinderPID() -> pid_t? {
        NSRunningApplication.runningApplications(withBundleIdentifier: finderBundleIdentifier).first?.processIdentifier
    }

    private func registerWorkspaceObservers() {
        workspaceObservers = [
            AXHelper.observeWorkspace(NSWorkspace.didLaunchApplicationNotification) { [weak self] app in
                guard let self, app?.bundleIdentifier == finderBundleIdentifier, let pid = app?.processIdentifier else { return }
                self.logger.info("Detected Finder launch (pid=\(pid)). Scheduling AX observer attach...")
                self.detachObserver(); self.scheduleAttach(pid: pid, delay: 0.4, attempt: 0)
            },
            AXHelper.observeWorkspace(NSWorkspace.didTerminateApplicationNotification) { [weak self] app in
                guard let self, app?.bundleIdentifier == finderBundleIdentifier, self.observerHandle?.pid == app?.processIdentifier else { return }
                self.logger.info("Detected Finder termination (pid=\(app!.processIdentifier)). Detaching AX observer.")
                self.detachObserver()
            },
            AXHelper.observeWorkspace(NSWorkspace.didActivateApplicationNotification) { [weak self] app in
                guard let self, !self.isStopped, app?.bundleIdentifier == finderBundleIdentifier, let pid = app?.processIdentifier else { return }
                guard AXHelper.isTrusted(prompt: false) else { self.ensureTrustedAndAttach(); return }
                if self.observerHandle?.pid != pid { self.attach(to: pid, attempt: 0) }
            },
            AXHelper.observeWorkspace(NSWorkspace.didWakeNotification) { [weak self] _ in
                guard let self, !self.isStopped else { return }
                guard AXHelper.isTrusted(prompt: false) else { self.ensureTrustedAndAttach(); return }
                if let pid = self.runningFinderPID() { self.attach(to: pid, attempt: 0, forceReattach: true, preserveHandled: self.observerHandle?.pid == pid) }
            },
            AXHelper.observeWorkspace(NSApplication.didChangeScreenParametersNotification, center: .default) { [weak self] _ in self?.onScreensChange?() },
        ]
    }

    private func ensureTrustedAndAttach() {
        guard !isStopped else { return }
        if AXHelper.isTrusted(prompt: false) {
            permissionTimer?.invalidate(); permissionTimer = nil; didLogMissingPermission = false
            if let pid = runningFinderPID() { attach(to: pid, attempt: 0) }
            fileDialogMonitor.refreshObserversIfTrusted()
            onStatusChange?(currentStatus)
            return
        }
        if promptIfUntrusted && !hasPromptedForPermission { hasPromptedForPermission = true; _ = AXHelper.isTrusted(prompt: true) }
        if !didLogMissingPermission {
            didLogMissingPermission = true
            logger.warn("Accessibility permission is not granted yet. Open System Settings -> Privacy & Security -> Accessibility and toggle Resize Finder ON. Polling every \(config.timing.permissionPollIntervalSec)s...")
        }
        onStatusChange?(currentStatus)
        if permissionTimer == nil {
            permissionTimer = Timer.scheduledTimer(withTimeInterval: config.timing.permissionPollIntervalSec, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.ensureTrustedAndAttach() }
            }
        }
    }

    private func scheduleAttach(pid: pid_t, delay: TimeInterval, attempt: Int, preserveHandled: Bool = false) {
        attachRetryWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.attach(to: pid, attempt: attempt, preserveHandled: preserveHandled) } }
        attachRetryWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    private func attach(to pid: pid_t, attempt: Int, forceReattach: Bool = false, preserveHandled: Bool = false) {
        guard !isStopped else { return }
        guard AXHelper.isTrusted(prompt: false) else { ensureTrustedAndAttach(); return }
        if !forceReattach && observerHandle?.pid == pid { onStatusChange?(currentStatus); return }

        let savedIgnored = preserveHandled ? pipeline.ignored : []
        detachObserver()

        let handle = AXObserverHandle.attach(
            pid: pid, required: [kAXWindowCreatedNotification],
            optional: [kAXFocusedWindowChangedNotification, kAXMainWindowChangedNotification, kAXUIElementDestroyedNotification, kAXResizedNotification, kAXTitleChangedNotification],
            onError: { [weak self] name, err in
                if name == "AXObserverCreate" || name == kAXWindowCreatedNotification {
                    self?.logger.warn("\(name) failed for Finder pid=\(pid) (err=\(err.rawValue), attempt=\(attempt)).")
                }
            },
            onEvent: { [weak self] notification, element in self?.handleAXNotification(notification, element: element) }
        )
        guard let handle else {
            if attempt < 5 { scheduleAttach(pid: pid, delay: 0.5, attempt: attempt + 1, preserveHandled: preserveHandled) }
            return
        }

        observerHandle = handle
        let liveKeys = liveWindowKeys(from: handle.appElement, pid: pid)
        pipeline.handled = liveKeys
        pipeline.ignored = preserveHandled ? savedIgnored.intersection(liveKeys) : []
        logger.info("Attached AXObserver to Finder (pid=\(pid)); tracking \(pipeline.handled.count) pre-existing window(s).")
        onStatusChange?(currentStatus)
    }

    private func detachObserver() {
        attachRetryWorkItem?.cancel(); attachRetryWorkItem = nil
        pipeline.reset()
        observerHandle?.invalidate(); observerHandle = nil
        onStatusChange?(currentStatus)
    }

    private func liveWindowKeys(from appElement: AXUIElement, pid: pid_t) -> Set<UInt64> {
        var keys = Set(AXHelper.windowIDs(forPID: pid).map(AXHelper.windowIdentityKey(forWindowID:)))
        AXHelper.elementArrayAttribute(kAXWindowsAttribute, of: appElement).forEach { keys.insert(AXHelper.windowIdentityKey(of: $0)) }
        return keys
    }

    private func pruneClosedWindows() {
        guard let handle = observerHandle else { return }
        pipeline.prune(keeping: liveWindowKeys(from: handle.appElement, pid: handle.pid))
    }

    private func handleAXNotification(_ notification: String, element: AXUIElement) {
        guard !isStopped else { return }
        if notification == kAXUIElementDestroyedNotification { pipeline.handleDestroyed(element) }
        else if notification == kAXWindowCreatedNotification { enqueue(element) }
        else if (notification == kAXFocusedWindowChangedNotification || notification == kAXMainWindowChangedNotification),
                let appElement = observerHandle?.appElement,
                let target = AXHelper.resolveFocusChangedWindow(element: element, notification: notification, appElement: appElement)
        { enqueue(target) }
        onWindowsChanged?()
    }

    private func enqueue(_ window: AXUIElement) {
        pipeline.enqueue(window) { [weak self] in
            guard let self else { return .ignored(title: nil, reason: "stopped", transient: false, rememberIgnored: false) }
            let snap = AXHelper.snapshot(of: window), result = WindowClassifier.classify(snap, config: self.config.filtering)
            if case .ignored(let reason) = result {
                return .ignored(title: snap.title, reason: reason, transient: WindowClassifier.isTransientlyUnready(snap, classification: result), rememberIgnored: true)
            }
            let identityKey = AXHelper.windowIdentityKey(of: window)
            return .matched(title: snap.title?.isEmpty == false ? snap.title! : "Finder", frame: snap.frame, isSheet: false) { screen, current in
                WindowFramePlanner.targetFrame(for: current, on: screen, existingWindowFrames: self.existingBrowserWindowFrames(excludingKey: identityKey), config: self.config)
            }
        }
    }

    private func existingBrowserWindowFrames(excludingKey: UInt64) -> [CGRect] {
        guard let appElement = observerHandle?.appElement else { return [] }
        return AXHelper.elementArrayAttribute(kAXWindowsAttribute, of: appElement).compactMap { win in
            guard AXHelper.windowIdentityKey(of: win) != excludingKey else { return nil }
            let snap = AXHelper.snapshot(of: win)
            return WindowClassifier.classify(snap, config: config.filtering).isBrowserWindow ? snap.frame : nil
        }
    }
}
