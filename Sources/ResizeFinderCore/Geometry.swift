import CoreGraphics
import Foundation

/// Display bounds represented in Quartz/Accessibility global coordinates
/// (origin at top-left of the primary display, Y increasing downward).
public struct ScreenDescriptor: Sendable, Equatable {
    public let frame: CGRect
    public let visibleFrame: CGRect

    public init(frame: CGRect, visibleFrame: CGRect) {
        self.frame = frame
        self.visibleFrame = visibleFrame
    }
}

public enum CoordinateConverter {
    /// Converts a rectangle from AppKit global screen coordinates (origin at bottom-left of the
    /// primary display, Y increasing upward) to Quartz/Accessibility global coordinates
    /// (origin at top-left of the primary display, Y increasing downward).
    public static func appKitToQuartz(rect: CGRect, primaryScreenHeight: CGFloat) -> CGRect {
        CGRect(
            x: rect.origin.x,
            y: primaryScreenHeight - rect.maxY,
            width: rect.size.width,
            height: rect.size.height
        )
    }
}

public enum WindowFramePlanner {
    /// Picks the screen that best owns `windowFrame` in Quartz coordinates.
    public static func selectScreen(
        for windowFrame: CGRect,
        screens: [ScreenDescriptor]
    ) -> ScreenDescriptor? {
        guard !screens.isEmpty else { return nil }

        var bestByArea: (screen: ScreenDescriptor, area: CGFloat)?
        for screen in screens {
            let intersection = windowFrame.intersection(screen.frame)
            if !intersection.isNull && !intersection.isEmpty {
                let area = intersection.width * intersection.height
                if bestByArea == nil || area > bestByArea!.area {
                    bestByArea = (screen, area)
                }
            }
        }
        if let match = bestByArea {
            return match.screen
        }

        let center = CGPoint(x: windowFrame.midX, y: windowFrame.midY)
        if let containing = screens.first(where: { $0.frame.contains(center) }) {
            return containing
        }

        return screens.min { lhs, rhs in
            squaredDistance(from: center, to: lhs.frame) < squaredDistance(from: center, to: rhs.frame)
        }
    }

    /// Computes the clamped target window size for `screen`.
    public static func targetSize(on screen: ScreenDescriptor, config: AppConfig) -> CGSize {
        let visible = screen.visibleFrame
        let margin = CGFloat(config.placement.screenMargin)

        let maxUsableWidth = max(1, visible.width - margin * 2)
        let maxUsableHeight = max(1, visible.height - margin * 2)

        let rawWidth: CGFloat
        let rawHeight: CGFloat
        switch config.sizing.mode {
        case .fixed:
            rawWidth = CGFloat(config.sizing.width)
            rawHeight = CGFloat(config.sizing.height)
        case .ratio:
            rawWidth = visible.width * CGFloat(config.sizing.widthRatio)
            rawHeight = visible.height * CGFloat(config.sizing.heightRatio)
        }

        let minWidth = min(CGFloat(config.sizing.minWidth), maxUsableWidth)
        let minHeight = min(CGFloat(config.sizing.minHeight), maxUsableHeight)

        let finalWidth = clamp(rawWidth, min: minWidth, max: maxUsableWidth).rounded()
        let finalHeight = clamp(rawHeight, min: minHeight, max: maxUsableHeight).rounded()

        return CGSize(width: finalWidth, height: finalHeight)
    }

    /// Computes the target Quartz frame for a newly created Finder browser window.
    public static func targetFrame(
        for currentFrame: CGRect,
        on screen: ScreenDescriptor,
        existingWindowFrames: [CGRect],
        config: AppConfig
    ) -> CGRect {
        let size = targetSize(on: screen, config: config)
        let visible = screen.visibleFrame
        let margin = CGFloat(config.placement.screenMargin)

        let usableMinX = visible.minX + min(margin, max(0, (visible.width - size.width) / 2))
        let usableMinY = visible.minY + min(margin, max(0, (visible.height - size.height) / 2))
        let usableMaxX = max(usableMinX, visible.maxX - size.width - min(margin, max(0, (visible.width - size.width) / 2)))
        let usableMaxY = max(usableMinY, visible.maxY - size.height - min(margin, max(0, (visible.height - size.height) / 2)))

        let centeredOrigin = CGPoint(
            x: clamp(visible.minX + (visible.width - size.width) / 2, min: usableMinX, max: usableMaxX).rounded(),
            y: clamp(visible.minY + (visible.height - size.height) / 2, min: usableMinY, max: usableMaxY).rounded()
        )

        switch config.placement.mode {
        case .center:
            return CGRect(origin: centeredOrigin, size: size)

        case .keepOrigin:
            let origin = CGPoint(
                x: clamp(currentFrame.origin.x, min: usableMinX, max: usableMaxX).rounded(),
                y: clamp(currentFrame.origin.y, min: usableMinY, max: usableMaxY).rounded()
            )
            return CGRect(origin: origin, size: size)

        case .cascade:
            let stepX = CGFloat(config.placement.cascadeOffsetX)
            let stepY = CGFloat(config.placement.cascadeOffsetY)
            if stepX == 0 && stepY == 0 {
                return CGRect(origin: centeredOrigin, size: size)
            }

            let sameScreenExisting = existingWindowFrames.filter { frame in
                let center = CGPoint(x: frame.midX, y: frame.midY)
                return screen.frame.contains(center) || !frame.intersection(screen.frame).isEmpty
            }

            let origin = findCascadedOrigin(
                start: centeredOrigin,
                minOrigin: CGPoint(x: usableMinX.rounded(), y: usableMinY.rounded()),
                maxOrigin: CGPoint(x: usableMaxX.rounded(), y: usableMaxY.rounded()),
                stepX: stepX,
                stepY: stepY,
                existingOrigins: sameScreenExisting.map(\.origin)
            )
            return CGRect(origin: origin, size: size)
        }
    }

    /// Computes the clamped target size for an Open/Save file dialog on `screen`.
    public static func targetSizeForFileDialog(on screen: ScreenDescriptor, config: AppConfig) -> CGSize {
        if config.fileDialogs.useSameSizeAsFinder {
            return targetSize(on: screen, config: config)
        }

        let visible = screen.visibleFrame
        let margin = CGFloat(config.placement.screenMargin)

        let maxUsableWidth = max(1, visible.width - margin * 2)
        let maxUsableHeight = max(1, visible.height - margin * 2)

        let minWidth = min(CGFloat(config.sizing.minWidth), maxUsableWidth)
        let minHeight = min(CGFloat(config.sizing.minHeight), maxUsableHeight)

        let finalWidth = clamp(CGFloat(config.fileDialogs.width), min: minWidth, max: maxUsableWidth).rounded()
        let finalHeight = clamp(CGFloat(config.fileDialogs.height), min: minHeight, max: maxUsableHeight).rounded()
        return CGSize(width: finalWidth, height: finalHeight)
    }

    /// Computes the target Quartz frame for a newly opened Open/Save file dialog.
    /// For attached sheets (`isSheet == true`), preserves the sheet's origin and only clamps size
    /// to avoid overflowing below the screen's visible bottom edge.
    public static func targetFrameForFileDialog(
        for currentFrame: CGRect,
        isSheet: Bool,
        on screen: ScreenDescriptor,
        config: AppConfig
    ) -> CGRect {
        var size = targetSizeForFileDialog(on: screen, config: config)
        let visible = screen.visibleFrame
        let margin = CGFloat(config.placement.screenMargin)

        if isSheet {
            let remainingHeight = visible.maxY - margin - currentFrame.origin.y
            if remainingHeight > 0 {
                let minSheetHeight = min(CGFloat(config.sizing.minHeight), remainingHeight)
                size.height = clamp(size.height, min: minSheetHeight, max: remainingHeight).rounded()
            }
            return CGRect(origin: currentFrame.origin, size: size)
        }

        let usableMinX = visible.minX + min(margin, max(0, (visible.width - size.width) / 2))
        let usableMinY = visible.minY + min(margin, max(0, (visible.height - size.height) / 2))
        let usableMaxX = max(usableMinX, visible.maxX - size.width - min(margin, max(0, (visible.width - size.width) / 2)))
        let usableMaxY = max(usableMinY, visible.maxY - size.height - min(margin, max(0, (visible.height - size.height) / 2)))

        let centeredOrigin = CGPoint(
            x: clamp(visible.minX + (visible.width - size.width) / 2, min: usableMinX, max: usableMaxX).rounded(),
            y: clamp(visible.minY + (visible.height - size.height) / 2, min: usableMinY, max: usableMaxY).rounded()
        )
        return CGRect(origin: centeredOrigin, size: size)
    }

    private static func findCascadedOrigin(
        start: CGPoint,
        minOrigin: CGPoint,
        maxOrigin: CGPoint,
        stepX: CGFloat,
        stepY: CGFloat,
        existingOrigins: [CGPoint]
    ) -> CGPoint {
        let collisionTolerance: CGFloat = 10
        let maxAttempts = 24

        var candidate = start
        var wrapCount = 0

        for _ in 0..<maxAttempts {
            let collides = existingOrigins.contains { existing in
                abs(existing.x - candidate.x) <= collisionTolerance
                    && abs(existing.y - candidate.y) <= collisionTolerance
            }
            if !collides {
                return candidate
            }

            let nextX = candidate.x + stepX
            let nextY = candidate.y + stepY

            if nextX <= maxOrigin.x && nextY <= maxOrigin.y {
                candidate = CGPoint(x: nextX.rounded(), y: nextY.rounded())
            } else {
                wrapCount += 1
                let offsetFactor = CGFloat(wrapCount - 1)
                let wrappedX = clamp(minOrigin.x + (stepX / 2) * offsetFactor, min: minOrigin.x, max: maxOrigin.x).rounded()
                let wrappedY = clamp(minOrigin.y + (stepY / 2) * (offsetFactor / 2), min: minOrigin.y, max: maxOrigin.y).rounded()
                candidate = CGPoint(x: wrappedX, y: wrappedY)
            }
        }

        return candidate
    }

    private static func clamp(_ value: CGFloat, min lower: CGFloat, max upper: CGFloat) -> CGFloat {
        Swift.min(Swift.max(value, lower), upper)
    }

    private static func squaredDistance(from point: CGPoint, to rect: CGRect) -> CGFloat {
        let dx = max(rect.minX - point.x, 0, point.x - rect.maxX)
        let dy = max(rect.minY - point.y, 0, point.y - rect.maxY)
        return dx * dx + dy * dy
    }
}
