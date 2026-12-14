import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import ResizeFinderCore

@_silgen_name("_AXUIElementGetWindow")
private func _AXUIElementGetWindow(_ element: AXUIElement, _ windowID: UnsafeMutablePointer<CGWindowID>) -> AXError

private func sharedAXObserverCallback(
    _ observer: AXObserver, _ element: AXUIElement, _ notification: CFString, _ refcon: UnsafeMutableRawPointer?
) {
    guard let refcon else { return }
    let handle = Unmanaged<AXObserverHandle>.fromOpaque(refcon).takeUnretainedValue()
    let name = notification as String
    nonisolated(unsafe) let axElement = element
    MainActor.assumeIsolated { handle.onEvent(name, axElement) }
}

@MainActor
final class AXObserverHandle {
    let pid: pid_t
    let appElement: AXUIElement
    private var observer: AXObserver?
    private var registered: [String] = []
    fileprivate let onEvent: @MainActor (String, AXUIElement) -> Void

    private init(pid: pid_t, appElement: AXUIElement, onEvent: @escaping @MainActor (String, AXUIElement) -> Void) {
        (self.pid, self.appElement, self.onEvent) = (pid, appElement, onEvent)
    }

    static func attach(
        pid: pid_t, required: [String] = [], optional: [String] = [], requireAny: Bool = false,
        onError: ((String, AXError) -> Void)? = nil, onEvent: @escaping @MainActor (String, AXUIElement) -> Void
    ) -> AXObserverHandle? {
        let appElement = AXUIElementCreateApplication(pid)
        let handle = AXObserverHandle(pid: pid, appElement: appElement, onEvent: onEvent)
        var created: AXObserver?
        let createErr = AXObserverCreate(pid, sharedAXObserverCallback, &created)
        guard createErr == .success, let observer = created else { onError?("AXObserverCreate", createErr); return nil }

        let refcon = Unmanaged.passUnretained(handle).toOpaque()
        for (name, isReq) in required.map({ ($0, true) }) + optional.map({ ($0, false) }) {
            let err = AXObserverAddNotification(observer, appElement, name as CFString, refcon)
            if err == .success || (!isReq && err == .notificationAlreadyRegistered) {
                handle.registered.append(name)
            } else {
                onError?(name, err)
                if isReq { handle.removeRegistered(from: observer); return nil }
            }
        }
        guard !requireAny || !handle.registered.isEmpty else { return nil }
        handle.observer = observer
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        return handle
    }

    func invalidate() {
        guard let observer else { return }
        removeRegistered(from: observer)
        CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        self.observer = nil
    }

    private func removeRegistered(from observer: AXObserver) {
        registered.forEach { AXObserverRemoveNotification(observer, appElement, $0 as CFString) }
        registered.removeAll()
    }
}

enum AXApplyResult {
    case verified(CGRect)
    case unverified(actual: CGRect?, axSucceeded: Bool)
}

enum CandidateOutcome {
    case ignored(title: String?, reason: String, transient: Bool, rememberIgnored: Bool)
    case matched(title: String, frame: CGRect?, isSheet: Bool, targetFrame: (ScreenDescriptor, CGRect) -> CGRect)
}

@MainActor
final class WindowResizePipeline {
    private struct VerificationState {
        let startedAt: CFAbsoluteTime
        var items: [DispatchWorkItem]
    }

    let kindLabel: String
    let dryRun: Bool
    let logger: Logger
    private var timingProvider: () -> TimingConfig = { .default }
    private var isRunning: () -> Bool = { false }
    private var isEnabled: () -> Bool = { false }
    private var pruneHandler: () -> Void = {}
    private var onResize: (ResizeEvent) -> Void = { _ in }

    var handled = Set<UInt64>(), ignored = Set<UInt64>(), inFlight = Set<UInt64>()
    private var verificationStates: [UInt64: VerificationState] = [:]
    private var dragMonitor: Any?
    private var pendingPruneWorkItem: DispatchWorkItem?

    init(kindLabel: String, dryRun: Bool, logger: Logger) {
        (self.kindLabel, self.dryRun, self.logger) = (kindLabel, dryRun, logger)
    }

    func configure(
        timing: @escaping () -> TimingConfig, isRunning: @escaping () -> Bool, isEnabled: @escaping () -> Bool,
        prune: @escaping () -> Void, onResize: @escaping (ResizeEvent) -> Void
    ) {
        (self.timingProvider, self.isRunning, self.isEnabled, self.pruneHandler, self.onResize) =
            (timing, isRunning, isEnabled, prune, onResize)
    }

    func reset() {
        pendingPruneWorkItem?.cancel(); pendingPruneWorkItem = nil
        verificationStates.values.flatMap(\.items).forEach { $0.cancel() }
        verificationStates.removeAll()
        removeDragMonitorIfIdle()
        handled.removeAll(); ignored.removeAll(); inFlight.removeAll()
    }

    func prune(keeping liveKeys: Set<UInt64>) {
        handled.formIntersection(liveKeys)
        ignored.formIntersection(liveKeys)
        let staleVerificationKeys = verificationStates.keys.filter { !liveKeys.contains($0) }
        for key in staleVerificationKeys {
            cancelVerification(for: key)
        }
    }

    func schedulePrune() {
        pendingPruneWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.pruneHandler() } }
        pendingPruneWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: item)
    }

    func handleDestroyed(_ element: AXUIElement) {
        let key = AXHelper.windowIdentityKey(of: element)
        handled.remove(key); ignored.remove(key); inFlight.remove(key)
        cancelVerification(for: key)
        schedulePrune()
    }

    func enqueue(_ element: AXUIElement, evaluate: @escaping @MainActor () -> CandidateOutcome) {
        var key = AXHelper.windowIdentityKey(of: element)
        if handled.contains(key) || ignored.contains(key) {
            pruneHandler()
            key = AXHelper.windowIdentityKey(of: element)
        }
        guard !handled.contains(key), !ignored.contains(key), !inFlight.contains(key) else { return }
        inFlight.insert(key)
        DispatchQueue.main.asyncAfter(deadline: .now() + Double(timingProvider().settleDelayMs) / 1000.0) { [weak self] in
            MainActor.assumeIsolated { self?.step(element: element, trackedKeys: [key], attempt: 0, evaluate: evaluate) }
        }
    }

    private func finish(_ trackedKeys: Set<UInt64>, identityKey: UInt64, handled markHandled: Bool = false, ignored markIgnored: Bool = false) {
        for key in trackedKeys { inFlight.remove(key) }
        inFlight.remove(identityKey)
        if markHandled { handled.insert(identityKey) }
        if markIgnored { ignored.insert(identityKey) }
    }

    private func step(element: AXUIElement, trackedKeys: Set<UInt64>, attempt: Int, evaluate: @escaping @MainActor () -> CandidateOutcome) {
        guard isRunning() else {
            for key in trackedKeys { inFlight.remove(key) }
            return
        }
        let identityKey = AXHelper.windowIdentityKey(of: element)
        var keys = trackedKeys
        if keys.insert(identityKey).inserted { inFlight.insert(identityKey) }

        if handled.contains(identityKey) || ignored.contains(identityKey) {
            finish(keys, identityKey: identityKey)
            return
        }
        guard isEnabled() else {
            finish(keys, identityKey: identityKey, handled: true)
            return
        }

        let timing = timingProvider()
        let effectiveRetries = WindowResizeRetryPolicy.effectiveRetryCount(configured: timing.retryCount)
        func retryLater() {
            let delayMs = WindowResizeRetryPolicy.retryDelayMs(attempt: attempt, baseIntervalMs: timing.retryIntervalMs)
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(delayMs) / 1000.0) { [weak self] in
                MainActor.assumeIsolated { self?.step(element: element, trackedKeys: keys, attempt: attempt + 1, evaluate: evaluate) }
            }
        }

        switch evaluate() {
        case .ignored(let title, let reason, let transient, let rememberIgnored):
            if transient && attempt < effectiveRetries {
                logger.debug("Retrying \(kindLabel)classification (attempt \(attempt + 1)/\(effectiveRetries)): \(reason)")
                retryLater()
            } else {
                finish(keys, identityKey: identityKey, ignored: rememberIgnored && !transient)
                logger.debug("Ignored \(kindLabel)'\(title ?? "")': \(reason)")
            }

        case .matched(let title, let currentFrame, let isSheet, let computeTarget):
            guard let currentFrame, WindowFramePlanner.isReadyFrame(currentFrame) else {
                if attempt < effectiveRetries {
                    logger.debug("Retrying \(kindLabel)'\(title)' until window frame is ready (attempt \(attempt + 1)/\(effectiveRetries), frame=\(currentFrame.map(AXHelper.formatRect) ?? "nil")).")
                    retryLater()
                } else {
                    finish(keys, identityKey: identityKey)
                }
                return
            }
            pruneHandler()
            guard !handled.contains(identityKey),
                  let screen = WindowFramePlanner.selectScreen(for: currentFrame, screens: AXHelper.currentScreenDescriptors())
            else {
                finish(keys, identityKey: identityKey)
                return
            }

            let targetFrame = computeTarget(screen, currentFrame)
            if dryRun {
                finish(keys, identityKey: identityKey, handled: true)
                logger.info("[DRY-RUN] Would resize \(kindLabel)'\(title)' from \(AXHelper.formatRect(currentFrame)) -> \(AXHelper.formatRect(targetFrame))")
                return
            }

            let result = isSheet ? AXHelper.applySize(targetFrame.size, to: element) : AXHelper.applyFrame(targetFrame, to: element)
            switch result {
            case .verified(let appliedFrame):
                finish(keys, identityKey: identityKey, handled: true)
                logger.info("Resized \(kindLabel)'\(title)' from \(AXHelper.formatRect(currentFrame)) -> \(AXHelper.formatRect(appliedFrame))")
                onResize(ResizeEvent(title: title, fromFrame: currentFrame, toFrame: appliedFrame, timestamp: Date()))
                scheduleVerification(
                    for: identityKey, element: element, title: title,
                    initialFrame: currentFrame, fallbackTarget: targetFrame, isSheet: isSheet, computeTarget: computeTarget
                )

            case .unverified(let actualFrame, let axSucceeded):
                if attempt < effectiveRetries {
                    logger.debug("AX apply mismatch/failed for \(kindLabel)'\(title)' (attempt \(attempt + 1)/\(effectiveRetries), axOK=\(axSucceeded), actual=\(actualFrame.map(AXHelper.formatRect) ?? "nil"), target=\(AXHelper.formatRect(targetFrame))); retrying...")
                    retryLater()
                } else {
                    let changed = actualFrame.map { !AXHelper.framesApproximatelyEqual($0, currentFrame, tolerance: 2) } ?? false
                    finish(keys, identityKey: identityKey, handled: changed)
                    if changed, let actualFrame {
                        logger.warn("Resized \(kindLabel)'\(title)' partially to \(AXHelper.formatRect(actualFrame)) (target \(AXHelper.formatRect(targetFrame))).")
                        onResize(ResizeEvent(title: title, fromFrame: currentFrame, toFrame: actualFrame, timestamp: Date()))
                        scheduleVerification(
                            for: identityKey, element: element, title: title,
                            initialFrame: currentFrame, fallbackTarget: targetFrame, isSheet: isSheet, computeTarget: computeTarget
                        )
                    } else {
                        logger.warn("Failed to resize \(kindLabel)'\(title)' -> \(AXHelper.formatRect(targetFrame)) (actual=\(actualFrame.map(AXHelper.formatRect) ?? "nil"), axOK=\(axSucceeded)).")
                    }
                }
            }
        }
    }

    private func scheduleVerification(
        for key: UInt64, element: AXUIElement, title: String, initialFrame: CGRect, fallbackTarget: CGRect,
        isSheet: Bool, computeTarget: @escaping (ScreenDescriptor, CGRect) -> CGRect
    ) {
        cancelVerification(for: key)
        let delays: [TimeInterval] = [0.12, 0.30, 0.60, 1.00]
        let startedAt = CFAbsoluteTimeGetCurrent()
        let items = delays.enumerated().map { idx, delay in
            let item = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    defer {
                        if idx == delays.count - 1 {
                            self.verificationStates.removeValue(forKey: key)
                            self.removeDragMonitorIfIdle()
                        }
                    }
                    if NSEvent.pressedMouseButtons != 0 {
                        if delay > 0.15 { self.cancelVerification(for: key) }
                        return
                    }
                    guard self.isRunning(), self.isEnabled(),
                          let actual = AXHelper.frame(of: element),
                          WindowFramePlanner.isReadyFrame(actual)
                    else { return }

                    let expectedTarget: CGRect
                    if let screen = WindowFramePlanner.selectScreen(for: actual, screens: AXHelper.currentScreenDescriptors()) {
                        expectedTarget = computeTarget(screen, isSheet ? actual : initialFrame)
                    } else {
                        expectedTarget = fallbackTarget
                    }

                    if isSheet {
                        if !AXHelper.sizesApproximatelyEqual(actual.size, expectedTarget.size, tolerance: 3) {
                            self.logger.debug("Re-applying sheet size to \(self.kindLabel)'\(title)' from \(AXHelper.formatRect(actual)) -> \(AXHelper.formatRect(expectedTarget)).")
                            _ = AXHelper.applySize(expectedTarget.size, to: element)
                        }
                    } else if AXHelper.boolAttribute(kAXMinimizedAttribute, of: element) != true,
                              AXHelper.boolAttribute("AXFullScreen", of: element) != true
                    {
                        let posSettable = AXHelper.isAttributeSettable(kAXPositionAttribute, of: element)
                        let matches = posSettable
                            ? AXHelper.framesApproximatelyEqual(actual, expectedTarget, tolerance: 3)
                            : AXHelper.sizesApproximatelyEqual(actual.size, expectedTarget.size, tolerance: 3)
                        if !matches {
                            self.logger.debug("Re-applying frame to \(self.kindLabel)'\(title)' after revert from \(AXHelper.formatRect(actual)) -> \(AXHelper.formatRect(expectedTarget)).")
                            _ = AXHelper.applyFrame(expectedTarget, to: element)
                        }
                    }
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
            return item
        }
        verificationStates[key] = VerificationState(startedAt: startedAt, items: items)
        installDragMonitorIfNeeded()
    }

    private func cancelVerification(for key: UInt64) {
        verificationStates.removeValue(forKey: key)?.items.forEach { $0.cancel() }
        removeDragMonitorIfIdle()
    }

    private func installDragMonitorIfNeeded() {
        guard dragMonitor == nil, !verificationStates.isEmpty else { return }
        dragMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDragged) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let now = CFAbsoluteTimeGetCurrent()
                let keysToCancel = self.verificationStates.compactMap { key, state in
                    (now - state.startedAt) >= 0.08 ? key : nil
                }
                for key in keysToCancel {
                    self.cancelVerification(for: key)
                }
            }
        }
    }

    private func removeDragMonitorIfIdle() {
        guard verificationStates.isEmpty, let monitor = dragMonitor else { return }
        NSEvent.removeMonitor(monitor)
        dragMonitor = nil
    }
}

enum AXHelper {
    @MainActor
    static func observeWorkspace(
        _ name: Notification.Name, center: NotificationCenter = NSWorkspace.shared.notificationCenter,
        _ handler: @escaping @MainActor (NSRunningApplication?) -> Void
    ) -> NSObjectProtocol {
        center.addObserver(forName: name, object: nil, queue: .main) { note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated { handler(app) }
        }
    }

    static func isTrusted(prompt: Bool = false) -> Bool {
        prompt ? AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary) : AXIsProcessTrusted()
    }

    static func windowIdentityKey(forWindowID windowID: CGWindowID) -> UInt64 { (1 << 63) | UInt64(windowID) }

    static func windowID(of element: AXUIElement) -> CGWindowID? {
        var id: CGWindowID = 0
        return (_AXUIElementGetWindow(element, &id) == .success && id != 0) ? id : nil
    }

    static func windowIdentityKey(of element: AXUIElement) -> UInt64 {
        if let id = windowID(of: element) { return windowIdentityKey(forWindowID: id) }
        return UInt64(CFHash(element))
    }

    static func isWindowOnScreen(_ windowID: CGWindowID) -> Bool {
        guard let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], windowID) as? [[String: Any]],
              let info = list.first else { return false }
        return (info[kCGWindowIsOnscreen as String] as? Bool) ?? ((info[kCGWindowIsOnscreen as String] as? Int) == 1)
    }

    static func windowIDs(forPID pid: pid_t, onScreenOnly: Bool = false, normalLayerOnly: Bool = false) -> Set<CGWindowID> {
        let opts: CGWindowListOption = onScreenOnly ? [.optionOnScreenOnly, .excludeDesktopElements] : [.excludeDesktopElements]
        guard let list = CGWindowListCopyWindowInfo(opts, kCGNullWindowID) as? [[String: Any]] else { return [] }
        return Set(list.compactMap { info in
            guard (info[kCGWindowOwnerPID as String] as? pid_t) == pid,
                  let num = info[kCGWindowNumber as String] as? UInt32, num != 0 else { return nil }
            if normalLayerOnly, let layer = info[kCGWindowLayer as String] as? Int, layer != 0 { return nil }
            return CGWindowID(num)
        })
    }

    private static func rawAttribute(_ attr: String, of element: AXUIElement) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, attr as CFString, &value) == .success ? value : nil
    }

    private static func axValue<T>(_ attr: String, type: AXValueType, initial: T, of element: AXUIElement) -> T? {
        guard let raw = rawAttribute(attr, of: element), CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
        let typed = raw as! AXValue
        guard AXValueGetType(typed) == type else { return nil }
        var result = initial
        return withUnsafeMutablePointer(to: &result) { AXValueGetValue(typed, type, UnsafeMutableRawPointer($0)) } ? result : nil
    }

    private static func setAXValue<T>(_ attr: String, type: AXValueType, value: T, of element: AXUIElement) -> AXError {
        var mutable = value
        guard let axVal = withUnsafePointer(to: &mutable, { AXValueCreate(type, UnsafeRawPointer($0)) }) else { return .failure }
        return AXUIElementSetAttributeValue(element, attr as CFString, axVal)
    }

    static func stringAttribute(_ attr: String, of element: AXUIElement) -> String? { rawAttribute(attr, of: element) as? String }
    static func boolAttribute(_ attr: String, of element: AXUIElement) -> Bool? {
        guard let v = rawAttribute(attr, of: element) else { return nil }
        return (v as? Bool) ?? (v as? NSNumber)?.boolValue
    }
    static func elementAttribute(_ attr: String, of element: AXUIElement) -> AXUIElement? {
        guard let raw = rawAttribute(attr, of: element), CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
        return (raw as! AXUIElement)
    }
    static func elementArrayAttribute(_ attr: String, of element: AXUIElement) -> [AXUIElement] {
        (rawAttribute(attr, of: element) as? [AXUIElement]) ?? []
    }
    static func isAttributeSettable(_ attr: String, of element: AXUIElement) -> Bool {
        var settable = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(element, attr as CFString, &settable) == .success && settable.boolValue
    }

    static func frame(of window: AXUIElement) -> CGRect? {
        guard let origin = axValue(kAXPositionAttribute, type: .cgPoint, initial: CGPoint.zero, of: window),
              let size = axValue(kAXSizeAttribute, type: .cgSize, initial: CGSize.zero, of: window) else { return nil }
        return CGRect(origin: origin, size: size)
    }

    static func resolveFocusChangedWindow(element: AXUIElement, notification: String, appElement: AXUIElement, allowSheet: Bool = false) -> AXUIElement? {
        let role = stringAttribute(kAXRoleAttribute, of: element)
        if role == kAXWindowRole || (allowSheet && role == kAXSheetRole) { return element }
        if let resolved = elementAttribute(notification == kAXFocusedWindowChangedNotification ? kAXFocusedWindowAttribute : kAXMainWindowAttribute, of: appElement) {
            return resolved
        }
        if (role == nil || role == "AXUnknown") && !CFEqual(element, appElement) {
            return element
        }
        return nil
    }

    static func applyFrame(_ target: CGRect, to window: AXUIElement) -> AXApplyResult {
        guard isAttributeSettable(kAXPositionAttribute, of: window) else {
            return applySize(target.size, to: window)
        }
        let initial = frame(of: window)
        if let initial, framesApproximatelyEqual(initial, target, tolerance: 2) {
            return .verified(initial)
        }

        let shrinking = initial.map { target.width < $0.width || target.height < $0.height } ?? false
        var sizeOK = false
        var posOK = false

        if shrinking {
            sizeOK = (setAXValue(kAXSizeAttribute, type: .cgSize, value: target.size, of: window) == .success)
            posOK = (setAXValue(kAXPositionAttribute, type: .cgPoint, value: target.origin, of: window) == .success)
            if let mid = frame(of: window), !sizesApproximatelyEqual(mid.size, target.size, tolerance: 2) {
                sizeOK = (setAXValue(kAXSizeAttribute, type: .cgSize, value: target.size, of: window) == .success) || sizeOK
            }
            posOK = (setAXValue(kAXPositionAttribute, type: .cgPoint, value: target.origin, of: window) == .success) || posOK
        } else {
            let p1 = setAXValue(kAXPositionAttribute, type: .cgPoint, value: target.origin, of: window)
            let s1 = setAXValue(kAXSizeAttribute, type: .cgSize, value: target.size, of: window)
            let p2 = setAXValue(kAXPositionAttribute, type: .cgPoint, value: target.origin, of: window)
            sizeOK = (s1 == .success)
            posOK = (p1 == .success || p2 == .success)
        }

        var actual = frame(of: window)
        if let current = actual, !framesApproximatelyEqual(current, target, tolerance: 2) {
            posOK = (setAXValue(kAXPositionAttribute, type: .cgPoint, value: target.origin, of: window) == .success) || posOK
            sizeOK = (setAXValue(kAXSizeAttribute, type: .cgSize, value: target.size, of: window) == .success) || sizeOK
            posOK = (setAXValue(kAXPositionAttribute, type: .cgPoint, value: target.origin, of: window) == .success) || posOK
            actual = frame(of: window)
        }

        if let actual, framesApproximatelyEqual(actual, target, tolerance: 3) {
            return .verified(actual)
        }
        return .unverified(actual: actual, axSucceeded: sizeOK && posOK)
    }

    static func applySize(_ targetSize: CGSize, to element: AXUIElement) -> AXApplyResult {
        func currentSize() -> CGSize? { axValue(kAXSizeAttribute, type: .cgSize, initial: CGSize.zero, of: element) }
        if let current = currentSize(), sizesApproximatelyEqual(current, targetSize, tolerance: 2) {
            return .verified(frame(of: element) ?? CGRect(origin: .zero, size: current))
        }
        var ok = (setAXValue(kAXSizeAttribute, type: .cgSize, value: targetSize, of: element) == .success)
        if let actual = currentSize(), !sizesApproximatelyEqual(actual, targetSize, tolerance: 2) {
            ok = (setAXValue(kAXSizeAttribute, type: .cgSize, value: targetSize, of: element) == .success) || ok
        }
        if let actual = currentSize(), sizesApproximatelyEqual(actual, targetSize, tolerance: 3) {
            return .verified(frame(of: element) ?? CGRect(origin: .zero, size: actual))
        }
        return .unverified(actual: frame(of: element), axSucceeded: ok)
    }

    private static func commonAttrs(of element: AXUIElement) -> (role: String?, subrole: String?, id: String?, title: String?, min: Bool, full: Bool, settable: Bool, frame: CGRect?) {
        (stringAttribute(kAXRoleAttribute, of: element), stringAttribute(kAXSubroleAttribute, of: element),
         stringAttribute(kAXIdentifierAttribute, of: element), stringAttribute(kAXTitleAttribute, of: element),
         boolAttribute(kAXMinimizedAttribute, of: element) ?? false, boolAttribute("AXFullScreen", of: element) ?? false,
         isAttributeSettable(kAXSizeAttribute, of: element), frame(of: element))
    }

    static func snapshot(of window: AXUIElement) -> WindowSnapshot {
        let a = commonAttrs(of: window)
        var hasSplit = false, hasToolbar = false
        for child in elementArrayAttribute(kAXChildrenAttribute, of: window).prefix(32) {
            let role = stringAttribute(kAXRoleAttribute, of: child)
            if role == kAXSplitGroupRole { hasSplit = true }
            else if role == kAXToolbarRole { hasToolbar = true }
            else if !hasSplit && (role == kAXGroupRole || role == kAXTabGroupRole) {
                hasSplit = containsSplitGroup(in: child, remainingDepth: 4)
            }
            if hasSplit && hasToolbar { break }
        }
        return WindowSnapshot(role: a.role, subrole: a.subrole, identifier: a.id, title: a.title, isMinimized: a.min, isFullScreen: a.full, isSizeSettable: a.settable, hasSplitGroup: hasSplit, hasToolbar: hasToolbar, frame: a.frame)
    }

    static func fileDialogSnapshot(of element: AXUIElement, isFromPanelService: Bool) -> FileDialogSnapshot {
        let a = commonAttrs(of: element)
        let selfMatchedID = FileDialogClassifier.matchesPanelIdentifier(a.id)
        let isOrdinary = a.role == kAXWindowRole && a.subrole == kAXStandardWindowSubrole && !isFromPanelService && !selfMatchedID
        var hasID = selfMatchedID, hasSplit = false, hasBrowser = false, hasActionBtn = false
        let maxDepth = isOrdinary ? 2 : 6, maxVisited = isOrdinary ? 20 : 128
        var queue = elementArrayAttribute(kAXChildrenAttribute, of: element).prefix(isOrdinary ? 12 : 24).map { ($0, 1) }
        var cursor = 0

        while cursor < queue.count && cursor < maxVisited {
            let (node, depth) = queue[cursor]; cursor += 1
            let nodeRole = stringAttribute(kAXRoleAttribute, of: node)
            if !hasID, FileDialogClassifier.matchesPanelIdentifier(stringAttribute(kAXIdentifierAttribute, of: node)) { hasID = true }
            if nodeRole == kAXSplitGroupRole { hasSplit = true }
            else if nodeRole == kAXOutlineRole || nodeRole == kAXBrowserRole { hasBrowser = true }
            else if !hasActionBtn && nodeRole == kAXButtonRole,
                    let title = stringAttribute(kAXTitleAttribute, of: node)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                    FileDialogClassifier.fileActionButtonTitles.contains(title) { hasActionBtn = true }
            if hasID && hasSplit && hasBrowser { break }
            if depth < maxDepth, nodeRole == nil || [kAXGroupRole, kAXSplitGroupRole, kAXScrollAreaRole, kAXSheetRole, kAXTabGroupRole, kAXLayoutAreaRole, "AXGeneric"].contains(nodeRole!) {
                queue.append(contentsOf: elementArrayAttribute(kAXChildrenAttribute, of: node).prefix(20).map { ($0, depth + 1) })
            }
        }
        return FileDialogSnapshot(role: a.role, subrole: a.subrole, identifier: a.id, title: a.title, isMinimized: a.min, isFullScreen: a.full, isSizeSettable: a.settable, isFromPanelService: isFromPanelService, hasFileDialogIdentifier: hasID, hasSplitGroup: hasSplit, hasFileBrowserView: hasBrowser, hasFileActionButton: hasActionBtn, frame: a.frame)
    }

    @MainActor
    static func currentScreenDescriptors() -> [ScreenDescriptor] {
        let screens = NSScreen.screens
        guard let h = (screens.first { $0.frame.origin == .zero } ?? screens.first)?.frame.height else { return [] }
        return screens.map { ScreenDescriptor(frame: CoordinateConverter.appKitToQuartz(rect: $0.frame, primaryScreenHeight: h), visibleFrame: CoordinateConverter.appKitToQuartz(rect: $0.visibleFrame, primaryScreenHeight: h)) }
    }

    static func framesApproximatelyEqual(_ lhs: CGRect, _ rhs: CGRect, tolerance: CGFloat = 1.0) -> Bool {
        abs(lhs.origin.x - rhs.origin.x) <= tolerance && abs(lhs.origin.y - rhs.origin.y) <= tolerance && sizesApproximatelyEqual(lhs.size, rhs.size, tolerance: tolerance)
    }

    static func sizesApproximatelyEqual(_ lhs: CGSize, _ rhs: CGSize, tolerance: CGFloat = 1.0) -> Bool {
        abs(lhs.width - rhs.width) <= tolerance && abs(lhs.height - rhs.height) <= tolerance
    }

    static func formatRect(_ rect: CGRect) -> String {
        "(\(Int(rect.origin.x.rounded())), \(Int(rect.origin.y.rounded())), \(Int(rect.width.rounded()))x\(Int(rect.height.rounded())))"
    }

    private static func containsSplitGroup(in container: AXUIElement, remainingDepth: Int) -> Bool {
        guard remainingDepth > 0 else { return false }
        return elementArrayAttribute(kAXChildrenAttribute, of: container).prefix(20).contains { child in
            let role = stringAttribute(kAXRoleAttribute, of: child)
            return role == kAXSplitGroupRole || (remainingDepth > 1 && (role == kAXGroupRole || role == kAXTabGroupRole) && containsSplitGroup(in: child, remainingDepth: remainingDepth - 1))
        }
    }
}
