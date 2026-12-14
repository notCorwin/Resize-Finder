import AppKit
import Combine
import Foundation
import ResizeFinderCore
import ServiceManagement

struct CaptureFeedback: Equatable, Sendable {
    let id = UUID()
    let message: String
    let isSuccess: Bool
}

struct OpenFinderWindowGroup: Identifiable, Equatable {
    struct Size: Hashable {
        let width: Int
        let height: Int
    }

    let size: Size
    private let firstTitle: String
    private(set) var count = 1

    var id: Size { size }
    var title: String { count == 1 ? firstTitle : "\(firstTitle) 等 \(count) 个窗口" }

    static func grouped(_ windows: [OpenFinderWindow]) -> [Self] {
        var groups: [Self] = []
        var indices: [Size: Int] = [:]
        for window in windows {
            let size = Size(width: window.width, height: window.height)
            if let index = indices[size] {
                groups[index].count += 1
            } else {
                indices[size] = groups.count
                groups.append(Self(size: size, firstTitle: window.title))
            }
        }
        return groups
    }
}

@MainActor
final class AppState: ObservableObject {
    private static let onboardingKey = "com.resizefinder.hasCompletedOnboarding"

    @Published var config: AppConfig {
        didSet {
            guard config != oldValue else { return }
            monitor.updateConfig(config)
            persistConfig()
        }
    }

    @Published var isAccessibilityTrusted: Bool
    @Published var launchAtLoginEnabled = false
    @Published var launchAtLoginStatusNote: String?
    @Published var hasCompletedOnboarding: Bool
    @Published var captureFeedback: CaptureFeedback?
    @Published private(set) var openFinderWindowGroups: [OpenFinderWindowGroup] = []
    @Published var saveError: String?

    let configURL: URL
    let monitor: FinderWindowMonitor
    private let logger: Logger
    private var captureFeedbackDismissTask: Task<Void, Never>?
    private var isMainWindowVisible = false
    private var openWindowsPollTimer: Timer?
    var onCommitPendingEdits: (() -> Void)?
    var onHideToBackground: (() -> Void)?
    var onQuitApp: (() -> Void)?

    init(config: AppConfig, configURL: URL, monitor: FinderWindowMonitor, logger: Logger) {
        self.config = config
        self.configURL = configURL
        self.monitor = monitor
        self.logger = logger
        self.isAccessibilityTrusted = AXHelper.isTrusted(prompt: false)
        self.hasCompletedOnboarding = UserDefaults.standard.bool(forKey: Self.onboardingKey)

        refreshLaunchAtLoginStatus()

        monitor.onStatusChange = { [weak self] in
            self?.isAccessibilityTrusted = $0.isTrusted
            self?.refreshOpenFinderWindowsIfVisible()
        }
        monitor.onResizeEvent = { [weak self] _ in self?.refreshOpenFinderWindowsIfVisible() }
        monitor.onWindowsChanged = { [weak self] in self?.refreshOpenFinderWindowsIfVisible() }
    }

    func refreshLaunchAtLoginStatus() {
        let status = SMAppService.mainApp.status
        launchAtLoginEnabled = (status == .enabled || status == .requiresApproval)
        launchAtLoginStatusNote = (status == .requiresApproval) ? "需要在「系统设置 → 通用 → 登录项」中允许 Resize Finder。" : nil
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        let status = SMAppService.mainApp.status
        do {
            if enabled && status != .enabled { try SMAppService.mainApp.register() }
            else if !enabled && (status == .enabled || status == .requiresApproval) { try SMAppService.mainApp.unregister() }
        } catch {
            logger.warn("Failed to update launch-at-login setting: \(error.localizedDescription)")
            launchAtLoginStatusNote = "请先将 Resize Finder.app 放入「应用程序」后再开启开机自启（\(error.localizedDescription)）。"
            return
        }
        refreshLaunchAtLoginStatus()
    }

    func requestAccessibilityPermission() { monitor.requestAccessibilityPermission(openSettings: false) }
    func openAccessibilitySettings() { FinderWindowMonitor.openAccessibilitySettings() }

    func isDefaultFinderSize(in mode: SizingMode) -> Bool {
        let sizing = config.sizing
        let defaults = SizingConfig.default
        switch mode {
        case .fixed:
            return sizing.width.rounded() == defaults.width && sizing.height.rounded() == defaults.height
        case .ratio:
            return sizing.widthRatio == defaults.widthRatio && sizing.heightRatio == defaults.heightRatio
        }
    }

    func setMainWindowVisible(_ visible: Bool) {
        isMainWindowVisible = visible
        openWindowsPollTimer?.invalidate()
        openWindowsPollTimer = nil
        guard visible else { return }
        refreshOpenFinderWindows()
        openWindowsPollTimer = Timer.scheduledTimer(withTimeInterval: 0.45, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshOpenFinderWindowsIfVisible() }
        }
    }

    private func refreshOpenFinderWindows() {
        let groups = OpenFinderWindowGroup.grouped(monitor.listOpenBrowserWindows())
        if groups != openFinderWindowGroups { openFinderWindowGroups = groups }
    }

    private func refreshOpenFinderWindowsIfVisible() {
        guard isMainWindowVisible else { return }
        refreshOpenFinderWindows()
    }

    func applyOpenFinderWindowGroup(_ group: OpenFinderWindowGroup) {
        let width = min(max(Double(group.size.width), config.sizing.minWidth), 4096)
        let height = min(max(Double(group.size.height), config.sizing.minHeight), 2560)
        applyPreset(width: width, height: height)
        showCaptureFeedback("已应用「\(group.title)」：\(Int(width)) × \(Int(height))", isSuccess: true)
    }

    func resetFinderSize(in mode: SizingMode) {
        let defaults = SizingConfig.default
        switch mode {
        case .fixed:
            applyPreset(width: defaults.width, height: defaults.height)
        case .ratio:
            var updated = config
            (updated.sizing.widthRatio, updated.sizing.heightRatio) = (defaults.widthRatio, defaults.heightRatio)
            config = updated
            dismissCaptureFeedback()
        }
    }

    func dismissCaptureFeedback() {
        captureFeedbackDismissTask?.cancel()
        captureFeedbackDismissTask = nil
        captureFeedback = nil
    }

    private func showCaptureFeedback(_ message: String, isSuccess: Bool) {
        let feedback = CaptureFeedback(message: message, isSuccess: isSuccess)
        captureFeedback = feedback
        captureFeedbackDismissTask?.cancel()
        captureFeedbackDismissTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            if self?.captureFeedback?.id == feedback.id {
                self?.captureFeedback = nil
            }
        }
    }

    func applyPreset(width: Double, height: Double) {
        var updated = config
        (updated.sizing.mode, updated.sizing.width, updated.sizing.height) = (.fixed, width, height)
        config = updated
        dismissCaptureFeedback()
    }

    func completeOnboarding(enableLaunchAtLogin: Bool) {
        onCommitPendingEdits?()
        if enableLaunchAtLogin { setLaunchAtLogin(true) }
        hasCompletedOnboarding = true
        UserDefaults.standard.set(true, forKey: Self.onboardingKey)
        hideToBackground()
    }

    func hideToBackground() { onCommitPendingEdits?(); persistConfig(); onHideToBackground?() }
    func quitApp() { onCommitPendingEdits?(); persistConfig(); onQuitApp?() }

    private func persistConfig() {
        do { try config.save(to: configURL); saveError = nil }
        catch {
            saveError = error.localizedDescription
            logger.warn("Failed to save config to \(configURL.path): \(error.localizedDescription)")
        }
    }
}
