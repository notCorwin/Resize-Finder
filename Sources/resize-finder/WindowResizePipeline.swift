import AppKit
import ApplicationServices
import ResizeFinderCore
import WindowAccess

/// The window server and input APIs used while a window is opening.
@MainActor
struct WindowResizeAccess {
    var windowID: (AXUIElement) -> CGWindowID? = AXWindow.windowID
    var frame: (AXUIElement) -> CGRect? = AXWindow.frame
    var screens: () -> [ScreenDescriptor] = { AXHelper.currentScreenDescriptors() }
    var canMove: (AXUIElement) -> Bool = { AXWindow.isAttributeSettable(kAXPositionAttribute, of: $0) }
    var isMinimizedOrFullScreen: (AXUIElement) -> Bool = {
        AXWindow.boolAttribute(kAXMinimizedAttribute, of: $0) == true || AXWindow.boolAttribute("AXFullScreen", of: $0) == true
    }
    var apply: ([WindowFrameChange], AXUIElement) -> Bool = AXHelper.apply
    var mouseDown: () -> Bool = { NSEvent.pressedMouseButtons != 0 }
    var observeDrag: (@escaping @MainActor () -> Void) -> (() -> Void)? = { handler in
        guard let token = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDragged, handler: { _ in
            MainActor.assumeIsolated { handler() }
        }) else { return nil }
        return { NSEvent.removeMonitor(token) }
    }
}

enum CandidateOutcome {
    case ignored(title: String?, reason: String, transient: Bool, rememberIgnored: Bool)
    case matched(title: String, frame: CGRect?, isSheet: Bool, targetFrame: (ScreenDescriptor, CGRect) -> CGRect)
}

@MainActor
final class WindowResizePipeline {
    private final class PendingWindow {
        let element: AXUIElement
        var key: UInt64
        var task: Task<Void, Never>?
        var isMatched = false

        init(element: AXUIElement, key: UInt64) {
            self.element = element
            self.key = key
        }
    }

    private let kindLabel: String
    private let dryRun: Bool
    private let logger: Logger
    private var timingProvider: () -> TimingConfig = { .default }
    private var isRunning: () -> Bool = { false }
    private var isEnabled: () -> Bool = { false }
    private var pruneHandler: () -> Void = {}
    private var onResize: (ResizeEvent) -> Void = { _ in }

    var handled = Set<UInt64>(), ignored = Set<UInt64>()
    private var pending: [UInt64: PendingWindow] = [:]
    private var resolvedKeys: [AXUIElement: UInt64] = [:]
    private let access: WindowResizeAccess
    private var stopObservingDrag: (() -> Void)?
    private var pendingPruneWorkItem: DispatchWorkItem?

    init(kindLabel: String, dryRun: Bool, logger: Logger, access: WindowResizeAccess = WindowResizeAccess()) {
        (self.kindLabel, self.dryRun, self.logger, self.access) = (kindLabel, dryRun, logger, access)
    }

    func configure(
        timing: @escaping () -> TimingConfig, isRunning: @escaping () -> Bool, isEnabled: @escaping () -> Bool,
        prune: @escaping () -> Void, onResize: @escaping (ResizeEvent) -> Void
    ) {
        (self.timingProvider, self.isRunning, self.isEnabled, self.pruneHandler, self.onResize) =
            (timing, isRunning, isEnabled, prune, onResize)
    }

    func reset() {
        pendingPruneWorkItem?.cancel(); pendingPruneWorkItem = nil
        for job in pending.values { job.task?.cancel() }
        pending.removeAll()
        resolvedKeys.removeAll()
        removeDragMonitorIfIdle()
        handled.removeAll(); ignored.removeAll()
    }

    func prune(keeping liveKeys: Set<UInt64>) {
        // A creation notification can precede both AXWindows and the CG list.
        // Keep the identity of a window still waiting for its first usable frame.
        let retained = liveKeys.union(pending.keys.filter { !handled.contains($0) })
        for job in pending.values where !retained.contains(job.key) {
            job.task?.cancel()
        }
        handled.formIntersection(liveKeys)
        ignored.formIntersection(liveKeys)
        resolvedKeys = resolvedKeys.filter { retained.contains($0.value) }
    }

    func schedulePrune() {
        pendingPruneWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.pruneHandler() } }
        pendingPruneWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: item)
    }

    func handleDestroyed(_ element: AXUIElement) {
        // After destruction the window server ID may no longer be readable.
        let key = resolvedKeys.removeValue(forKey: element) ?? UInt64(CFHash(element))
        pending.removeValue(forKey: key)?.task?.cancel()
        handled.remove(key); ignored.remove(key)
        schedulePrune()
    }

    func identityKey(of element: AXUIElement) -> UInt64 {
        let fallback = UInt64(CFHash(element))
        guard let id = access.windowID(element) else { return resolvedKeys[element] ?? fallback }
        let key = AXHelper.windowIdentityKey(forWindowID: id)
        // Finder can publish the CGWindowID even after resizing has finished.
        // Promote the provisional identity before any scan or pruning decision.
        if resolvedKeys.updateValue(key, forKey: element) == nil {
            if handled.remove(fallback) != nil { handled.insert(key) }
            if ignored.remove(fallback) != nil { ignored.insert(key) }
            if let job = pending.removeValue(forKey: fallback) {
                if pending[key] == nil {
                    job.key = key
                    pending[key] = job
                } else {
                    job.task?.cancel()
                }
            }
        }
        return key
    }

    @discardableResult
    func enqueue(_ element: AXUIElement, evaluate: @escaping @MainActor () -> CandidateOutcome) -> Task<Void, Never>? {
        let key = identityKey(of: element)
        guard !handled.contains(key), !ignored.contains(key), pending[key] == nil else { return nil }

        let job = PendingWindow(element: element, key: key)
        pending[key] = job
        job.task = Task { [weak self, weak job] in
            guard let self, let job else { return }
            defer {
                if self.pending[job.key] === job {
                    self.pending.removeValue(forKey: job.key)
                    if job.isMatched { self.schedulePrune() }
                }
                self.removeDragMonitorIfIdle()
            }
            try? await self.process(job, evaluate: evaluate)
        }
        return job.task
    }

    private func process(_ job: PendingWindow, evaluate: @MainActor () -> CandidateOutcome) async throws {
        let timing = timingProvider()
        let retries = WindowResizeRetryPolicy.effectiveRetryCount(configured: timing.retryCount)
        let element = job.element
        var previous = timing.settleDelayMs > 0 && isEnabled() ? access.frame(element) : nil

        for attempt in 0...retries {
            let delay = attempt == 0 ? timing.settleDelayMs
                : WindowResizeRetryPolicy.retryDelayMs(attempt: attempt - 1, baseIntervalMs: timing.retryIntervalMs)
            try await Task.sleep(for: .milliseconds(delay))
            guard isRunning(), !Task.isCancelled else { return }

            let key = identityKey(of: element)
            guard pending[key] === job, !handled.contains(key), !ignored.contains(key) else { return }
            guard isEnabled() else { handled.insert(job.key); return }

            switch evaluate() {
            case .ignored(let title, let reason, let transient, let rememberIgnored):
                if transient && attempt < retries {
                    logger.debug("Retrying \(kindLabel)classification (attempt \(attempt + 1)/\(retries)): \(reason)")
                    continue
                }
                if rememberIgnored && !transient { ignored.insert(job.key) }
                logger.debug("Ignored \(kindLabel)'\(title ?? "")': \(reason)")
                return

            case .matched(let title, let frame, let isSheet, let computeTarget):
                guard let frame, WindowFramePlanner.isReadyFrame(frame) else {
                    previous = nil
                    continue
                }

                if !dryRun {
                    job.isMatched = true
                    installDragMonitorIfNeeded()
                    if access.mouseDown() {
                        if attempt == retries { handled.insert(job.key) }
                        previous = frame
                        continue
                    }
                }

                // Sample across the existing settle interval. Wait longer only
                // if a frame was missing or the app is still laying it out.
                if attempt < retries, timing.settleDelayMs > 0 {
                    guard let last = previous, WindowFramePlanner.matches(last, frame) else {
                        previous = frame
                        continue
                    }
                }
                guard let screen = WindowFramePlanner.selectScreen(for: frame, screens: access.screens()) else { continue }
                let target = computeTarget(screen, frame)
                handled.insert(job.key)
                if dryRun {
                    logger.info("[DRY-RUN] Would resize \(kindLabel)'\(title)' from \(AXHelper.formatRect(frame)) -> \(AXHelper.formatRect(target))")
                    return
                }

                try await resizeAndVerify(
                    element, title: title, initial: frame, target: target, screen: screen, isSheet: isSheet,
                    computeTarget: computeTarget, timing: timing
                )
                return
            }
        }
    }

    private func resizeAndVerify(
        _ element: AXUIElement, title: String, initial: CGRect, target: CGRect, screen: ScreenDescriptor,
        isSheet: Bool, computeTarget: (ScreenDescriptor, CGRect) -> CGRect, timing: TimingConfig
    ) async throws {
        var verification = WindowResizeVerification(retryCount: timing.retryCount)
        var expected = target
        var canMove = !isSheet && access.canMove(element)
        var didWrite = false

        func apply(from current: CGRect) -> Bool {
            let changes = WindowFramePlanner.changes(from: current, to: expected, on: screen, canMove: canMove)
            guard !changes.isEmpty else { return true }
            didWrite = true
            let succeeded = access.apply(changes, element)
            if !succeeded { logger.debug("AX write failed for \(kindLabel)'\(title)'. Checking the resulting frame.") }
            return succeeded
        }

        func canContinue() -> Bool {
            !Task.isCancelled && isRunning() && isEnabled() && !access.mouseDown()
                && !access.isMinimizedOrFullScreen(element)
        }

        _ = apply(from: initial)
        let start = ContinuousClock.now
        for offset in [80, 220, 500, 1000] {
            guard verification.remainingCorrections > 0 else { break }
            try await Task.sleep(until: start + .milliseconds(offset), clock: .continuous)
            guard canContinue() else { return }
            guard let observed = access.frame(element), WindowFramePlanner.isReadyFrame(observed) else { continue }

            // Pin a standalone window's target to its original display and origin.
            // A sheet's available height follows the position of its parent.
            if isSheet { expected = computeTarget(screen, observed) }
            canMove = !isSheet && access.canMove(element)
            guard verification.action(for: observed, target: expected, canMove: canMove) == .confirm else { continue }

            try await Task.sleep(for: .milliseconds(max(16, min(80, timing.settleDelayMs))))
            guard canContinue() else { return }
            guard let confirmed = access.frame(element), WindowFramePlanner.isReadyFrame(confirmed) else { continue }
            if isSheet { expected = computeTarget(screen, confirmed) }
            guard verification.action(for: confirmed, target: expected, canMove: canMove, confirming: observed) == .correct else { continue }
            guard access.screens().contains(screen) else { return }
            logger.debug("Correcting persistent \(kindLabel)frame mismatch for '\(title)' from \(AXHelper.formatRect(confirmed)) -> \(AXHelper.formatRect(expected)).")
            let succeeded = apply(from: confirmed)
            verification.recordCorrection(from: confirmed, target: expected, succeeded: succeeded)
        }

        guard didWrite, let actual = access.frame(element), WindowFramePlanner.isReadyFrame(actual) else { return }
        if !WindowFramePlanner.matches(actual, expected, includingPosition: canMove) {
            logger.warn("Final \(kindLabel)frame for '\(title)' is \(AXHelper.formatRect(actual)) (target \(AXHelper.formatRect(expected))).")
        } else {
            logger.info("Resized \(kindLabel)'\(title)' from \(AXHelper.formatRect(initial)) -> \(AXHelper.formatRect(actual))")
        }
        if !WindowFramePlanner.matches(initial, actual) {
            onResize(ResizeEvent(title: title, fromFrame: initial, toFrame: actual, timestamp: Date()))
        }
    }

    private func installDragMonitorIfNeeded() {
        guard stopObservingDrag == nil else { return }
        stopObservingDrag = access.observeDrag { [weak self] in
            guard let self else { return }
            for job in self.pending.values where job.isMatched {
                self.handled.insert(job.key)
                job.task?.cancel()
            }
        }
    }

    private func removeDragMonitorIfIdle() {
        guard !pending.values.contains(where: \.isMatched) else { return }
        stopObservingDrag?()
        stopObservingDrag = nil
    }
}
