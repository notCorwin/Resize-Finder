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
    @Published var isFinderAttached = false
    @Published var launchAtLoginEnabled = false
    @Published var launchAtLoginStatusNote: String?
    @Published var hasCompletedOnboarding: Bool
    @Published var lastResizeEvent: ResizeEvent?
    @Published var resizedCount = 0
    @Published var captureFeedback: CaptureFeedback?
    @Published var saveError: String?
    @Published var primaryScreenVisibleSize: CGSize = .zero

    let configURL: URL
    let monitor: FinderWindowMonitor
    private let logger: Logger
    private var captureFeedbackDismissTask: Task<Void, Never>?
    var onHideToBackground: (() -> Void)?
    var onQuitApp: (() -> Void)?

    init(config: AppConfig, configURL: URL, monitor: FinderWindowMonitor, logger: Logger) {
        self.config = config
        self.configURL = configURL
        self.monitor = monitor
        self.logger = logger
        self.isAccessibilityTrusted = AXHelper.isTrusted(prompt: false)
        self.hasCompletedOnboarding = UserDefaults.standard.bool(forKey: Self.onboardingKey)

        refreshPrimaryScreenSize()
        refreshLaunchAtLoginStatus()

        monitor.onStatusChange = { [weak self] in
            self?.isAccessibilityTrusted = $0.isTrusted
            self?.isFinderAttached = $0.isAttached
        }
        monitor.onResizeEvent = { [weak self] in
            self?.lastResizeEvent = $0
            self?.resizedCount += 1
        }
        monitor.onScreensChange = { [weak self] in self?.refreshPrimaryScreenSize() }
    }

    func refreshPrimaryScreenSize() {
        if let size = AXHelper.currentScreenDescriptors().first?.visibleFrame.size { primaryScreenVisibleSize = size }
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

    func captureFrontmostFinderWindowSize() {
        guard isAccessibilityTrusted else {
            showCaptureFeedback("请先授予辅助功能权限", isSuccess: false)
            return
        }
        guard let captured = monitor.captureFrontmostBrowserWindow() else {
            showCaptureFeedback("未找到已打开的 Finder 浏览器窗口", isSuccess: false)
            return
        }
        let width = max(config.sizing.minWidth, Double(captured.size.width.rounded()))
        let height = max(config.sizing.minHeight, Double(captured.size.height.rounded()))
        applyPreset(width: width, height: height)
        showCaptureFeedback("已读取「\(captured.title)」：\(Int(width)) × \(Int(height))", isSuccess: true)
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

    func applyFileDialogPreset(width: Double, height: Double) {
        var updated = config
        (updated.fileDialogs.useSameSizeAsFinder, updated.fileDialogs.width, updated.fileDialogs.height) = (false, width, height)
        config = updated
    }

    func completeOnboarding(enableLaunchAtLogin: Bool) {
        if enableLaunchAtLogin { setLaunchAtLogin(true) }
        hasCompletedOnboarding = true
        UserDefaults.standard.set(true, forKey: Self.onboardingKey)
        hideToBackground()
    }

    func hideToBackground() { persistConfig(); onHideToBackground?() }
    func quitApp() { persistConfig(); onQuitApp?() }

    private func persistConfig() {
        do { try config.save(to: configURL); saveError = nil }
        catch {
            saveError = error.localizedDescription
            logger.warn("Failed to save config to \(configURL.path): \(error.localizedDescription)")
        }
    }
}
