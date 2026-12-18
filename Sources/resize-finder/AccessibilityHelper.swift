import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import ResizeFinderCore
import WindowAccess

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
    static func windowIdentityKey(forWindowID windowID: CGWindowID) -> UInt64 { (1 << 63) | UInt64(windowID) }

    static func windowIdentityKey(of element: AXUIElement) -> UInt64 {
        if let id = AXWindow.windowID(of: element) { return windowIdentityKey(forWindowID: id) }
        return UInt64(CFHash(element))
    }

    static func resolveFocusChangedWindow(element: AXUIElement, notification: String, appElement: AXUIElement, allowSheet: Bool = false) -> AXUIElement? {
        let role = AXWindow.stringAttribute(kAXRoleAttribute, of: element)
        if role == kAXWindowRole || (allowSheet && role == kAXSheetRole) { return element }
        if let resolved = AXWindow.elementAttribute(notification == kAXFocusedWindowChangedNotification ? kAXFocusedWindowAttribute : kAXMainWindowAttribute, of: appElement) {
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
                result = AXWindow.setPoint(origin, of: window)
            case .size(let size):
                result = AXWindow.setSize(size, of: window)
            }
            if result != .success { succeeded = false }
        }
        return succeeded
    }

    private static func commonAttrs(of element: AXUIElement) -> (role: String?, subrole: String?, id: String?, title: String?, min: Bool, full: Bool, settable: Bool, frame: CGRect?) {
        (AXWindow.stringAttribute(kAXRoleAttribute, of: element), AXWindow.stringAttribute(kAXSubroleAttribute, of: element),
         AXWindow.stringAttribute(kAXIdentifierAttribute, of: element), AXWindow.stringAttribute(kAXTitleAttribute, of: element),
         AXWindow.boolAttribute(kAXMinimizedAttribute, of: element) ?? false, AXWindow.boolAttribute("AXFullScreen", of: element) ?? false,
         AXWindow.isAttributeSettable(kAXSizeAttribute, of: element), AXWindow.frame(of: element))
    }

    static func snapshot(of window: AXUIElement) -> WindowSnapshot {
        let a = commonAttrs(of: window)
        var hasSplit = false, hasToolbar = false
        for child in AXWindow.elementArrayAttribute(kAXChildrenAttribute, of: window).prefix(32) {
            let role = AXWindow.stringAttribute(kAXRoleAttribute, of: child)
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
        var queue = AXWindow.elementArrayAttribute(kAXChildrenAttribute, of: element).prefix(isOrdinary ? 12 : 24).map { ($0, 1) }
        var cursor = 0

        while cursor < queue.count && cursor < maxVisited {
            let (node, depth) = queue[cursor]; cursor += 1
            let nodeRole = AXWindow.stringAttribute(kAXRoleAttribute, of: node)
            if !hasID, FileDialogClassifier.matchesPanelIdentifier(AXWindow.stringAttribute(kAXIdentifierAttribute, of: node)) { hasID = true }
            if nodeRole == kAXSplitGroupRole { hasSplit = true }
            else if nodeRole == kAXOutlineRole || nodeRole == kAXBrowserRole { hasBrowser = true }
            else if !hasActionBtn && nodeRole == kAXButtonRole,
                    let title = AXWindow.stringAttribute(kAXTitleAttribute, of: node)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                    FileDialogClassifier.fileActionButtonTitles.contains(title) { hasActionBtn = true }
            if hasID && hasSplit && hasBrowser { break }
            if depth < maxDepth, nodeRole == nil || [kAXGroupRole, kAXSplitGroupRole, kAXScrollAreaRole, kAXSheetRole, kAXTabGroupRole, kAXLayoutAreaRole, "AXGeneric"].contains(nodeRole!) {
                queue.append(contentsOf: AXWindow.elementArrayAttribute(kAXChildrenAttribute, of: node).prefix(20).map { ($0, depth + 1) })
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
        return AXWindow.elementArrayAttribute(kAXChildrenAttribute, of: container).prefix(20).contains { child in
            let role = AXWindow.stringAttribute(kAXRoleAttribute, of: child)
            return role == kAXSplitGroupRole || (remainingDepth > 1 && (role == kAXGroupRole || role == kAXTabGroupRole) && containsSplitGroup(in: child, remainingDepth: remainingDepth - 1))
        }
    }
}
