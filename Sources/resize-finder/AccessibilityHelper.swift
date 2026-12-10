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

enum CandidateOutcome {
    case ignored(title: String?, reason: String, transient: Bool, rememberIgnored: Bool)
    case matched(title: String, frame: CGRect?, isSheet: Bool, targetFrame: (ScreenDescriptor, CGRect) -> CGRect)
}

@MainActor
final class WindowResizePipeline {
    let kindLabel: String
    let dryRun: Bool
    let logger: Logger
    private var timingProvider: () -> TimingConfig = { .default }
    private var isRunning: () -> Bool = { false }
    private var isEnabled: () -> Bool = { false }
    private var pruneHandler: () -> Void = {}
    private var onResize: (ResizeEvent) -> Void = { _ in }

    var handled = Set<UInt64>(), ignored = Set<UInt64>(), inFlight = Set<UInt64>()
    private var verificationItems: [UInt64: [DispatchWorkItem]] = [:]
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
        verificationItems.values.flatMap { $0 }.forEach { $0.cancel() }
        verificationItems.removeAll()
        handled.removeAll(); ignored.removeAll(); inFlight.removeAll()
    }

    func prune(keeping liveKeys: Set<UInt64>) {
        handled.formIntersection(liveKeys)
        ignored.formIntersection(liveKeys)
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
        verificationItems.removeValue(forKey: key)?.forEach { $0.cancel() }
        schedulePrune()
    }

    func enqueue(_ element: AXUIElement, evaluate: @escaping @MainActor () -> CandidateOutcome) {
        let key = AXHelper.windowIdentityKey(of: element)
        guard !handled.contains(key), !ignored.contains(key), !inFlight.contains(key) else { return }
        inFlight.insert(key)
        DispatchQueue.main.asyncAfter(deadline: .now() + Double(timingProvider().settleDelayMs) / 1000.0) { [weak self] in
            MainActor.assumeIsolated { self?.step(element: element, scheduledKey: key, attempt: 0, evaluate: evaluate) }
        }
    }

    private func finish(_ scheduledKey: UInt64, _ identityKey: UInt64, handled markHandled: Bool = false, ignored markIgnored: Bool = false) {
        inFlight.remove(scheduledKey); inFlight.remove(identityKey)
        if markHandled { handled.insert(identityKey) }
        if markIgnored { ignored.insert(identityKey) }
    }

    private func step(element: AXUIElement, scheduledKey: UInt64, attempt: Int, evaluate: @escaping @MainActor () -> CandidateOutcome) {
        guard isRunning() else { inFlight.remove(scheduledKey); return }
        let identityKey = AXHelper.windowIdentityKey(of: element)
        if handled.contains(identityKey) || ignored.contains(identityKey) { finish(scheduledKey, identityKey); return }
        guard isEnabled() else { finish(scheduledKey, identityKey, handled: true); return }

        let timing = timingProvider()
        func retryLater() {
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(timing.retryIntervalMs) / 1000.0) { [weak self] in
                MainActor.assumeIsolated { self?.step(element: element, scheduledKey: scheduledKey, attempt: attempt + 1, evaluate: evaluate) }
            }
        }

        switch evaluate() {
        case .ignored(let title, let reason, let transient, let rememberIgnored):
            if transient && attempt < timing.retryCount {
                logger.debug("Retrying \(kindLabel)classification (attempt \(attempt + 1)/\(timing.retryCount)): \(reason)")
                retryLater()
            } else {
                finish(scheduledKey, identityKey, ignored: rememberIgnored && !transient)
                logger.debug("Ignored \(kindLabel)'\(title ?? "")': \(reason)")
            }

        case .matched(let title, let currentFrame, let isSheet, let computeTarget):
            guard let currentFrame else {
                if attempt < timing.retryCount { retryLater() } else { finish(scheduledKey, identityKey) }
                return
            }
            pruneHandler()
            guard !handled.contains(identityKey),
                  let screen = WindowFramePlanner.selectScreen(for: currentFrame, screens: AXHelper.currentScreenDescriptors())
            else { finish(scheduledKey, identityKey); return }

            let targetFrame = computeTarget(screen, currentFrame)
            if dryRun {
                finish(scheduledKey, identityKey, handled: true)
                logger.info("[DRY-RUN] Would resize \(kindLabel)'\(title)' from \(AXHelper.formatRect(currentFrame)) -> \(AXHelper.formatRect(targetFrame))")
                return
            }

            let ok = isSheet ? AXHelper.applySize(targetFrame.size, to: element) : AXHelper.applyFrame(targetFrame, to: element)
            if ok {
                finish(scheduledKey, identityKey, handled: true)
                logger.info("Resized \(kindLabel)'\(title)' from \(AXHelper.formatRect(currentFrame)) -> \(AXHelper.formatRect(targetFrame))")
                onResize(ResizeEvent(title: title, fromFrame: currentFrame, toFrame: targetFrame, timestamp: Date()))
                scheduleVerification(for: identityKey, element: element, title: title, targetFrame: targetFrame, isSheet: isSheet)
            } else if attempt < timing.retryCount {
                logger.debug("AX apply failed for \(kindLabel)'\(title)' (attempt \(attempt + 1)/\(timing.retryCount)); retrying...")
                retryLater()
            } else {
                finish(scheduledKey, identityKey, handled: true)
                logger.warn("Attempted to resize \(kindLabel)'\(title)' -> \(AXHelper.formatRect(targetFrame)), but AX reported an error.")
            }
        }
    }

    private func scheduleVerification(for key: UInt64, element: AXUIElement, title: String, targetFrame: CGRect, isSheet: Bool) {
        verificationItems.removeValue(forKey: key)?.forEach { $0.cancel() }
        let delays: [TimeInterval] = [0.12, 0.28]
        verificationItems[key] = delays.enumerated().map { idx, delay in
            let item = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    defer { if idx == delays.count - 1 { self.verificationItems.removeValue(forKey: key) } }
                    guard NSEvent.pressedMouseButtons == 0 else { self.verificationItems.removeValue(forKey: key)?.forEach { $0.cancel() }; return }
                    guard self.isRunning(), self.isEnabled(), let actual = AXHelper.frame(of: element) else { return }
                    if isSheet {
                        if !AXHelper.sizesApproximatelyEqual(actual.size, targetFrame.size, tolerance: 4) {
                            _ = AXHelper.applySize(targetFrame.size, to: element)
                        }
                    } else if AXHelper.boolAttribute(kAXMinimizedAttribute, of: element) != true,
                              AXHelper.boolAttribute("AXFullScreen", of: element) != true,
                              !AXHelper.framesApproximatelyEqual(actual, targetFrame, tolerance: 4)
                    {
                        self.logger.debug("Re-applying frame to \(self.kindLabel)'\(title)' after revert from \(AXHelper.formatRect(actual)) -> \(AXHelper.formatRect(targetFrame)).")
                        _ = AXHelper.applyFrame(targetFrame, to: element)
                    }
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
            return item
        }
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

    static func windowIdentityKey(of element: AXUIElement) -> UInt64 {
        var id: CGWindowID = 0
        return (_AXUIElementGetWindow(element, &id) == .success && id != 0) ? windowIdentityKey(forWindowID: id) : UInt64(CFHash(element))
    }

    static func windowIDs(forPID pid: pid_t, onScreenOnly: Bool = false) -> Set<CGWindowID> {
        let opts: CGWindowListOption = onScreenOnly ? [.optionOnScreenOnly, .excludeDesktopElements] : [.excludeDesktopElements]
        guard let list = CGWindowListCopyWindowInfo(opts, kCGNullWindowID) as? [[String: Any]] else { return [] }
        return Set(list.compactMap { info in
            guard (info[kCGWindowOwnerPID as String] as? pid_t) == pid,
                  let num = info[kCGWindowNumber as String] as? UInt32, num != 0 else { return nil }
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
        return elementAttribute(notification == kAXFocusedWindowChangedNotification ? kAXFocusedWindowAttribute : kAXMainWindowAttribute, of: appElement)
    }

    static func applyFrame(_ target: CGRect, to window: AXUIElement) -> Bool {
        if let current = frame(of: window), framesApproximatelyEqual(current, target) { return true }
        let p1 = setAXValue(kAXPositionAttribute, type: .cgPoint, value: target.origin, of: window)
        let s1 = setAXValue(kAXSizeAttribute, type: .cgSize, value: target.size, of: window)
        let p2 = setAXValue(kAXPositionAttribute, type: .cgPoint, value: target.origin, of: window)
        var sizeOK = (s1 == .success), posOK = (p1 == .success || p2 == .success)
        if let actual = frame(of: window), !framesApproximatelyEqual(actual, target, tolerance: 2) {
            sizeOK = sizeOK || (setAXValue(kAXSizeAttribute, type: .cgSize, value: target.size, of: window) == .success)
            posOK = posOK || (setAXValue(kAXPositionAttribute, type: .cgPoint, value: target.origin, of: window) == .success)
        }
        return (frame(of: window).map { framesApproximatelyEqual($0, target, tolerance: 4) } ?? false) || (sizeOK && posOK)
    }

    static func applySize(_ targetSize: CGSize, to element: AXUIElement) -> Bool {
        func currentSize() -> CGSize? { axValue(kAXSizeAttribute, type: .cgSize, initial: CGSize.zero, of: element) }
        if let current = currentSize(), sizesApproximatelyEqual(current, targetSize) { return true }
        var ok = (setAXValue(kAXSizeAttribute, type: .cgSize, value: targetSize, of: element) == .success)
        if let actual = currentSize(), !sizesApproximatelyEqual(actual, targetSize, tolerance: 2) {
            ok = ok || (setAXValue(kAXSizeAttribute, type: .cgSize, value: targetSize, of: element) == .success)
        }
        return (currentSize().map { sizesApproximatelyEqual($0, targetSize, tolerance: 4) } ?? false) || ok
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
            else if !hasSplit && role == kAXGroupRole { hasSplit = containsSplitGroup(in: child, remainingDepth: 2) }
            if hasSplit && hasToolbar { break }
        }
        return WindowSnapshot(role: a.role, subrole: a.subrole, identifier: a.id, title: a.title, isMinimized: a.min, isFullScreen: a.full, isSizeSettable: a.settable, hasSplitGroup: hasSplit, hasToolbar: hasToolbar, frame: a.frame)
    }

    static func fileDialogSnapshot(of element: AXUIElement, isFromPanelService: Bool) -> FileDialogSnapshot {
        let a = commonAttrs(of: element)
        let selfMatchedID = FileDialogClassifier.matchesPanelIdentifier(a.id)
        let isOrdinary = a.role == kAXWindowRole && a.subrole == kAXStandardWindowSubrole && !isFromPanelService && !selfMatchedID
        var hasID = selfMatchedID, hasSplit = false, hasBrowser = false, hasActionBtn = false
        let maxDepth = isOrdinary ? 1 : 4, maxVisited = isOrdinary ? 10 : 64
        var queue = elementArrayAttribute(kAXChildrenAttribute, of: element).prefix(isOrdinary ? 10 : 24).map { ($0, 1) }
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
            if depth < maxDepth, nodeRole == nil || [kAXGroupRole, kAXSplitGroupRole, kAXScrollAreaRole, kAXSheetRole, "AXGeneric"].contains(nodeRole!) {
                queue.append(contentsOf: elementArrayAttribute(kAXChildrenAttribute, of: node).prefix(16).map { ($0, depth + 1) })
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
        return elementArrayAttribute(kAXChildrenAttribute, of: container).prefix(16).contains { child in
            let role = stringAttribute(kAXRoleAttribute, of: child)
            return role == kAXSplitGroupRole || (remainingDepth > 1 && role == kAXGroupRole && containsSplitGroup(in: child, remainingDepth: remainingDepth - 1))
        }
    }
}
