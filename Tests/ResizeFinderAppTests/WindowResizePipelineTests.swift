import ApplicationServices
import ResizeFinderCore
import Testing
@testable import resize_finder

@MainActor
private final class TestWindow {
    // An opaque identity only. All reads, writes and input events are local.
    let element = AXUIElementCreateApplication(getpid())
    var id: CGWindowID?
    let screen = ScreenDescriptor(
        frame: CGRect(x: 0, y: 0, width: 1710, height: 1112),
        visibleFrame: CGRect(x: 0, y: 44, width: 1710, height: 1008)
    )
    var otherScreens: [ScreenDescriptor] = []
    var frame = CGRect(x: 700, y: 400, width: 860, height: 500)
    var timing = TimingConfig(settleDelayMs: 0, retryCount: 0, retryIntervalMs: 1)
    var writes = [[WindowFrameChange]]()
    var events = [ResizeEvent]()
    var drag: (@MainActor () -> Void)?
    var afterWrite: (() -> Void)?
    var target: CGRect { WindowFramePlanner.targetFrame(for: frame, on: screen, config: .default) }

    func makePipeline(dryRun: Bool = false) -> WindowResizePipeline {
        let access = WindowResizeAccess(
            windowID: { _ in self.id },
            frame: { _ in self.frame },
            screens: { [self.screen] + self.otherScreens },
            canMove: { _ in true },
            isMinimizedOrFullScreen: { _ in false },
            apply: { changes, _ in
                self.writes.append(changes)
                for change in changes {
                    switch change {
                    case .position(let position): self.frame.origin = position
                    case .size(let size): self.frame.size = size
                    }
                }
                self.afterWrite?()
                return true
            },
            mouseDown: { false },
            observeDrag: { handler in
                self.drag = handler
                return { self.drag = nil }
            }
        )
        let pipeline = WindowResizePipeline(kindLabel: "", dryRun: dryRun, logger: Logger(verbose: false), access: access)
        pipeline.configure(
            timing: { self.timing }, isRunning: { true }, isEnabled: { true }, prune: {},
            onResize: { self.events.append($0) }
        )
        return pipeline
    }

    func evaluate() -> CandidateOutcome {
        .matched(title: "Test", frame: frame, isSheet: false) { screen, current in
            WindowFramePlanner.targetFrame(for: current, on: screen, config: .default)
        }
    }
}

@MainActor
@Suite("Window resize pipeline")
struct WindowResizePipelineTests {
    @Test("A late window ID preserves pending and handled state even across a scan")
    func delayedWindowID() async throws {
        for duringResize in [true, false] {
            let window = TestWindow()
            let pipeline = window.makePipeline()
            let job = try #require(pipeline.enqueue(window.element, evaluate: window.evaluate))
            if duringResize {
                window.id = 42
                #expect(pipeline.enqueue(window.element, evaluate: window.evaluate) == nil)
            }
            await job.value
            #expect(window.frame == window.target)
            #expect(window.writes.count == 1)
            #expect(window.events.count == 1)

            window.frame.size.width += 80
            window.id = 42
            let key = pipeline.identityKey(of: window.element)
            pipeline.prune(keeping: [key])
            #expect(pipeline.enqueue(window.element, evaluate: window.evaluate) == nil)
            window.id = nil
            #expect(pipeline.enqueue(window.element, evaluate: window.evaluate) == nil)
            pipeline.handleDestroyed(window.element)
            #expect(pipeline.handled.isEmpty)
            pipeline.reset()
        }
    }

    @Test("A reset or close cannot leave a queued resize behind")
    func cancelPending() async throws {
        for reset in [true, false] {
            let window = TestWindow()
            let pipeline = window.makePipeline()
            let job = try #require(pipeline.enqueue(window.element, evaluate: window.evaluate))
            if reset { pipeline.reset() } else { pipeline.handleDestroyed(window.element) }
            await job.value
            #expect(window.writes.isEmpty)
            #expect(pipeline.handled.isEmpty)
            pipeline.reset()
        }
    }

    @Test("A scan while a new window is still missing from the window list preserves its pending ID")
    func scanDuringCreation() async throws {
        let window = TestWindow()
        window.id = 42
        let pipeline = window.makePipeline()
        let job = try #require(pipeline.enqueue(window.element, evaluate: window.evaluate))
        window.id = nil
        pipeline.prune(keeping: [])
        await job.value
        #expect(window.frame == window.target)
        #expect(window.writes.count == 1)
    }

    @Test("A manual drag cancels corrections and refocusing keeps the user's adjustment")
    func dragCancelsVerification() async {
        let window = TestWindow()
        window.timing.retryCount = 8
        let pipeline = window.makePipeline()
        let manual = window.frame.insetBy(dx: 30, dy: 25)
        window.afterWrite = { [weak window] in
            window?.drag?()
            window?.frame = manual
        }
        await pipeline.enqueue(window.element, evaluate: window.evaluate)?.value
        #expect(window.frame == manual)
        #expect(window.writes.count == 1)
        #expect(window.drag == nil)
        #expect(pipeline.enqueue(window.element, evaluate: window.evaluate) == nil)
    }

    @Test("Wait for layout, then correct a size-only restore without moving the window again")
    func settleAndRestore() async {
        let window = TestWindow()
        window.timing = TimingConfig(settleDelayMs: 1, retryCount: 1, retryIntervalMs: 1)
        let pipeline = window.makePipeline()
        let settled = window.frame.offsetBy(dx: -160, dy: -70)
        var evaluations = 0
        window.afterWrite = { [weak window] in
            if window?.writes.count == 1 { window?.frame.size = settled.size }
        }
        await pipeline.enqueue(window.element) {
            evaluations += 1
            window.frame = settled
            return window.evaluate()
        }?.value
        #expect(evaluations == 2)
        #expect(window.writes.count == 2)
        #expect(window.writes.last == [.size(window.target.size)])
        #expect(window.frame == window.target)
        #expect(window.events.map(\.fromFrame) == [settled])
    }

    @Test("Dry run and already-matching frames have no write side effects")
    func noWrites() async {
        for dryRun in [true, false] {
            let window = TestWindow()
            if !dryRun { window.frame = window.target }
            let pipeline = window.makePipeline(dryRun: dryRun)
            await pipeline.enqueue(window.element, evaluate: window.evaluate)?.value
            #expect(window.writes.isEmpty)
            #expect(window.events.isEmpty)
            #expect(window.drag == nil)
        }
    }

    @Test("An intermediate frame on a different display cannot change the original ratio or position")
    func keepFirstTarget() async {
        let window = TestWindow()
        window.timing.retryCount = 1
        window.otherScreens = [ScreenDescriptor(
            frame: CGRect(x: 1710, y: 0, width: 2560, height: 1440),
            visibleFrame: CGRect(x: 1710, y: 30, width: 2560, height: 1350)
        )]
        let config = AppConfig(sizing: SizingConfig(mode: .ratio), placement: PlacementConfig(alwaysCenter: false))
        let expected = WindowFramePlanner.targetFrame(for: window.frame, on: window.screen, config: config)
        let pipeline = window.makePipeline()
        window.afterWrite = { [weak window] in
            if window?.writes.count == 1 {
                window?.frame = CGRect(x: 2100, y: 250, width: 900, height: 600)
            }
        }
        await pipeline.enqueue(window.element) {
            .matched(title: "Test", frame: window.frame, isSheet: false) { screen, current in
                WindowFramePlanner.targetFrame(for: current, on: screen, config: config)
            }
        }?.value
        #expect(window.frame == expected)
        #expect(window.writes.count == 2)
    }

    @Test("A sheet follows its parent's changing height limit and never sets its position")
    func sheetFollowsParent() async {
        let window = TestWindow()
        window.timing.retryCount = 1
        let pipeline = window.makePipeline()
        window.afterWrite = { [weak window] in
            if window?.writes.count == 1 { window?.frame.origin.y = 300 }
        }
        await pipeline.enqueue(window.element) {
            .matched(title: "Sheet", frame: window.frame, isSheet: true) { screen, current in
                WindowFramePlanner.targetFrameForFileDialog(for: current, isSheet: true, on: screen, config: .default)
            }
        }?.value
        #expect(window.writes == [
            [.size(CGSize(width: 1280, height: 652))],
            [.size(CGSize(width: 1280, height: 752))],
        ])
        #expect(window.frame.origin == CGPoint(x: 700, y: 300))
    }
}
