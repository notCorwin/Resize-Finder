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
        for currentFrame: CGRect, on screen: ScreenDescriptor, existingWindowFrames: [CGRect], config: AppConfig
    ) -> CGRect {
        let size = targetSize(on: screen, config: config)
        let b = usableOriginBounds(for: size, on: screen, margin: CGFloat(config.placement.screenMargin))

        switch config.placement.mode {
        case .center:
            return CGRect(origin: b.center, size: size)
        case .keepOrigin:
            let origin = CGPoint(x: clamp(currentFrame.origin.x, b.min.x, b.max.x).rounded(), y: clamp(currentFrame.origin.y, b.min.y, b.max.y).rounded())
            return CGRect(origin: origin, size: size)
        case .cascade:
            let stepX = CGFloat(config.placement.cascadeOffsetX), stepY = CGFloat(config.placement.cascadeOffsetY)
            guard stepX != 0 || stepY != 0 else { return CGRect(origin: b.center, size: size) }
            let origins = existingWindowFrames
                .filter { screen.frame.contains(CGPoint(x: $0.midX, y: $0.midY)) || !$0.intersection(screen.frame).isEmpty }
                .map(\.origin)
            let origin = findCascadedOrigin(
                start: b.center,
                minOrigin: CGPoint(x: b.min.x.rounded(), y: b.min.y.rounded()),
                maxOrigin: CGPoint(x: b.max.x.rounded(), y: b.max.y.rounded()),
                stepX: stepX, stepY: stepY, existingOrigins: origins
            )
            return CGRect(origin: origin, size: size)
        }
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
        let margin = CGFloat(config.placement.screenMargin)
        if isSheet {
            let remaining = screen.visibleFrame.maxY - margin - currentFrame.origin.y
            if remaining > 0 {
                size.height = clamp(size.height, min(CGFloat(config.sizing.minHeight), remaining), remaining).rounded()
            }
            return CGRect(origin: currentFrame.origin, size: size)
        }
        return CGRect(origin: usableOriginBounds(for: size, on: screen, margin: margin).center, size: size)
    }

    private static func clampedSize(rawWidth: CGFloat, rawHeight: CGFloat, on screen: ScreenDescriptor, config: AppConfig) -> CGSize {
        let v = screen.visibleFrame, margin = CGFloat(config.placement.screenMargin)
        let maxW = max(1, v.width - margin * 2), maxH = max(1, v.height - margin * 2)
        return CGSize(
            width: clamp(rawWidth, min(CGFloat(config.sizing.minWidth), maxW), maxW).rounded(),
            height: clamp(rawHeight, min(CGFloat(config.sizing.minHeight), maxH), maxH).rounded()
        )
    }

    private static func usableOriginBounds(for size: CGSize, on screen: ScreenDescriptor, margin: CGFloat) -> (min: CGPoint, max: CGPoint, center: CGPoint) {
        let v = screen.visibleFrame
        let padX = min(margin, max(0, (v.width - size.width) / 2))
        let padY = min(margin, max(0, (v.height - size.height) / 2))
        let lo = CGPoint(x: v.minX + padX, y: v.minY + padY)
        let hi = CGPoint(x: max(lo.x, v.maxX - size.width - padX), y: max(lo.y, v.maxY - size.height - padY))
        let center = CGPoint(x: clamp(v.minX + (v.width - size.width) / 2, lo.x, hi.x).rounded(), y: clamp(v.minY + (v.height - size.height) / 2, lo.y, hi.y).rounded())
        return (lo, hi, center)
    }

    private static func findCascadedOrigin(
        start: CGPoint, minOrigin: CGPoint, maxOrigin: CGPoint, stepX: CGFloat, stepY: CGFloat, existingOrigins: [CGPoint]
    ) -> CGPoint {
        var candidate = start, wrapCount = 0
        for _ in 0..<24 {
            if !existingOrigins.contains(where: { abs($0.x - candidate.x) <= 10 && abs($0.y - candidate.y) <= 10 }) { return candidate }
            let nx = candidate.x + stepX, ny = candidate.y + stepY
            if nx <= maxOrigin.x && ny <= maxOrigin.y {
                candidate = CGPoint(x: nx.rounded(), y: ny.rounded())
            } else {
                wrapCount += 1
                let f = CGFloat(wrapCount - 1)
                candidate = CGPoint(
                    x: clamp(minOrigin.x + (stepX / 2) * f, minOrigin.x, maxOrigin.x).rounded(),
                    y: clamp(minOrigin.y + (stepY / 2) * (f / 2), minOrigin.y, maxOrigin.y).rounded()
                )
            }
        }
        return candidate
    }

    private static func clamp(_ value: CGFloat, _ lower: CGFloat, _ upper: CGFloat) -> CGFloat { Swift.min(Swift.max(value, lower), upper) }

    private static func squaredDistance(from p: CGPoint, to r: CGRect) -> CGFloat {
        let dx = max(r.minX - p.x, 0, p.x - r.maxX), dy = max(r.minY - p.y, 0, p.y - r.maxY)
        return dx * dx + dy * dy
    }
}
