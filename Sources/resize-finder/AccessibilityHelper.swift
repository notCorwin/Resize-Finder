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

    static func windowIdentityKey(of element: AXUIElement) -> UInt64 {
        if let cgID = windowID(of: element) {
            return (1 << 63) | UInt64(cgID)
        }
        return UInt64(CFHash(element))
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

        if let actual = frame(of: window), !framesApproximatelyEqual(actual, target, tolerance: 2) {
            _ = setSize(target.size, of: window)
            _ = setPosition(target.origin, of: window)
        }

        return sizeErr1 == .success && (posErr1 == .success || posErr2 == .success)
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

            // Some Finder layouts wrap the split group inside an AXGroup container.
            if !hasSplitGroup && childRole == kAXGroupRole {
                let grandChildren = elementArrayAttribute(kAXChildrenAttribute, of: child)
                for grandChild in grandChildren.prefix(16) {
                    if stringAttribute(kAXRoleAttribute, of: grandChild) == kAXSplitGroupRole {
                        hasSplitGroup = true
                        break
                    }
                }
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

    private static func framesApproximatelyEqual(
        _ lhs: CGRect,
        _ rhs: CGRect,
        tolerance: CGFloat = 1.0
    ) -> Bool {
        abs(lhs.origin.x - rhs.origin.x) <= tolerance
            && abs(lhs.origin.y - rhs.origin.y) <= tolerance
            && abs(lhs.size.width - rhs.size.width) <= tolerance
            && abs(lhs.size.height - rhs.size.height) <= tolerance
    }
}
