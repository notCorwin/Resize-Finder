import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import ResizeFinderCore

private let finderBundleID = "com.apple.finder"
private let panelServiceBundleID = "com.apple.appkit.xpc.openAndSavePanelService"

private func fileDialogAXCallback(
    _ observer: AXObserver,
    _ element: AXUIElement,
    _ notification: CFString,
    _ refcon: UnsafeMutableRawPointer?
) {
    guard let refcon else { return }
    let monitor = Unmanaged<FileDialogMonitor>.fromOpaque(refcon).takeUnretainedValue()
    let notificationName = notification as String
    nonisolated(unsafe) let axElement = element
    nonisolated(unsafe) let axObserver = observer
    MainActor.assumeIsolated {
        monitor.handleAXNotification(notificationName, element: axElement, observer: axObserver)
    }
}

/// Monitors temporary macOS Open/Save file dialogs (`NSOpenPanel` / `NSSavePanel`),
/// supporting both standalone windows and attached `AXSheet` panels across regular apps
/// and sandboxed `com.apple.appkit.xpc.openAndSavePanelService` XPC processes.
@MainActor
final class FileDialogMonitor {
    private struct ObservedTarget {
        let pid: pid_t
        let bundleIdentifier: String?
        let appElement: AXUIElement
        let observer: AXObserver
        let isPanelService: Bool
    }

    private var config: AppConfig
    private let dryRun: Bool
    private let logger: Logger

    var onResizeEvent: ((ResizeEvent) -> Void)?

    private var activeAppTarget: ObservedTarget?
    private var panelServiceTargets: [pid_t: ObservedTarget] = [:]

    private var handledPanels = Set<UInt64>()
    private var inFlightPanels = Set<UInt64>()
    private var verificationWorkItems: [UInt64: [DispatchWorkItem]] = [:]
    private var pendingPruneWorkItem: DispatchWorkItem?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var isStarted = false
    private var isStopped = false

    init(config: AppConfig, dryRun: Bool, logger: Logger) {
        self.config = config
        self.dryRun = dryRun
        self.logger = logger
    }

    private var isEffectivelyEnabled: Bool {
        config.enabled && config.fileDialogs.enabled
    }

    func updateConfig(_ newConfig: AppConfig) {
        let wasEnabled = isEffectivelyEnabled
        self.config = newConfig
        let nowEnabled = isEffectivelyEnabled

        guard isStarted, !isStopped else { return }

        if !wasEnabled && nowEnabled {
            refreshObserversIfTrusted()
        } else if wasEnabled && !nowEnabled {
            detachAllObservers()
        }
    }

    func start() {
        guard !isStarted, !isStopped else { return }
        isStarted = true
        registerWorkspaceObservers()
        if isEffectivelyEnabled {
            refreshObserversIfTrusted()
        }
    }

    func stop() {
        guard !isStopped else { return }
        isStopped = true
        pendingPruneWorkItem?.cancel()
        pendingPruneWorkItem = nil
        cancelAllVerificationWorkItems()
        detachAllObservers()

        let wsCenter = NSWorkspace.shared.notificationCenter
        for token in workspaceObservers {
            wsCenter.removeObserver(token)
        }
        workspaceObservers.removeAll()
    }

    /// Called by `FinderWindowMonitor` once Accessibility trust is granted or after wake.
    func refreshObserversIfTrusted() {
        guard isStarted, !isStopped, isEffectivelyEnabled else { return }
        guard AXHelper.isTrusted(prompt: false) else { return }

        attachToFrontmostAppIfEligible()
        attachToAllRunningPanelServices()
    }

    private func registerWorkspaceObservers() {
        let wsCenter = NSWorkspace.shared.notificationCenter

        let activateToken = wsCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else {
                return
            }
            let pid = app.processIdentifier
            let bundleID = app.bundleIdentifier
            MainActor.assumeIsolated {
                self?.handleApplicationActivated(pid: pid, bundleIdentifier: bundleID)
            }
        }

        let launchToken = wsCenter.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard
                let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                app.bundleIdentifier == panelServiceBundleID
            else { return }
            let pid = app.processIdentifier
            MainActor.assumeIsolated {
                self?.handlePanelServiceLaunched(pid: pid)
            }
        }

        let terminateToken = wsCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else {
                return
            }
            let pid = app.processIdentifier
            MainActor.assumeIsolated {
                self?.handleApplicationTerminated(pid: pid)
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

        workspaceObservers = [activateToken, launchToken, terminateToken, wakeToken]
    }

    private func handleApplicationActivated(pid: pid_t, bundleIdentifier: String?) {
        guard isStarted, !isStopped, isEffectivelyEnabled else { return }
        guard AXHelper.isTrusted(prompt: false) else { return }

        schedulePruneClosedPanels()
        attachToAllRunningPanelServices()

        guard isEligibleHostApp(pid: pid, bundleIdentifier: bundleIdentifier) else {
            detachActiveAppObserver()
            return
        }

        if activeAppTarget?.pid == pid {
            scanCurrentSheetsAndFocusedPanel(in: activeAppTarget!)
            return
        }

        detachActiveAppObserver()
        if let target = createObservedTarget(pid: pid, bundleIdentifier: bundleIdentifier, isPanelService: false) {
            activeAppTarget = target
            scanCurrentSheetsAndFocusedPanel(in: target)
        }
    }

    private func handlePanelServiceLaunched(pid: pid_t) {
        guard isStarted, !isStopped, isEffectivelyEnabled else { return }
        guard AXHelper.isTrusted(prompt: false) else { return }
        guard panelServiceTargets[pid] == nil else { return }

        if let target = createObservedTarget(pid: pid, bundleIdentifier: panelServiceBundleID, isPanelService: true) {
            panelServiceTargets[pid] = target
            logger.debug("Attached FileDialogMonitor to openAndSavePanelService (pid=\(pid)).")
        }
    }

    private func handleApplicationTerminated(pid: pid_t) {
        if activeAppTarget?.pid == pid {
            detachActiveAppObserver()
        }
        if let serviceTarget = panelServiceTargets.removeValue(forKey: pid) {
            teardownTarget(serviceTarget)
        }
    }

    private func handleSystemDidWake() {
        guard isStarted, !isStopped, isEffectivelyEnabled else { return }
        detachAllObservers()
        refreshObserversIfTrusted()
    }

    private func attachToFrontmostAppIfEligible() {
        guard let frontmost = NSWorkspace.shared.frontmostApplication else { return }
        let pid = frontmost.processIdentifier
        let bundleID = frontmost.bundleIdentifier

        guard isEligibleHostApp(pid: pid, bundleIdentifier: bundleID) else {
            detachActiveAppObserver()
            return
        }

        if activeAppTarget?.pid == pid {
            return
        }

        detachActiveAppObserver()
        if let target = createObservedTarget(pid: pid, bundleIdentifier: bundleID, isPanelService: false) {
            activeAppTarget = target
        }
    }

    private func attachToAllRunningPanelServices() {
        let services = NSRunningApplication.runningApplications(withBundleIdentifier: panelServiceBundleID)
        let livePIDs = Set(services.map(\.processIdentifier))

        for (pid, target) in panelServiceTargets where !livePIDs.contains(pid) {
            teardownTarget(target)
            panelServiceTargets.removeValue(forKey: pid)
        }

        for app in services {
            let pid = app.processIdentifier
            if panelServiceTargets[pid] == nil {
                if let target = createObservedTarget(pid: pid, bundleIdentifier: panelServiceBundleID, isPanelService: true) {
                    panelServiceTargets[pid] = target
                }
            }
        }
    }

    private func isEligibleHostApp(pid: pid_t, bundleIdentifier: String?) -> Bool {
        if pid == ProcessInfo.processInfo.processIdentifier {
            return false
        }
        if bundleIdentifier == finderBundleID || bundleIdentifier == panelServiceBundleID {
            return false
        }
        if let selfBundle = Bundle.main.bundleIdentifier, bundleIdentifier == selfBundle {
            return false
        }
        return true
    }

    private func createObservedTarget(
        pid: pid_t,
        bundleIdentifier: String?,
        isPanelService: Bool
    ) -> ObservedTarget? {
        var newObserver: AXObserver?
        let createErr = AXObserverCreate(pid, fileDialogAXCallback, &newObserver)
        guard createErr == .success, let observer = newObserver else {
            return nil
        }

        let appElement = AXUIElementCreateApplication(pid)
        let refcon = Unmanaged.passUnretained(self).toOpaque()

        let notifications: [String] = [
            kAXSheetCreatedNotification,
            kAXWindowCreatedNotification,
            kAXFocusedWindowChangedNotification,
            kAXMainWindowChangedNotification,
            kAXUIElementDestroyedNotification,
        ]

        var registeredAny = false
        for name in notifications {
            let err = AXObserverAddNotification(observer, appElement, name as CFString, refcon)
            if err == .success || err == .notificationAlreadyRegistered {
                registeredAny = true
            }
        }

        guard registeredAny else {
            return nil
        }

        let runLoopSource = AXObserverGetRunLoopSource(observer)
        CFRunLoopAddSource(CFRunLoopGetMain(), runLoopSource, .commonModes)

        return ObservedTarget(
            pid: pid,
            bundleIdentifier: bundleIdentifier,
            appElement: appElement,
            observer: observer,
            isPanelService: isPanelService
        )
    }

    private func teardownTarget(_ target: ObservedTarget) {
        let notifications: [String] = [
            kAXSheetCreatedNotification,
            kAXWindowCreatedNotification,
            kAXFocusedWindowChangedNotification,
            kAXMainWindowChangedNotification,
            kAXUIElementDestroyedNotification,
        ]
        for name in notifications {
            AXObserverRemoveNotification(target.observer, target.appElement, name as CFString)
        }
        let runLoopSource = AXObserverGetRunLoopSource(target.observer)
        CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
    }

    private func detachActiveAppObserver() {
        if let target = activeAppTarget {
            teardownTarget(target)
            activeAppTarget = nil
        }
    }

    private func detachAllObservers() {
        detachActiveAppObserver()
        for target in panelServiceTargets.values {
            teardownTarget(target)
        }
        panelServiceTargets.removeAll()
        handledPanels.removeAll()
        inFlightPanels.removeAll()
        cancelAllVerificationWorkItems()
    }

    private func target(for observer: AXObserver) -> ObservedTarget? {
        if let active = activeAppTarget, CFEqual(active.observer, observer) {
            return active
        }
        for service in panelServiceTargets.values where CFEqual(service.observer, observer) {
            return service
        }
        return nil
    }

    func handleAXNotification(_ notification: String, element: AXUIElement, observer: AXObserver) {
        guard isStarted, !isStopped, isEffectivelyEnabled else { return }

        if notification == kAXUIElementDestroyedNotification {
            let key = AXHelper.windowIdentityKey(of: element)
            handledPanels.remove(key)
            inFlightPanels.remove(key)
            cancelVerificationWorkItems(for: key)
            schedulePruneClosedPanels()
            return
        }

        guard let observed = target(for: observer) else { return }

        if notification == kAXSheetCreatedNotification || notification == kAXWindowCreatedNotification {
            enqueueCandidate(element, isFromPanelService: observed.isPanelService)
            return
        }

        if notification == kAXFocusedWindowChangedNotification || notification == kAXMainWindowChangedNotification {
            let candidate: AXUIElement
            let role = AXHelper.stringAttribute(kAXRoleAttribute, of: element)
            if role == kAXWindowRole || role == kAXSheetRole {
                candidate = element
            } else if let resolved = AXHelper.elementAttribute(
                notification == kAXFocusedWindowChangedNotification
                    ? kAXFocusedWindowAttribute
                    : kAXMainWindowAttribute,
                of: observed.appElement
            ) {
                candidate = resolved
            } else {
                return
            }

            enqueueCandidate(candidate, isFromPanelService: observed.isPanelService)

            // Also inspect any sheets attached to the newly focused window.
            let sheets = AXHelper.elementArrayAttribute("AXSheets", of: candidate)
            for sheet in sheets {
                enqueueCandidate(sheet, isFromPanelService: observed.isPanelService)
            }
        }
    }

    private func scanCurrentSheetsAndFocusedPanel(in target: ObservedTarget) {
        if let focused = AXHelper.elementAttribute(kAXFocusedWindowAttribute, of: target.appElement) {
            enqueueCandidate(focused, isFromPanelService: target.isPanelService)
            for sheet in AXHelper.elementArrayAttribute("AXSheets", of: focused) {
                enqueueCandidate(sheet, isFromPanelService: target.isPanelService)
            }
        }
    }

    private func enqueueCandidate(_ element: AXUIElement, isFromPanelService: Bool) {
        let key = AXHelper.windowIdentityKey(of: element)
        if handledPanels.contains(key) || inFlightPanels.contains(key) {
            return
        }
        inFlightPanels.insert(key)

        let delaySec = Double(config.timing.settleDelayMs) / 1000.0
        DispatchQueue.main.asyncAfter(deadline: .now() + delaySec) { [weak self] in
            self?.processCandidate(
                element,
                isFromPanelService: isFromPanelService,
                scheduledKey: key,
                attempt: 0
            )
        }
    }

    private func processCandidate(
        _ element: AXUIElement,
        isFromPanelService: Bool,
        scheduledKey: UInt64,
        attempt: Int
    ) {
        guard isStarted, !isStopped, isEffectivelyEnabled else {
            inFlightPanels.remove(scheduledKey)
            return
        }

        let identityKey = AXHelper.windowIdentityKey(of: element)
        if handledPanels.contains(identityKey) {
            inFlightPanels.remove(scheduledKey)
            inFlightPanels.remove(identityKey)
            return
        }

        let snapshot = AXHelper.fileDialogSnapshot(of: element, isFromPanelService: isFromPanelService)
        let classification = FileDialogClassifier.classify(snapshot)

        switch classification {
        case .ignored(let reason):
            let transient = FileDialogClassifier.isTransientlyUnready(snapshot, classification: classification)
            if transient && attempt < config.timing.retryCount {
                let retryDelaySec = Double(config.timing.retryIntervalMs) / 1000.0
                DispatchQueue.main.asyncAfter(deadline: .now() + retryDelaySec) { [weak self] in
                    self?.processCandidate(
                        element,
                        isFromPanelService: isFromPanelService,
                        scheduledKey: scheduledKey,
                        attempt: attempt + 1
                    )
                }
            } else {
                inFlightPanels.remove(scheduledKey)
                inFlightPanels.remove(identityKey)
                logger.debug("Ignored non-file-dialog '\(snapshot.title ?? "")': \(reason)")
            }
            return

        case .fileDialog(let isSheet):
            guard let currentFrame = snapshot.frame else {
                if attempt < config.timing.retryCount {
                    let retryDelaySec = Double(config.timing.retryIntervalMs) / 1000.0
                    DispatchQueue.main.asyncAfter(deadline: .now() + retryDelaySec) { [weak self] in
                        self?.processCandidate(
                            element,
                            isFromPanelService: isFromPanelService,
                            scheduledKey: scheduledKey,
                            attempt: attempt + 1
                        )
                    }
                } else {
                    inFlightPanels.remove(scheduledKey)
                    inFlightPanels.remove(identityKey)
                }
                return
            }

            pruneClosedPanels()
            if handledPanels.contains(identityKey) {
                inFlightPanels.remove(scheduledKey)
                inFlightPanels.remove(identityKey)
                return
            }

            let screens = AXHelper.currentScreenDescriptors()
            guard let targetScreen = WindowFramePlanner.selectScreen(for: currentFrame, screens: screens) else {
                inFlightPanels.remove(scheduledKey)
                inFlightPanels.remove(identityKey)
                return
            }

            let targetFrame = WindowFramePlanner.targetFrameForFileDialog(
                for: currentFrame,
                isSheet: isSheet,
                on: targetScreen,
                config: config
            )

            let displayTitle: String = {
                if let t = snapshot.title?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty {
                    return t
                }
                return isSheet ? "文件选择表单" : "文件选择窗口"
            }()

            if dryRun {
                inFlightPanels.remove(scheduledKey)
                inFlightPanels.remove(identityKey)
                handledPanels.insert(identityKey)
                logger.info(
                    "[DRY-RUN] Would resize file dialog '\(displayTitle)' (sheet=\(isSheet)) from \(formatRect(currentFrame)) -> \(formatRect(targetFrame))"
                )
                return
            }

            let ok = isSheet
                ? AXHelper.applySize(targetFrame.size, to: element)
                : AXHelper.applyFrame(targetFrame, to: element)

            if ok {
                inFlightPanels.remove(scheduledKey)
                inFlightPanels.remove(identityKey)
                handledPanels.insert(identityKey)
                logger.info(
                    "Resized file dialog '\(displayTitle)' (sheet=\(isSheet)) from \(formatRect(currentFrame)) -> \(formatRect(targetFrame))"
                )
                onResizeEvent?(
                    ResizeEvent(
                        title: displayTitle,
                        fromFrame: currentFrame,
                        toFrame: targetFrame,
                        timestamp: Date()
                    )
                )
                schedulePostResizeVerification(
                    element: element,
                    identityKey: identityKey,
                    isSheet: isSheet,
                    targetFrame: targetFrame,
                    title: displayTitle
                )
            } else if attempt < config.timing.retryCount {
                let retryDelaySec = Double(config.timing.retryIntervalMs) / 1000.0
                DispatchQueue.main.asyncAfter(deadline: .now() + retryDelaySec) { [weak self] in
                    self?.processCandidate(
                        element,
                        isFromPanelService: isFromPanelService,
                        scheduledKey: scheduledKey,
                        attempt: attempt + 1
                    )
                }
            } else {
                inFlightPanels.remove(scheduledKey)
                inFlightPanels.remove(identityKey)
                handledPanels.insert(identityKey)
                logger.warn("Attempted to resize file dialog '\(displayTitle)' -> \(formatRect(targetFrame)), but AX reported an error.")
            }
        }
    }

    private func schedulePostResizeVerification(
        element: AXUIElement,
        identityKey: UInt64,
        isSheet: Bool,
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

                    guard self.isEffectivelyEnabled else { return }
                    guard NSEvent.pressedMouseButtons == 0 else {
                        self.cancelVerificationWorkItems(for: identityKey)
                        return
                    }

                    guard let actualFrame = AXHelper.frame(of: element) else { return }
                    if isSheet {
                        if !AXHelper.sizesApproximatelyEqual(actualFrame.size, targetFrame.size, tolerance: 4) {
                            self.logger.debug(
                                "File sheet '\(title)' reverted to \(self.formatRect(actualFrame)); re-applying size \(Int(targetFrame.width))x\(Int(targetFrame.height))."
                            )
                            _ = AXHelper.applySize(targetFrame.size, to: element)
                        }
                    } else if !AXHelper.framesApproximatelyEqual(actualFrame, targetFrame, tolerance: 4) {
                        self.logger.debug(
                            "File dialog '\(title)' reverted to \(self.formatRect(actualFrame)); re-applying \(self.formatRect(targetFrame))."
                        )
                        _ = AXHelper.applyFrame(targetFrame, to: element)
                    }
                }
            }
            items.append(workItem)
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: workItem)
        }

        verificationWorkItems[identityKey] = items
    }

    private func pruneClosedPanels() {
        var visibleKeys = Set<UInt64>()

        var observedTargets: [ObservedTarget] = Array(panelServiceTargets.values)
        if let active = activeAppTarget {
            observedTargets.append(active)
        }

        for target in observedTargets {
            for cgID in AXHelper.onScreenWindowIDs(forPID: target.pid) {
                visibleKeys.insert(AXHelper.windowIdentityKey(forWindowID: cgID))
            }
            for window in AXHelper.elementArrayAttribute(kAXWindowsAttribute, of: target.appElement) {
                visibleKeys.insert(AXHelper.windowIdentityKey(of: window))
                for sheet in AXHelper.elementArrayAttribute("AXSheets", of: window) {
                    visibleKeys.insert(AXHelper.windowIdentityKey(of: sheet))
                }
            }
        }

        handledPanels.formIntersection(visibleKeys)
    }

    private func schedulePruneClosedPanels() {
        pendingPruneWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                self?.pruneClosedPanels()
            }
        }
        pendingPruneWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: workItem)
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

    private func formatRect(_ rect: CGRect) -> String {
        "(\(Int(rect.origin.x.rounded())), \(Int(rect.origin.y.rounded())), \(Int(rect.size.width.rounded()))x\(Int(rect.size.height.rounded())))"
    }
}
