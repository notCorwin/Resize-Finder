import CoreGraphics
import Testing
@testable import ResizeFinderCore

@Suite("Window resizing")
struct WindowResizeTests {
    private let screen = ScreenDescriptor(
        frame: CGRect(x: 0, y: 0, width: 1710, height: 1112),
        visibleFrame: CGRect(x: 0, y: 44, width: 1710, height: 1008)
    )
    private let target = CGRect(x: 215, y: 138, width: 1280, height: 820)
    private let original = CGRect(x: 700, y: 400, width: 860, height: 500)

    @Test("A match is a no-op and a single differing attribute causes just one write")
    func minimalChanges() {
        let moved = target.offsetBy(dx: 30, dy: -10)
        let resized = CGRect(origin: target.origin, size: original.size)
        #expect(WindowFramePlanner.changes(from: target, to: target, on: screen, canMove: true).isEmpty)
        #expect(WindowFramePlanner.changes(from: moved, to: target, on: screen, canMove: true) == [.position(target.origin)])
        #expect(WindowFramePlanner.changes(from: resized, to: target, on: screen, canMove: true) == [.size(target.size)])
    }

    @Test("A one-point sizing error is corrected, but a fractional display offset is tolerated")
    func sizePrecision() {
        var frame = target.offsetBy(dx: 0.5, dy: -0.5)
        frame.size.height -= 0.5
        #expect(WindowFramePlanner.changes(from: frame, to: target, on: screen, canMove: true).isEmpty)
        frame.size.height -= 0.5
        #expect(WindowFramePlanner.changes(from: frame, to: target, on: screen, canMove: true) == [.size(target.size)])
    }

    @Test("Move before growing near an edge, even if one dimension is shrinking")
    func moveBeforeGrowth() {
        let narrowTall = CGRect(x: 780, y: 50, width: 820, height: 1000)
        let wideShort = CGRect(x: 10, y: 500, width: 1500, height: 540)
        for frame in [original, narrowTall, wideShort] {
            let changes = WindowFramePlanner.changes(from: frame, to: target, on: screen, canMove: true)
            #expect(changes == [.position(target.origin), .size(target.size)])
        }
    }

    @Test("Shrink before moving, without setting the position twice")
    func shrinkBeforeMoving() {
        let changes = WindowFramePlanner.changes(from: screen.visibleFrame, to: target, on: screen, canMove: true)
        #expect(changes == [.size(target.size), .position(target.origin)])
    }

    @Test("Sheets and unmovable windows ignore position changes")
    func sizeOnly() {
        let moved = target.offsetBy(dx: 80, dy: 10)
        #expect(WindowFramePlanner.changes(from: moved, to: target, on: screen, canMove: false).isEmpty)
        #expect(WindowFramePlanner.changes(from: original, to: target, on: screen, canMove: false) == [.size(target.size)])
        var check = WindowResizeVerification(retryCount: 8)
        #expect(check.action(for: moved, target: target, canMove: false) == .wait)
        #expect(check.action(for: original, target: target, canMove: false, confirming: original.offsetBy(dx: 5, dy: 0)) == .correct)
    }

    @Test("Delayed writes, intermediate animation frames and placeholder frames do not cause a correction")
    func waitForStableMismatch() {
        var check = WindowResizeVerification(retryCount: 8)
        let intermediate = CGRect(origin: target.origin, size: original.size)
        #expect(check.action(for: .zero, target: target, canMove: true) == .wait)
        #expect(check.action(for: original, target: target, canMove: true) == .confirm)
        #expect(check.action(for: intermediate, target: target, canMove: true, confirming: original) == .wait)
        #expect(check.action(for: target, target: target, canMove: true, confirming: intermediate) == .wait)
        #expect(check.action(for: original, target: target, canMove: true, confirming: .null) == .wait)
        #expect(check.remainingCorrections == 2)
    }

    @Test("Stop on repeated clamping and allow a new Finder restore after success")
    func repeatedMismatch() {
        var check = WindowResizeVerification(retryCount: 8)
        #expect(check.action(for: original, target: target, canMove: true, confirming: original) == .correct)
        check.recordCorrection(from: original, target: target, succeeded: true)
        #expect(check.action(for: original, target: target, canMove: true) == .wait)
        #expect(check.action(for: target, target: target, canMove: true) == .wait)
        #expect(check.action(for: original, target: target, canMove: true, confirming: original) == .correct)
        check.recordCorrection(from: original, target: target, succeeded: true)
        #expect(check.action(for: target.insetBy(dx: 24, dy: 8), target: target, canMove: true) == .wait)
    }

    @Test("Transient AX failures can retry, but readiness retries never multiply the write budget")
    func failedWrites() {
        for count in [0, 1, 8, 100] {
            var check = WindowResizeVerification(retryCount: count)
            for _ in 0..<min(count, 2) {
                #expect(check.action(for: original, target: target, canMove: true, confirming: original) == .correct)
                check.recordCorrection(from: original, target: target, succeeded: false)
            }
            #expect(check.remainingCorrections == 0)
            #expect(check.action(for: original, target: target, canMove: true) == .wait)
        }
    }
}
