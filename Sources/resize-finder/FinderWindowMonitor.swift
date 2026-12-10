import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import ResizeFinderCore

private let finderBundleIdentifier = "com.apple.finder"

struct ResizeEvent: Sendable, Equatable {
    let title: String
    let fromFrame: CGRect
    let toFrame: CGRect
    let timestamp: Date
}

struct MonitorStatus: Sendable, Equatable {
    let isTrusted: Bool
    let isAttached: Bool
    let finderPID: pid_t?
}

private func axObserverCallback(
    _ observer: AXObserver,
    _ element: AXUIElement,
    _ notification: CFString,
    _ refcon: UnsafeMutableRawPointer?
) {
    guard let refcon else { return }
    let monitor = Unmanaged<FinderWindowMonitor>.fromOpaque(refcon).takeUnretainedValue()
    let notificationName = notification as String
    nonisolated(unsafe) let axElement = element
    MainActor.assumeIsolated {
        monitor.handleAXNotification(notificationName, element: axElement)
    }
}

@MainActor
final class FinderWindowMonitor {
    private var config: AppConfig
    private let dryRun: Bool
    private let promptIfUntrusted: Bool
    private let logger: Logger

    var onStatusChange: ((MonitorStatus) -> Void)?
    var onResizeEvent: ((ResizeEvent) -> Void)?
    var onScreensChange: (() -> Void)?

    private var finderPID: pid_t?
    private var finderAppElement: AXUIElement?
    private var observer: AXObserver?
    private var handledWindows = Set<UInt64>()
    private var definitivelyIgnoredWindows = Set<UInt64>()
    private var inFlightWindows = Set<UInt64>()
    private let fileDialogMonitor: FileDialogMonitor

    private var permissionTimer: Timer?
    private var attachRetryWorkItem: DispatchWorkItem?
    private var pendingPruneWorkItem: DispatchWorkItem?
    private var verificationWorkItems: [UInt64: [DispatchWorkItem]] = [:]
    private var backgroundActivity: NSObjectProtocol?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var didLogMissingPermission = false
    private var hasPromptedForPermission = false
    private var isStopped = false

    init(config: AppConfig, dryRun: Bool, promptIfUntrusted: Bool = true, logger: Logger) {
        self.config = config
        self.dryRun = dryRun
        self.promptIfUntrusted = promptIfUntrusted
        self.logger = logger
        self.fileDialogMonitor = FileDialogMonitor(config: config, dryRun: dryRun, logger: logger)
        self.fileDialogMonitor.onResizeEvent = { [weak self] event in
            self?.onResizeEvent?(event)
        }
    }

    var currentStatus: MonitorStatus {
        MonitorStatus(
            isTrusted: AXHelper.isTrusted(prompt: false),
            isAttached: observer != nil,
            finderPID: finderPID
        )
    }

    func updateConfig(_ newConfig: AppConfig) {
        self.config = newConfig
        fileDialogMonitor.updateConfig(newConfig)
        logger.debug(
            "Updated monitor config (enabled=\(newConfig.enabled), sizing=\(newConfig.sizing.mode.rawValue), placement=\(newConfig.placement.mode.rawValue), fileDialogs=\(newConfig.fileDialogs.enabled))."
        )
    }

    func start() {
        guard !isStopped else { return }
        if backgroundActivity == nil {
            backgroundActivity = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical],
                reason: "Monitor Finder windows for automatic resizing"
            )
        }
        logger.info(
            "Starting Finder window monitor (enabled=\(config.enabled), dryRun=\(dryRun), sizing=\(config.sizing.mode.rawValue), placement=\(config.placement.mode.rawValue), fileDialogs=\(config.fileDialogs.enabled))"
        )
        registerWorkspaceObservers()
        fileDialogMonitor.start()
        ensureTrustedAndAttach()
    }

    func stop() {
        guard !isStopped else { return }
        isStopped = true

        permissionTimer?.invalidate()
        permissionTimer = nil

        attachRetryWorkItem?.cancel()
        attachRetryWorkItem = nil

        pendingPruneWorkItem?.cancel()
        pendingPruneWorkItem = nil

        cancelAllVerificationWorkItems()
        fileDialogMonitor.stop()
        detachObserver()

        if let activity = backgroundActivity {
            ProcessInfo.processInfo.endActivity(activity)
            backgroundActivity = nil
        }

        let wsCenter = NSWorkspace.shared.notificationCenter
        for token in workspaceObservers {
            wsCenter.removeObserver(token)
            NotificationCenter.default.removeObserver(token)
        }
        workspaceObservers.removeAll()
        logger.info("Stopped Finder window monitor.")
    }

    func requestAccessibilityPermission(openSettings: Bool = false) {
        hasPromptedForPermission = true
        _ = AXHelper.isTrusted(prompt: true)
        if openSettings {
            Self.openAccessibilitySettings()
        }
        ensureTrustedAndAttach()
    }

    static func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    func captureFrontmostBrowserWindow() -> (title: String, size: CGSize)? {
        guard AXHelper.isTrusted(prompt: false) else { return nil }
        guard let finder = NSRunningApplication.runningApplications(
            withBundleIdentifier: finderBundleIdentifier
        ).first else {
            return nil
        }

        let appElement = finderAppElement ?? AXUIElementCreateApplication(finder.processIdentifier)
        let windows = AXHelper.elementArrayAttribute(kAXWindowsAttribute, of: appElement)
        for window in windows {
            let snapshot = AXHelper.snapshot(of: window)
            if WindowClassifier.classify(snapshot, config: config.filtering).isBrowserWindow,
               let frame = snapshot.frame
            {
                let title = (snapshot.title?.isEmpty == false) ? snapshot.title! : "Finder"
                return (title, frame.size)
            }
        }
        return nil
    }

    private func notifyStatus() {
        onStatusChange?(currentStatus)
    }

    private func registerWorkspaceObservers() {
        let wsCenter = NSWorkspace.shared.notificationCenter

        let launchToken = wsCenter.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard
                let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                app.bundleIdentifier == finderBundleIdentifier
            else { return }
            let pid = app.processIdentifier
            MainActor.assumeIsolated {
                self?.handleFinderLaunched(pid: pid)
            }
        }

        let terminateToken = wsCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard
                let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                app.bundleIdentifier == finderBundleIdentifier
            else { return }
            let pid = app.processIdentifier
            MainActor.assumeIsolated {
                self?.handleFinderTerminated(pid: pid)
            }
        }

        let activateToken = wsCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard
                let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                app.bundleIdentifier == finderBundleIdentifier
            else { return }
            let pid = app.processIdentifier
            MainActor.assumeIsolated {
                self?.handleFinderActivated(pid: pid)
            }
        }

        let wakeToken = wsCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleSystemDidWake()
            }
        }

        let screenToken = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let screens = AXHelper.currentScreenDescriptors()
                self.logger.debug("Display configuration changed: \(screens.count) display(s) detected.")
                self.onScreensChange?()
            }
        }

        workspaceObservers = [launchToken, terminateToken, activateToken, wakeToken, screenToken]
    }

    private func ensureTrustedAndAttach() {
        guard !isStopped else { return }

        if AXHelper.isTrusted(prompt: false) {
            permissionTimer?.invalidate()
            permissionTimer = nil
            didLogMissingPermission = false
            attachToRunningFinder(attempt: 0)
            fileDialogMonitor.refreshObserversIfTrusted()
            notifyStatus()
            return
        }

        if promptIfUntrusted && !hasPromptedForPermission {
            hasPromptedForPermission = true
            logger.info("Requesting Accessibility permission via macOS system prompt...")
            _ = AXHelper.isTrusted(prompt: true)
        }

        if !didLogMissingPermission {
            didLogMissingPermission = true
            logger.warn(
                "Accessibility permission is not granted yet. Click 'Open System Settings' in the prompt (or go to System Settings -> Privacy & Security -> Accessibility) and toggle ResizeFinder ON. Polling every \(config.timing.permissionPollIntervalSec)s..."
            )
        }

        notifyStatus()

        if permissionTimer == nil {
            let interval = config.timing.permissionPollIntervalSec
            permissionTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.ensureTrustedAndAttach()
                }
            }
        }
    }

    private func handleFinderLaunched(pid: pid_t) {
        logger.info("Detected Finder launch (pid=\(pid)). Scheduling AX observer attach...")
        detachObserver()
        scheduleAttach(pid: pid, delay: 0.4, attempt: 0)
    }

    private func handleFinderTerminated(pid: pid_t) {
        if finderPID == pid {
            logger.info("Detected Finder termination (pid=\(pid)). Detaching AX observer.")
            detachObserver()
        }
    }

    private func handleFinderActivated(pid: pid_t) {
        guard !isStopped else { return }
        guard AXHelper.isTrusted(prompt: false) else {
            ensureTrustedAndAttach()
            return
        }
        if finderPID != pid || observer == nil {
            logger.info("Finder activated (pid=\(pid)) without active observer; re-attaching...")
            attach(to: pid, attempt: 0, preserveHandledWindows: finderPID == pid)
        }
    }

    private func handleSystemDidWake() {
        guard !isStopped else { return }
        logger.debug("System woke from sleep; verifying Finder AX observer...")
        guard AXHelper.isTrusted(prompt: false) else {
            ensureTrustedAndAttach()
            return
        }
        guard let finder = NSRunningApplication.runningApplications(
            withBundleIdentifier: finderBundleIdentifier
        ).first else {
            return
        }
        let pid = finder.processIdentifier
        let preserve = (finderPID == pid)
        attach(to: pid, attempt: 0, forceReattach: true, preserveHandledWindows: preserve)
    }

    private func attachToRunningFinder(attempt: Int) {
        guard !isStopped else { return }
        guard let finder = NSRunningApplication.runningApplications(
            withBundleIdentifier: finderBundleIdentifier
        ).first else {
            logger.debug("Finder is not currently running; waiting for launch notification.")
            return
        }
        attach(to: finder.processIdentifier, attempt: attempt)
    }

    private func scheduleAttach(pid: pid_t, delay: TimeInterval, attempt: Int, preserveHandledWindows: Bool = false) {
        attachRetryWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                self?.attach(to: pid, attempt: attempt, preserveHandledWindows: preserveHandledWindows)
            }
        }
        attachRetryWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: workItem)
    }

    private func attach(
        to pid: pid_t,
        attempt: Int,
        forceReattach: Bool = false,
        preserveHandledWindows: Bool = false
    ) {
        guard !isStopped else { return }
        guard AXHelper.isTrusted(prompt: false) else {
            ensureTrustedAndAttach()
            return
        }
        if !forceReattach && finderPID == pid && observer != nil {
            notifyStatus()
            return
        }

        let savedHandled = preserveHandledWindows ? handledWindows : []
        let savedIgnored = preserveHandledWindows ? definitivelyIgnoredWindows : []

        detachObserver()

        var newObserver: AXObserver?
        let createErr = AXObserverCreate(pid, axObserverCallback, &newObserver)
        guard createErr == .success, let createdObserver = newObserver else {
            logger.warn("AXObserverCreate failed for Finder pid=\(pid) (err=\(createErr.rawValue), attempt=\(attempt)).")
            if attempt < 5 {
                scheduleAttach(pid: pid, delay: 0.5, attempt: attempt + 1, preserveHandledWindows: preserveHandledWindows)
            }
            return
        }

        let appElement = AXUIElementCreateApplication(pid)
        let refcon = Unmanaged.passUnretained(self).toOpaque()

        let createdErr = AXObserverAddNotification(
            createdObserver,
            appElement,
            kAXWindowCreatedNotification as CFString,
            refcon
        )
        guard createdErr == .success else {
            logger.warn("AXObserverAddNotification(WindowCreated) failed (err=\(createdErr.rawValue), attempt=\(attempt)).")
            if attempt < 5 {
                scheduleAttach(pid: pid, delay: 0.5, attempt: attempt + 1, preserveHandledWindows: preserveHandledWindows)
            }
            return
        }

        let optionalNotifications: [String] = [
            kAXFocusedWindowChangedNotification,
            kAXMainWindowChangedNotification,
            kAXUIElementDestroyedNotification,
        ]
        for notificationName in optionalNotifications {
            let err = AXObserverAddNotification(
                createdObserver,
                appElement,
                notificationName as CFString,
                refcon
            )
            if err != .success && err != .notificationAlreadyRegistered {
                logger.debug("AXObserverAddNotification(\(notificationName)) returned \(err.rawValue); continuing.")
            }
        }

        let runLoopSource = AXObserverGetRunLoopSource(createdObserver)
        CFRunLoopAddSource(CFRunLoopGetMain(), runLoopSource, .commonModes)

        self.finderPID = pid
        self.finderAppElement = appElement
        self.observer = createdObserver

        if preserveHandledWindows {
            self.handledWindows = savedHandled
            self.definitivelyIgnoredWindows = savedIgnored
        }
        recordPreExistingWindows(from: appElement, pid: pid, preservingExisting: preserveHandledWindows)
        logger.info("Attached AXObserver to Finder (pid=\(pid)); tracking \(handledWindows.count) pre-existing window(s).")
        notifyStatus()
    }

    private func detachObserver() {
        attachRetryWorkItem?.cancel()
        attachRetryWorkItem = nil

        pendingPruneWorkItem?.cancel()
        pendingPruneWorkItem = nil

        cancelAllVerificationWorkItems()

        if let observer, let appElement = finderAppElement {
            AXObserverRemoveNotification(observer, appElement, kAXWindowCreatedNotification as CFString)
            AXObserverRemoveNotification(observer, appElement, kAXFocusedWindowChangedNotification as CFString)
            AXObserverRemoveNotification(observer, appElement, kAXMainWindowChangedNotification as CFString)
            AXObserverRemoveNotification(observer, appElement, kAXUIElementDestroyedNotification as CFString)
            let runLoopSource = AXObserverGetRunLoopSource(observer)
            CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
        }

        observer = nil
        finderAppElement = nil
        finderPID = nil
        handledWindows.removeAll()
        definitivelyIgnoredWindows.removeAll()
        inFlightWindows.removeAll()
        notifyStatus()
    }

    private func liveWindowKeys(from appElement: AXUIElement, pid: pid_t) -> Set<UInt64> {
        var keys = Set<UInt64>()
        for cgID in AXHelper.liveWindowIDs(forPID: pid) {
            keys.insert(AXHelper.windowIdentityKey(forWindowID: cgID))
        }
        for window in AXHelper.elementArrayAttribute(kAXWindowsAttribute, of: appElement) {
            keys.insert(AXHelper.windowIdentityKey(of: window))
        }
        return keys
    }

    private func recordPreExistingWindows(from appElement: AXUIElement, pid: pid_t, preservingExisting: Bool) {
        let liveKeys = liveWindowKeys(from: appElement, pid: pid)
        handledWindows = liveKeys
        if preservingExisting {
            definitivelyIgnoredWindows.formIntersection(liveKeys)
        } else {
            definitivelyIgnoredWindows.removeAll()
        }
    }

    private func pruneClosedWindows() {
        guard let appElement = finderAppElement, let pid = finderPID else { return }
        let liveKeys = liveWindowKeys(from: appElement, pid: pid)
        handledWindows.formIntersection(liveKeys)
        definitivelyIgnoredWindows.formIntersection(liveKeys)
    }

    private func schedulePruneClosedWindows() {
        pendingPruneWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                self?.pruneClosedWindows()
            }
        }
        pendingPruneWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: workItem)
    }

    func handleAXNotification(_ notification: String, element: AXUIElement) {
        guard !isStopped else { return }

        if notification == kAXUIElementDestroyedNotification {
            let key = AXHelper.windowIdentityKey(of: element)
            handledWindows.remove(key)
            definitivelyIgnoredWindows.remove(key)
            inFlightWindows.remove(key)
            cancelVerificationWorkItems(for: key)
            schedulePruneClosedWindows()
            return
        }

        if notification == kAXWindowCreatedNotification {
            enqueueCandidateWindow(element)
            return
        }

        if notification == kAXFocusedWindowChangedNotification || notification == kAXMainWindowChangedNotification {
            let targetWindow: AXUIElement
            if AXHelper.stringAttribute(kAXRoleAttribute, of: element) == kAXWindowRole {
                targetWindow = element
            } else if let appElement = finderAppElement,
                      let resolved = AXHelper.elementAttribute(
                          notification == kAXFocusedWindowChangedNotification
                              ? kAXFocusedWindowAttribute
                              : kAXMainWindowAttribute,
                          of: appElement
                      )
            {
                targetWindow = resolved
            } else {
                return
            }

            enqueueCandidateWindow(targetWindow)
        }
    }

    private func enqueueCandidateWindow(_ window: AXUIElement) {
        let key = AXHelper.windowIdentityKey(of: window)
        if handledWindows.contains(key) || definitivelyIgnoredWindows.contains(key) || inFlightWindows.contains(key) {
            return
        }
        inFlightWindows.insert(key)

        let delaySec = Double(config.timing.settleDelayMs) / 1000.0
        DispatchQueue.main.asyncAfter(deadline: .now() + delaySec) { [weak self] in
            self?.processCreatedWindow(window, scheduledKey: key, attempt: 0)
        }
    }

    private func processCreatedWindow(_ window: AXUIElement, scheduledKey: UInt64, attempt: Int) {
        guard !isStopped else {
            inFlightWindows.remove(scheduledKey)
            return
        }

        let identityKey = AXHelper.windowIdentityKey(of: window)
        if handledWindows.contains(identityKey) || definitivelyIgnoredWindows.contains(identityKey) {
            inFlightWindows.remove(scheduledKey)
            inFlightWindows.remove(identityKey)
            logger.debug("Skipping already-handled window key=\(identityKey).")
            return
        }

        guard config.enabled else {
            inFlightWindows.remove(scheduledKey)
            inFlightWindows.remove(identityKey)
            handledWindows.insert(identityKey)
            logger.debug("Monitor is paused; skipping newly created window.")
            return
        }

        let snapshot = AXHelper.snapshot(of: window)
        let classification = WindowClassifier.classify(snapshot, config: config.filtering)

        switch classification {
        case .ignored(let reason):
            let transient = WindowClassifier.isTransientlyUnready(snapshot, classification: classification)
            if transient && attempt < config.timing.retryCount {
                let retryDelaySec = Double(config.timing.retryIntervalMs) / 1000.0
                logger.debug("Retrying window classification (attempt \(attempt + 1)/\(config.timing.retryCount)): \(reason)")
                DispatchQueue.main.asyncAfter(deadline: .now() + retryDelaySec) { [weak self] in
                    self?.processCreatedWindow(window, scheduledKey: scheduledKey, attempt: attempt + 1)
                }
            } else {
                inFlightWindows.remove(scheduledKey)
                inFlightWindows.remove(identityKey)
                if !transient {
                    definitivelyIgnoredWindows.insert(identityKey)
                }
                logger.debug("Ignored Finder window '\(snapshot.title ?? "")': \(reason)")
            }
            return

        case .browserWindow:
            guard let currentFrame = snapshot.frame else {
                if attempt < config.timing.retryCount {
                    let retryDelaySec = Double(config.timing.retryIntervalMs) / 1000.0
                    DispatchQueue.main.asyncAfter(deadline: .now() + retryDelaySec) { [weak self] in
                        self?.processCreatedWindow(window, scheduledKey: scheduledKey, attempt: attempt + 1)
                    }
                } else {
                    inFlightWindows.remove(scheduledKey)
                    inFlightWindows.remove(identityKey)
                }
                return
            }

            pruneClosedWindows()
            if handledWindows.contains(identityKey) {
                inFlightWindows.remove(scheduledKey)
                inFlightWindows.remove(identityKey)
                return
            }

            let screens = AXHelper.currentScreenDescriptors()
            guard let targetScreen = WindowFramePlanner.selectScreen(for: currentFrame, screens: screens) else {
                inFlightWindows.remove(scheduledKey)
                inFlightWindows.remove(identityKey)
                logger.warn("No displays available; cannot compute target frame.")
                return
            }

            let otherBrowserFrames = existingBrowserWindowFrames(excludingKey: identityKey)
            let targetFrame = WindowFramePlanner.targetFrame(
                for: currentFrame,
                on: targetScreen,
                existingWindowFrames: otherBrowserFrames,
                config: config
            )

            let title = (snapshot.title?.isEmpty == false) ? snapshot.title! : "Finder"
            if dryRun {
                inFlightWindows.remove(scheduledKey)
                inFlightWindows.remove(identityKey)
                handledWindows.insert(identityKey)
                logger.info(
                    "[DRY-RUN] Would resize '\(title)' from \(formatRect(currentFrame)) to \(formatRect(targetFrame))"
                )
            } else {
                let ok = AXHelper.applyFrame(targetFrame, to: window)
                if ok {
                    inFlightWindows.remove(scheduledKey)
                    inFlightWindows.remove(identityKey)
                    handledWindows.insert(identityKey)
                    logger.info("Resized '\(title)' from \(formatRect(currentFrame)) -> \(formatRect(targetFrame))")
                    onResizeEvent?(
                        ResizeEvent(
                            title: title,
                            fromFrame: currentFrame,
                            toFrame: targetFrame,
                            timestamp: Date()
                        )
                    )
                    schedulePostResizeVerification(
                        window: window,
                        identityKey: identityKey,
                        targetFrame: targetFrame,
                        title: title
                    )
                } else if attempt < config.timing.retryCount {
                    let retryDelaySec = Double(config.timing.retryIntervalMs) / 1000.0
                    logger.debug("AX applyFrame failed for '\(title)' (attempt \(attempt + 1)/\(config.timing.retryCount)); retrying...")
                    DispatchQueue.main.asyncAfter(deadline: .now() + retryDelaySec) { [weak self] in
                        self?.processCreatedWindow(window, scheduledKey: scheduledKey, attempt: attempt + 1)
                    }
                } else {
                    inFlightWindows.remove(scheduledKey)
                    inFlightWindows.remove(identityKey)
                    handledWindows.insert(identityKey)
                    logger.warn("Attempted to resize '\(title)' -> \(formatRect(targetFrame)), but AX reported an error.")
                }
            }
        }
    }

    /// Re-verifies shortly after resizing in case Finder restores a folder's saved/default frame
    /// asynchronously (common with Desktop aliases and iCloud Drive folders).
    private func schedulePostResizeVerification(
        window: AXUIElement,
        identityKey: UInt64,
        targetFrame: CGRect,
        title: String
    ) {
        cancelVerificationWorkItems(for: identityKey)

        let delays: [TimeInterval] = [0.12, 0.28]
        var items: [DispatchWorkItem] = []

        for (index, delay) in delays.enumerated() {
            let isLast = (index == delays.count - 1)
            let workItem = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, !self.isStopped else { return }
                    defer {
                        if isLast {
                            self.verificationWorkItems.removeValue(forKey: identityKey)
                        }
                    }

                    guard self.config.enabled else { return }
                    guard NSEvent.pressedMouseButtons == 0 else {
                        // User is interacting with the mouse; never fight a manual drag or resize.
                        self.cancelVerificationWorkItems(for: identityKey)
                        return
                    }

                    guard let actualFrame = AXHelper.frame(of: window) else { return }
                    if AXHelper.boolAttribute(kAXMinimizedAttribute, of: window) == true
                        || AXHelper.boolAttribute("AXFullScreen", of: window) == true
                    {
                        return
                    }

                    if !AXHelper.framesApproximatelyEqual(actualFrame, targetFrame, tolerance: 4) {
                        self.logger.debug(
                            "Finder reset '\(title)' to \(self.formatRect(actualFrame)) after creation; re-applying \(self.formatRect(targetFrame))."
                        )
                        _ = AXHelper.applyFrame(targetFrame, to: window)
                    }
                }
            }
            items.append(workItem)
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: workItem)
        }

        verificationWorkItems[identityKey] = items
    }

    private func cancelVerificationWorkItems(for identityKey: UInt64) {
        guard let items = verificationWorkItems.removeValue(forKey: identityKey) else { return }
        for item in items {
            item.cancel()
        }
    }

    private func cancelAllVerificationWorkItems() {
        for items in verificationWorkItems.values {
            for item in items {
                item.cancel()
            }
        }
        verificationWorkItems.removeAll()
    }

    private func existingBrowserWindowFrames(excludingKey: UInt64) -> [CGRect] {
        guard let appElement = finderAppElement else { return [] }
        let windows = AXHelper.elementArrayAttribute(kAXWindowsAttribute, of: appElement)
        var frames: [CGRect] = []
        for win in windows {
            if AXHelper.windowIdentityKey(of: win) == excludingKey {
                continue
            }
            let snap = AXHelper.snapshot(of: win)
            if WindowClassifier.classify(snap, config: config.filtering).isBrowserWindow,
               let frame = snap.frame
            {
                frames.append(frame)
            }
        }
        return frames
    }

    private func formatRect(_ rect: CGRect) -> String {
        "(\(Int(rect.origin.x.rounded())), \(Int(rect.origin.y.rounded())), \(Int(rect.size.width.rounded()))x\(Int(rect.size.height.rounded())))"
    }
}
