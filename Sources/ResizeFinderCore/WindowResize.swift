import CoreGraphics

package enum WindowFrameChange: Equatable, Sendable {
    case position(CGPoint)
    case size(CGSize)
}

extension WindowFramePlanner {
    private static func sameOrigin(_ lhs: CGRect, _ rhs: CGRect) -> Bool {
        abs(lhs.origin.x - rhs.origin.x) <= 0.5 && abs(lhs.origin.y - rhs.origin.y) <= 0.5
    }

    // AX coordinates can fall between points on a scaled display. A full point
    // of size difference is still meaningful for an explicitly requested size.
    package static func matches(_ current: CGRect, _ target: CGRect, includingPosition: Bool = true) -> Bool {
        let sameSize = abs(current.width - target.width) <= 0.5 && abs(current.height - target.height) <= 0.5
        return sameSize && (!includingPosition || sameOrigin(current, target))
    }

    package static func changes(
        from current: CGRect, to target: CGRect, on screen: ScreenDescriptor, canMove: Bool
    ) -> [WindowFrameChange] {
        let resize = !matches(current, target, includingPosition: false)
        let move = canMove && !sameOrigin(current, target)
        guard resize else { return move ? [.position(target.origin)] : [] }
        guard move else { return [.size(target.size)] }

        // Move away from a screen edge before requesting a size that would be
        // clamped there. Shrinking first avoids moving an oversized window.
        let fitsAtCurrentOrigin = screen.visibleFrame.contains(CGRect(origin: current.origin, size: target.size))
        let growing = target.width > current.width || target.height > current.height
        if growing && !fitsAtCurrentOrigin {
            return [.position(target.origin), .size(target.size)]
        }
        return [.size(target.size), .position(target.origin)]
    }
}

/// Readiness retries may be numerous. Once a window is writable, only a
/// persistent mismatch warrants another write, even if AX reported success.
package struct WindowResizeVerification {
    package enum Action { case wait, confirm, correct }

    package private(set) var remainingCorrections: Int
    private var lastCorrection: (from: CGRect, target: CGRect)?

    package init(retryCount: Int) {
        remainingCorrections = min(retryCount, 2)
    }

    package mutating func action(
        for actual: CGRect, target: CGRect, canMove: Bool, confirming observed: CGRect? = nil
    ) -> Action {
        guard remainingCorrections > 0, WindowFramePlanner.isReadyFrame(actual) else { return .wait }
        if WindowFramePlanner.matches(actual, target, includingPosition: canMove) {
            // A later restore of the same old frame is a new change.
            lastCorrection = nil
            return .wait
        }

        // A repeated identical result usually means the app enforces a limit.
        if let lastCorrection,
           WindowFramePlanner.matches(lastCorrection.target, target, includingPosition: canMove),
           WindowFramePlanner.matches(lastCorrection.from, actual, includingPosition: canMove) {
            return .wait
        }
        guard let observed else { return .confirm }
        guard WindowFramePlanner.isReadyFrame(observed),
              WindowFramePlanner.matches(observed, actual, includingPosition: canMove) else { return .wait }
        return .correct
    }

    package mutating func recordCorrection(from frame: CGRect, target: CGRect, succeeded: Bool) {
        remainingCorrections -= 1
        lastCorrection = succeeded ? (frame, target) : nil
    }
}
