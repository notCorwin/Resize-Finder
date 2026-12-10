import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import ResizeFinderCore

@_silgen_name("_AXUIElementGetWindow")
private func _AXUIElementGetWindow(_ element: AXUIElement, _ windowID: UnsafeMutablePointer<CGWindowID>) -> AXError

enum AXHelper {
    static func isTrusted(prompt: Bool = false) -> Bool {
        if prompt {
            let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
            return AXIsProcessTrustedWithOptions(options)
        }
        return AXIsProcessTrusted()
    }

    static func windowID(of element: AXUIElement) -> CGWindowID? {
        var id: CGWindowID = 0
        let err = _AXUIElementGetWindow(element, &id)
        guard err == .success, id != 0 else { return nil }
        return id
    }

    static func windowIdentityKey(forWindowID windowID: CGWindowID) -> UInt64 {
        (1 << 63) | UInt64(windowID)
    }

    static func windowIdentityKey(of element: AXUIElement) -> UInt64 {
        if let cgID = windowID(of: element) {
            return windowIdentityKey(forWindowID: cgID)
        }
        return UInt64(CFHash(element))
    }

    /// Returns all CoreGraphics window IDs currently owned by `pid` across all Spaces
    /// (including off-screen and minimized windows, excluding desktop elements).
    static func liveWindowIDs(forPID pid: pid_t) -> Set<CGWindowID> {
        guard let infoList = CGWindowListCopyWindowInfo([.excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return []
        }
        var result = Set<CGWindowID>()
        result.reserveCapacity(infoList.count)
        for info in infoList {
            guard let ownerPID = info[kCGWindowOwnerPID as String] as? pid_t,
                  ownerPID == pid,
                  let number = info[kCGWindowNumber as String] as? UInt32,
                  number != 0
            else {
                continue
            }
            result.insert(CGWindowID(number))
        }
        return result
    }

    /// Returns on-screen CoreGraphics window IDs currently owned by `pid`.
    static func onScreenWindowIDs(forPID pid: pid_t) -> Set<CGWindowID> {
        guard let infoList = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return []
        }
        var result = Set<CGWindowID>()
        result.reserveCapacity(infoList.count)
        for info in infoList {
            guard let ownerPID = info[kCGWindowOwnerPID as String] as? pid_t,
                  ownerPID == pid,
                  let number = info[kCGWindowNumber as String] as? UInt32,
                  number != 0
            else {
                continue
            }
            result.insert(CGWindowID(number))
        }
        return result
    }

    static func stringAttribute(_ attribute: String, of element: AXUIElement) -> String? {
        var value: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        guard err == .success else { return nil }
        return value as? String
    }

    static func boolAttribute(_ attribute: String, of element: AXUIElement) -> Bool? {
        var value: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        guard err == .success else { return nil }
        if let boolValue = value as? Bool {
            return boolValue
        }
        if let number = value as? NSNumber {
            return number.boolValue
        }
        return nil
    }

    static func pointAttribute(_ attribute: String, of element: AXUIElement) -> CGPoint? {
        var value: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        guard err == .success, let axValue = value, CFGetTypeID(axValue) == AXValueGetTypeID() else {
            return nil
        }
        let typedValue = axValue as! AXValue
        guard AXValueGetType(typedValue) == .cgPoint else { return nil }
        var point = CGPoint.zero
        guard AXValueGetValue(typedValue, .cgPoint, &point) else { return nil }
        return point
    }

    static func sizeAttribute(_ attribute: String, of element: AXUIElement) -> CGSize? {
        var value: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        guard err == .success, let axValue = value, CFGetTypeID(axValue) == AXValueGetTypeID() else {
            return nil
        }
        let typedValue = axValue as! AXValue
        guard AXValueGetType(typedValue) == .cgSize else { return nil }
        var size = CGSize.zero
        guard AXValueGetValue(typedValue, .cgSize, &size) else { return nil }
        return size
    }

    static func elementAttribute(_ attribute: String, of element: AXUIElement) -> AXUIElement? {
        var value: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        guard err == .success, let raw = value, CFGetTypeID(raw) == AXUIElementGetTypeID() else {
            return nil
        }
        return (raw as! AXUIElement)
    }

    static func elementArrayAttribute(_ attribute: String, of element: AXUIElement) -> [AXUIElement] {
        var value: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        guard err == .success, let array = value as? [AXUIElement] else {
            return []
        }
        return array
    }

    static func isAttributeSettable(_ attribute: String, of element: AXUIElement) -> Bool {
        var settable = DarwinBoolean(false)
        let err = AXUIElementIsAttributeSettable(element, attribute as CFString, &settable)
        return err == .success && settable.boolValue
    }

    static func frame(of window: AXUIElement) -> CGRect? {
        guard let origin = pointAttribute(kAXPositionAttribute, of: window),
              let size = sizeAttribute(kAXSizeAttribute, of: window)
        else {
            return nil
        }
        return CGRect(origin: origin, size: size)
    }

    @discardableResult
    static func setPosition(_ origin: CGPoint, of window: AXUIElement) -> AXError {
        var mutablePoint = origin
        guard let value = AXValueCreate(.cgPoint, &mutablePoint) else {
            return .failure
        }
        return AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, value)
    }

    @discardableResult
    static func setSize(_ size: CGSize, of window: AXUIElement) -> AXError {
        var mutableSize = size
        guard let value = AXValueCreate(.cgSize, &mutableSize) else {
            return .failure
        }
        return AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, value)
    }

    /// Applies `target` frame robustly across multi-display setups where WindowServer may
    /// transiently clamp size against the old position or position against the old size.
    static func applyFrame(_ target: CGRect, to window: AXUIElement) -> Bool {
        if let current = frame(of: window), framesApproximatelyEqual(current, target) {
            return true
        }

        let posErr1 = setPosition(target.origin, of: window)
        let sizeErr1 = setSize(target.size, of: window)
        let posErr2 = setPosition(target.origin, of: window)

        var sizeSucceeded = (sizeErr1 == .success)
        var posSucceeded = (posErr1 == .success || posErr2 == .success)

        if let actual = frame(of: window), !framesApproximatelyEqual(actual, target, tolerance: 2) {
            let sizeErr2 = setSize(target.size, of: window)
            let posErr3 = setPosition(target.origin, of: window)
            sizeSucceeded = sizeSucceeded || (sizeErr2 == .success)
            posSucceeded = posSucceeded || (posErr3 == .success)
        }

        if let verified = frame(of: window), framesApproximatelyEqual(verified, target, tolerance: 4) {
            return true
        }

        return sizeSucceeded && posSucceeded
    }

    /// Applies only `targetSize` (used for attached `AXSheet` dialogs whose position is managed by macOS).
    static func applySize(_ targetSize: CGSize, to element: AXUIElement) -> Bool {
        if let current = sizeAttribute(kAXSizeAttribute, of: element),
           sizesApproximatelyEqual(current, targetSize)
        {
            return true
        }

        let err1 = setSize(targetSize, of: element)
        var succeeded = (err1 == .success)

        if let actual = sizeAttribute(kAXSizeAttribute, of: element),
           !sizesApproximatelyEqual(actual, targetSize, tolerance: 2)
        {
            let err2 = setSize(targetSize, of: element)
            succeeded = succeeded || (err2 == .success)
        }

        if let verified = sizeAttribute(kAXSizeAttribute, of: element),
           sizesApproximatelyEqual(verified, targetSize, tolerance: 4)
        {
            return true
        }

        return succeeded
    }

    static func snapshot(of window: AXUIElement) -> WindowSnapshot {
        let role = stringAttribute(kAXRoleAttribute, of: window)
        let subrole = stringAttribute(kAXSubroleAttribute, of: window)
        let identifier = stringAttribute(kAXIdentifierAttribute, of: window)
        let title = stringAttribute(kAXTitleAttribute, of: window)
        let isMinimized = boolAttribute(kAXMinimizedAttribute, of: window) ?? false
        let isFullScreen = boolAttribute("AXFullScreen", of: window) ?? false
        let isSizeSettable = isAttributeSettable(kAXSizeAttribute, of: window)
        let windowFrame = frame(of: window)

        let directChildren = elementArrayAttribute(kAXChildrenAttribute, of: window)
        var hasSplitGroup = false
        var hasToolbar = false

        for child in directChildren.prefix(32) {
            let childRole = stringAttribute(kAXRoleAttribute, of: child)
            if childRole == kAXSplitGroupRole {
                hasSplitGroup = true
            } else if childRole == kAXToolbarRole {
                hasToolbar = true
            }

            if hasSplitGroup && hasToolbar {
                break
            }

            // Some Finder layouts wrap the split group inside one or more AXGroup containers.
            if !hasSplitGroup && childRole == kAXGroupRole {
                hasSplitGroup = containsSplitGroup(in: child, remainingDepth: 2)
            }
        }

        return WindowSnapshot(
            role: role,
            subrole: subrole,
            identifier: identifier,
            title: title,
            isMinimized: isMinimized,
            isFullScreen: isFullScreen,
            isSizeSettable: isSizeSettable,
            hasSplitGroup: hasSplitGroup,
            hasToolbar: hasToolbar,
            frame: windowFrame
        )
    }

    static func fileDialogSnapshot(
        of element: AXUIElement,
        isFromPanelService: Bool
    ) -> FileDialogSnapshot {
        let role = stringAttribute(kAXRoleAttribute, of: element)
        let subrole = stringAttribute(kAXSubroleAttribute, of: element)
        let identifier = stringAttribute(kAXIdentifierAttribute, of: element)
        let title = stringAttribute(kAXTitleAttribute, of: element)
        let isMinimized = boolAttribute(kAXMinimizedAttribute, of: element) ?? false
        let isFullScreen = boolAttribute("AXFullScreen", of: element) ?? false
        let isSizeSettable = isAttributeSettable(kAXSizeAttribute, of: element)
        let windowFrame = frame(of: element)

        let selfMatchedID = FileDialogClassifier.matchesPanelIdentifier(identifier)

        // Fast path: avoid walking the AX tree of ordinary app main windows that are clearly not file panels.
        let isOrdinaryStandardWindow = (role == kAXWindowRole)
            && (subrole == kAXStandardWindowSubrole)
            && !isFromPanelService
            && !selfMatchedID

        var hasFileDialogIdentifier = selfMatchedID
        var hasSplitGroup = false
        var hasFileBrowserView = false
        var hasFileActionButton = false

        let maxDepth = isOrdinaryStandardWindow ? 1 : 4
        let maxVisitedNodes = isOrdinaryStandardWindow ? 10 : 64
        var visited = 0

        var queue: [(element: AXUIElement, depth: Int)] = []
        let initialChildren = elementArrayAttribute(kAXChildrenAttribute, of: element)
        for child in initialChildren.prefix(isOrdinaryStandardWindow ? 10 : 24) {
            queue.append((child, 1))
        }

        var cursor = 0
        while cursor < queue.count && visited < maxVisitedNodes {
            let (node, depth) = queue[cursor]
            cursor += 1
            visited += 1

            let nodeRole = stringAttribute(kAXRoleAttribute, of: node)
            if !hasFileDialogIdentifier,
               let nodeID = stringAttribute(kAXIdentifierAttribute, of: node),
               FileDialogClassifier.matchesPanelIdentifier(nodeID)
            {
                hasFileDialogIdentifier = true
            }

            if nodeRole == kAXSplitGroupRole {
                hasSplitGroup = true
            } else if nodeRole == kAXOutlineRole || nodeRole == kAXBrowserRole {
                hasFileBrowserView = true
            } else if !hasFileActionButton && nodeRole == kAXButtonRole {
                if let btnTitle = stringAttribute(kAXTitleAttribute, of: node)?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .lowercased(),
                   FileDialogClassifier.fileActionButtonTitles.contains(btnTitle)
                {
                    hasFileActionButton = true
                }
            }

            if hasFileDialogIdentifier && hasSplitGroup && hasFileBrowserView {
                break
            }

            if depth < maxDepth {
                let shouldDescend = (nodeRole == kAXGroupRole)
                    || (nodeRole == kAXSplitGroupRole)
                    || (nodeRole == kAXScrollAreaRole)
                    || (nodeRole == kAXSheetRole)
                    || (nodeRole == "AXGeneric")
                    || (nodeRole == nil)
                if shouldDescend {
                    let children = elementArrayAttribute(kAXChildrenAttribute, of: node)
                    for child in children.prefix(16) {
                        queue.append((child, depth + 1))
                    }
                }
            }
        }

        return FileDialogSnapshot(
            role: role,
            subrole: subrole,
            identifier: identifier,
            title: title,
            isMinimized: isMinimized,
            isFullScreen: isFullScreen,
            isSizeSettable: isSizeSettable,
            isFromPanelService: isFromPanelService,
            hasFileDialogIdentifier: hasFileDialogIdentifier,
            hasSplitGroup: hasSplitGroup,
            hasFileBrowserView: hasFileBrowserView,
            hasFileActionButton: hasFileActionButton,
            frame: windowFrame
        )
    }

    @MainActor
    static func currentScreenDescriptors() -> [ScreenDescriptor] {
        let screens = NSScreen.screens
        guard !screens.isEmpty else { return [] }

        let primaryScreen = screens.first(where: { $0.frame.origin == .zero }) ?? screens[0]
        let primaryHeight = primaryScreen.frame.height

        return screens.map { screen in
            ScreenDescriptor(
                frame: CoordinateConverter.appKitToQuartz(
                    rect: screen.frame,
                    primaryScreenHeight: primaryHeight
                ),
                visibleFrame: CoordinateConverter.appKitToQuartz(
                    rect: screen.visibleFrame,
                    primaryScreenHeight: primaryHeight
                )
            )
        }
    }

    static func framesApproximatelyEqual(
        _ lhs: CGRect,
        _ rhs: CGRect,
        tolerance: CGFloat = 1.0
    ) -> Bool {
        abs(lhs.origin.x - rhs.origin.x) <= tolerance
            && abs(lhs.origin.y - rhs.origin.y) <= tolerance
            && abs(lhs.size.width - rhs.size.width) <= tolerance
            && abs(lhs.size.height - rhs.size.height) <= tolerance
    }

    static func sizesApproximatelyEqual(
        _ lhs: CGSize,
        _ rhs: CGSize,
        tolerance: CGFloat = 1.0
    ) -> Bool {
        abs(lhs.width - rhs.width) <= tolerance
            && abs(lhs.height - rhs.height) <= tolerance
    }

    private static func containsSplitGroup(in container: AXUIElement, remainingDepth: Int) -> Bool {
        guard remainingDepth > 0 else { return false }
        let children = elementArrayAttribute(kAXChildrenAttribute, of: container)
        for child in children.prefix(16) {
            let role = stringAttribute(kAXRoleAttribute, of: child)
            if role == kAXSplitGroupRole {
                return true
            }
            if remainingDepth > 1 && role == kAXGroupRole {
                if containsSplitGroup(in: child, remainingDepth: remainingDepth - 1) {
                    return true
                }
            }
        }
        return false
    }
}
