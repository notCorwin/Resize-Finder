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

    private static func axValue<T>(_ raw: CFTypeRef?, type: AXValueType, initial: T) -> T? {
        guard let raw, CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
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
        // Read the pair in one request so a layout pass is less likely to
        // interleave an old position with a new size.
        var raw: CFArray?
        let attributes = [kAXPositionAttribute, kAXSizeAttribute] as CFArray
        if AXUIElementCopyMultipleAttributeValues(window, attributes, [], &raw) == .success,
           let values = raw as? [AnyObject], values.count == 2,
           let origin = axValue(values[0], type: .cgPoint, initial: CGPoint.zero),
           let size = axValue(values[1], type: .cgSize, initial: CGSize.zero) {
            return CGRect(origin: origin, size: size)
        }
        guard let origin = axValue(rawAttribute(kAXPositionAttribute, of: window), type: .cgPoint, initial: CGPoint.zero),
              let size = axValue(rawAttribute(kAXSizeAttribute, of: window), type: .cgSize, initial: CGSize.zero) else { return nil }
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

    static func apply(_ changes: [WindowFrameChange], to window: AXUIElement) -> Bool {
        var succeeded = true
        for change in changes {
            let result: AXError
            switch change {
            case .position(let origin):
                result = setAXValue(kAXPositionAttribute, type: .cgPoint, value: origin, of: window)
            case .size(let size):
                result = setAXValue(kAXSizeAttribute, type: .cgSize, value: size, of: window)
            }
            if result != .success { succeeded = false }
        }
        return succeeded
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
