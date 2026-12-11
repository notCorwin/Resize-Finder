import CoreGraphics
import Foundation

/// Display bounds in Quartz/Accessibility global coordinates (origin at primary top-left, Y downward).
public struct ScreenDescriptor: Sendable, Equatable {
    public let frame, visibleFrame: CGRect
    public init(frame: CGRect, visibleFrame: CGRect) {
        self.frame = frame
        self.visibleFrame = visibleFrame
    }
}

public enum CoordinateConverter {
    public static func appKitToQuartz(rect: CGRect, primaryScreenHeight: CGFloat) -> CGRect {
        CGRect(x: rect.origin.x, y: primaryScreenHeight - rect.maxY, width: rect.width, height: rect.height)
    }
}

public enum WindowFramePlanner {
    public static func selectScreen(for windowFrame: CGRect, screens: [ScreenDescriptor]) -> ScreenDescriptor? {
        guard !screens.isEmpty else { return nil }
        if let best = screens.compactMap({ s -> (ScreenDescriptor, CGFloat)? in
            let hit = windowFrame.intersection(s.frame)
            return (!hit.isNull && !hit.isEmpty) ? (s, hit.width * hit.height) : nil
        }).max(by: { $0.1 < $1.1 }) {
            return best.0
        }
        let center = CGPoint(x: windowFrame.midX, y: windowFrame.midY)
        return screens.first { $0.frame.contains(center) }
            ?? screens.min { squaredDistance(from: center, to: $0.frame) < squaredDistance(from: center, to: $1.frame) }
    }

    public static func targetSize(on screen: ScreenDescriptor, config: AppConfig) -> CGSize {
        let v = screen.visibleFrame, fixed = config.sizing.mode == .fixed
        return clampedSize(
            rawWidth: fixed ? CGFloat(config.sizing.width) : v.width * CGFloat(config.sizing.widthRatio),
            rawHeight: fixed ? CGFloat(config.sizing.height) : v.height * CGFloat(config.sizing.heightRatio),
            on: screen, config: config
        )
    }

    public static func targetFrame(
        for currentFrame: CGRect, on screen: ScreenDescriptor, config: AppConfig
    ) -> CGRect {
        let size = targetSize(on: screen, config: config)
        let b = originBounds(for: size, on: screen)

        if config.placement.alwaysCenter {
            return CGRect(origin: b.center, size: size)
        }
        let origin = CGPoint(
            x: clamp(currentFrame.origin.x, b.min.x, b.max.x).rounded(),
            y: clamp(currentFrame.origin.y, b.min.y, b.max.y).rounded()
        )
        return CGRect(origin: origin, size: size)
    }

    public static func targetSizeForFileDialog(on screen: ScreenDescriptor, config: AppConfig) -> CGSize {
        config.fileDialogs.useSameSizeAsFinder
            ? targetSize(on: screen, config: config)
            : clampedSize(rawWidth: CGFloat(config.fileDialogs.width), rawHeight: CGFloat(config.fileDialogs.height), on: screen, config: config)
    }

    public static func targetFrameForFileDialog(
        for currentFrame: CGRect, isSheet: Bool, on screen: ScreenDescriptor, config: AppConfig
    ) -> CGRect {
        var size = targetSizeForFileDialog(on: screen, config: config)
        if isSheet {
            let remaining = screen.visibleFrame.maxY - currentFrame.origin.y
            if remaining > 0 {
                size.height = clamp(size.height, min(CGFloat(config.sizing.minHeight), remaining), remaining).rounded()
            }
            return CGRect(origin: currentFrame.origin, size: size)
        }
        return CGRect(origin: originBounds(for: size, on: screen).center, size: size)
    }

    private static func clampedSize(rawWidth: CGFloat, rawHeight: CGFloat, on screen: ScreenDescriptor, config: AppConfig) -> CGSize {
        let v = screen.visibleFrame
        let maxW = max(1, v.width), maxH = max(1, v.height)
        return CGSize(
            width: clamp(rawWidth, min(CGFloat(config.sizing.minWidth), maxW), maxW).rounded(),
            height: clamp(rawHeight, min(CGFloat(config.sizing.minHeight), maxH), maxH).rounded()
        )
    }

    private static func originBounds(for size: CGSize, on screen: ScreenDescriptor) -> (min: CGPoint, max: CGPoint, center: CGPoint) {
        let v = screen.visibleFrame
        let lo = CGPoint(x: v.minX, y: v.minY)
        let hi = CGPoint(x: max(lo.x, v.maxX - size.width), y: max(lo.y, v.maxY - size.height))
        let center = CGPoint(
            x: clamp(v.minX + (v.width - size.width) / 2, lo.x, hi.x).rounded(),
            y: clamp(v.minY + (v.height - size.height) / 2, lo.y, hi.y).rounded()
        )
        return (lo, hi, center)
    }

    private static func clamp(_ value: CGFloat, _ lower: CGFloat, _ upper: CGFloat) -> CGFloat { Swift.min(Swift.max(value, lower), upper) }

    private static func squaredDistance(from p: CGPoint, to r: CGRect) -> CGFloat {
        let dx = max(r.minX - p.x, 0, p.x - r.maxX), dy = max(r.minY - p.y, 0, p.y - r.maxY)
        return dx * dx + dy * dy
    }
}
