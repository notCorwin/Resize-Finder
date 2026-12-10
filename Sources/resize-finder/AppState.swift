import AppKit
import Combine
import Foundation
import ResizeFinderCore
import ServiceManagement

@MainActor
final class AppState: ObservableObject {
    private static let onboardingKey = "com.resizefinder.hasCompletedOnboarding"

    @Published var config: AppConfig {
        didSet {
            guard config != oldValue else { return }
            handleConfigChanged()
        }
    }

    @Published var isAccessibilityTrusted: Bool
    @Published var isFinderAttached: Bool = false
    @Published var launchAtLoginEnabled: Bool = false
    @Published var launchAtLoginStatusNote: String?
    @Published var hasCompletedOnboarding: Bool
    @Published var lastResizeEvent: ResizeEvent?
    @Published var resizedCount: Int = 0
    @Published var captureFeedback: String?
    @Published var saveError: String?
    @Published var primaryScreenVisibleSize: CGSize = .zero

    let configURL: URL
    let monitor: FinderWindowMonitor
    private let logger: Logger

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

        monitor.onStatusChange = { [weak self] status in
            guard let self else { return }
            self.isAccessibilityTrusted = status.isTrusted
            self.isFinderAttached = status.isAttached
        }

        monitor.onResizeEvent = { [weak self] event in
            guard let self else { return }
            self.lastResizeEvent = event
            self.resizedCount += 1
        }

        monitor.onScreensChange = { [weak self] in
            self?.refreshPrimaryScreenSize()
        }
    }

    func refreshPrimaryScreenSize() {
        let screens = AXHelper.currentScreenDescriptors()
        if let primary = screens.first {
            primaryScreenVisibleSize = primary.visibleFrame.size
        }
    }

    func refreshLaunchAtLoginStatus() {
        let status = SMAppService.mainApp.status
        switch status {
        case .enabled:
            launchAtLoginEnabled = true
            launchAtLoginStatusNote = nil
        case .requiresApproval:
            launchAtLoginEnabled = true
            launchAtLoginStatusNote = "需要在「系统设置 → 通用 → 登录项」中允许 ResizeFinder。"
        case .notRegistered, .notFound:
            launchAtLoginEnabled = false
            launchAtLoginStatusNote = nil
        @unknown default:
            launchAtLoginEnabled = false
            launchAtLoginStatusNote = nil
        }
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                if SMAppService.mainApp.status != .enabled {
                    try SMAppService.mainApp.register()
                }
            } else {
                if SMAppService.mainApp.status == .enabled || SMAppService.mainApp.status == .requiresApproval {
                    try SMAppService.mainApp.unregister()
                }
            }
            refreshLaunchAtLoginStatus()
        } catch {
            logger.warn("Failed to update launch-at-login setting: \(error.localizedDescription)")
            launchAtLoginStatusNote = "请先将 ResizeFinder.app 放入「应用程序」后再开启开机自启（\(error.localizedDescription)）。"
            refreshLaunchAtLoginStatus()
        }
    }

    func requestAccessibilityPermission() {
        monitor.requestAccessibilityPermission(openSettings: false)
    }

    func openAccessibilitySettings() {
        FinderWindowMonitor.openAccessibilitySettings()
    }

    func captureFrontmostFinderWindowSize() {
        guard isAccessibilityTrusted else {
            captureFeedback = "请先授予辅助功能权限"
            return
        }

        if let captured = monitor.captureFrontmostBrowserWindow() {
            let width = max(config.sizing.minWidth, Double(captured.size.width.rounded()))
            let height = max(config.sizing.minHeight, Double(captured.size.height.rounded()))
            var updated = config
            updated.sizing.mode = .fixed
            updated.sizing.width = width
            updated.sizing.height = height
            config = updated
            captureFeedback = "已读取「\(captured.title)」：\(Int(width)) × \(Int(height))"
        } else {
            captureFeedback = "未找到已打开的 Finder 浏览器窗口"
        }
    }

    func applyPreset(width: Double, height: Double) {
        var updated = config
        updated.sizing.mode = .fixed
        updated.sizing.width = width
        updated.sizing.height = height
        config = updated
        captureFeedback = nil
    }

    func applyFileDialogPreset(width: Double, height: Double) {
        var updated = config
        updated.fileDialogs.useSameSizeAsFinder = false
        updated.fileDialogs.width = width
        updated.fileDialogs.height = height
        config = updated
    }

    func completeOnboarding(enableLaunchAtLogin: Bool) {
        if enableLaunchAtLogin {
            setLaunchAtLogin(true)
        }
        persistConfig()
        hasCompletedOnboarding = true
        UserDefaults.standard.set(true, forKey: Self.onboardingKey)
        onHideToBackground?()
    }

    func hideToBackground() {
        persistConfig()
        onHideToBackground?()
    }

    func quitApp() {
        persistConfig()
        onQuitApp?()
    }

    private func handleConfigChanged() {
        monitor.updateConfig(config)
        persistConfig()
    }

    private func persistConfig() {
        do {
            try config.save(to: configURL)
            saveError = nil
        } catch {
            saveError = error.localizedDescription
            logger.warn("Failed to save config to \(configURL.path): \(error.localizedDescription)")
        }
    }
}
