import ResizeFinderCore
import SwiftUI

struct MainAppView: View {
    @ObservedObject var state: AppState

    var body: some View {
        Group {
            if state.hasCompletedOnboarding {
                SettingsView(state: state)
            } else {
                OnboardingView(state: state)
            }
        }
        .frame(minWidth: 460, maxWidth: .infinity, minHeight: 420, maxHeight: .infinity)
    }
}

// MARK: - Onboarding View

private struct OnboardingView: View {
    @ObservedObject var state: AppState
    @State private var wantLaunchAtLogin = true

    private let presets: [(label: String, width: Double, height: Double)] = [
        ("紧凑 1100×720", 1100, 720),
        ("标准 1280×820", 1280, 820),
        ("宽屏 1440×900", 1440, 900),
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
            // Header
            HStack(spacing: 14) {
                AppBadgeIcon()
                VStack(alignment: .leading, spacing: 3) {
                    Text("欢迎使用 Resize Finder")
                        .font(.title2.weight(.semibold))
                    Text("自动统一新打开 Finder 窗口的尺寸与位置，设置完成后静默在后台运行。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.bottom, 2)

            // Step 1: Accessibility Permission
            OnboardingCard {
                HStack(alignment: .center, spacing: 12) {
                    Image(systemName: state.isAccessibilityTrusted ? "checkmark.shield.fill" : "hand.raised.circle.fill")
                        .font(.system(size: 24))
                        .foregroundStyle(state.isAccessibilityTrusted ? .green : .orange)

                    VStack(alignment: .leading, spacing: 2) {
                        Text("1. 授予辅助功能权限")
                            .font(.headline)
                        Text(
                            state.isAccessibilityTrusted
                                ? "已获得权限并自动连接 Finder，新窗口将立即生效。"
                                : "用于监听 Finder 新窗口创建并调整尺寸，点击按钮后系统会自动把应用加入列表。"
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer(minLength: 8)

                    if state.isAccessibilityTrusted {
                        Text("已就绪")
                            .font(.caption.weight(.medium))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(Color.green.opacity(0.14), in: Capsule())
                            .foregroundStyle(.green)
                    } else {
                        Button("立即授权") {
                            state.requestAccessibilityPermission()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                }

                if !state.isAccessibilityTrusted {
                    HStack {
                        Spacer()
                        Button("直接打开「辅助功能」设置") {
                            state.openAccessibilitySettings()
                        }
                        .buttonStyle(.link)
                        .font(.caption)
                    }
                    .padding(.top, 2)
                }
            }

            // Step 2: Default Size
            OnboardingCard {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("2. 设置默认窗口尺寸")
                            .font(.headline)
                        Spacer()
                        Button {
                            state.captureFrontmostFinderWindowSize()
                        } label: {
                            Label("读取当前 Finder 尺寸", systemImage: "macwindow.on.rectangle")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(!state.isAccessibilityTrusted)
                    }

                    HStack(spacing: 8) {
                        ForEach(presets, id: \.label) { preset in
                            let isSelected = state.config.sizing.mode == .fixed
                                && Int(state.config.sizing.width) == Int(preset.width)
                                && Int(state.config.sizing.height) == Int(preset.height)
                            Button(preset.label) {
                                state.applyPreset(width: preset.width, height: preset.height)
                            }
                            .buttonStyle(.bordered)
                            .tint(isSelected ? .accentColor : .secondary)
                            .controlSize(.small)
                        }
                    }

                    HStack(spacing: 12) {
                        DimensionField(title: "宽度", value: $state.config.sizing.width, range: 640...4096)
                        DimensionField(title: "高度", value: $state.config.sizing.height, range: 420...2560)
                        Spacer()
                    }

                    if let feedback = state.captureFeedback {
                        Text(feedback)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            // Step 3: Launch at Login
            OnboardingCard {
                Toggle(isOn: $wantLaunchAtLogin) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("3. 开机自动在后台运行")
                            .font(.headline)
                        Text("不占菜单栏图标、不占程序坞，随时可通过「应用程序」或聚焦搜索重新打开设置。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .toggleStyle(.switch)
            }

            // Footer CTA
            HStack {
                if !state.isAccessibilityTrusted {
                    Text("授权后即可立即生效，也可先进入后台等待授权。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("完成并转入后台运行") {
                    state.completeOnboarding(enableLaunchAtLogin: wantLaunchAtLogin)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            }
            .padding(.top, 2)
        }
        .padding(22)
        }
    }
}

// MARK: - Settings View

private struct SettingsView: View {
    @ObservedObject var state: AppState

    private let presets: [(label: String, width: Double, height: Double)] = [
        ("1100×720", 1100, 720),
        ("1280×820", 1280, 820),
        ("1440×900", 1440, 900),
    ]

    var body: some View {
        VStack(spacing: 0) {
            // Top Status Header
            HStack(spacing: 12) {
                AppBadgeIcon(size: 40)

                VStack(alignment: .leading, spacing: 2) {
                    Text("Resize Finder")
                        .font(.headline)
                    statusSubtitle
                }

                Spacer()

                Toggle("启用", isOn: $state.config.enabled)
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .help("开启或暂停自动调整新 Finder 窗口尺寸")
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 12)

            if !state.isAccessibilityTrusted {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text("尚未授予辅助功能权限，无法监听 Finder 窗口。")
                        .font(.caption)
                    Spacer()
                    Button("请求授权") {
                        state.requestAccessibilityPermission()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    Button("打开设置") {
                        state.openAccessibilitySettings()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                .padding(.horizontal, 20)
                .padding(.bottom, 8)
            }

            Form {
                Section("窗口尺寸") {
                    Picker("尺寸模式", selection: $state.config.sizing.mode) {
                        Text("固定像素").tag(SizingMode.fixed)
                        Text("屏幕比例").tag(SizingMode.ratio)
                    }
                    .pickerStyle(.segmented)

                    if state.config.sizing.mode == .fixed {
                        HStack(spacing: 12) {
                            DimensionField(title: "宽", value: $state.config.sizing.width, range: 640...4096)
                            DimensionField(title: "高", value: $state.config.sizing.height, range: 420...2560)
                            Spacer()
                        }

                        HStack(spacing: 6) {
                            Text("快捷预设")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            ForEach(presets, id: \.label) { preset in
                                Button(preset.label) {
                                    state.applyPreset(width: preset.width, height: preset.height)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                            }
                            Spacer()
                            Button("读取当前窗口") {
                                state.captureFrontmostFinderWindowSize()
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                            .disabled(!state.isAccessibilityTrusted)
                        }

                        if let feedback = state.captureFeedback {
                            Text(feedback)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text("宽度比例")
                                Slider(value: $state.config.sizing.widthRatio, in: 0.35...1.0, step: 0.05)
                                Text("\(Int((state.config.sizing.widthRatio * 100).rounded()))%")
                                    .monospacedDigit()
                                    .frame(width: 42, alignment: .trailing)
                            }
                            HStack {
                                Text("高度比例")
                                Slider(value: $state.config.sizing.heightRatio, in: 0.35...1.0, step: 0.05)
                                Text("\(Int((state.config.sizing.heightRatio * 100).rounded()))%")
                                    .monospacedDigit()
                                    .frame(width: 42, alignment: .trailing)
                            }
                            if state.primaryScreenVisibleSize.width > 0 {
                                let previewW = Int((state.primaryScreenVisibleSize.width * state.config.sizing.widthRatio).rounded())
                                let previewH = Int((state.primaryScreenVisibleSize.height * state.config.sizing.heightRatio).rounded())
                                Text("当前主屏预览：约 \(previewW) × \(previewH) pt（已排除菜单栏与程序坞）")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }

                Section("窗口位置") {
                    Picker("定位方式", selection: $state.config.placement.mode) {
                        Text("多窗口错位").tag(PlacementMode.cascade)
                        Text("屏幕居中").tag(PlacementMode.center)
                        Text("保持原位置").tag(PlacementMode.keepOrigin)
                    }

                    HStack {
                        Text("屏幕最小边距")
                        Spacer()
                        Stepper(
                            "\(Int(state.config.placement.screenMargin)) pt",
                            value: $state.config.placement.screenMargin,
                            in: 0...120,
                            step: 4
                        )
                        .monospacedDigit()
                    }

                    if state.config.placement.mode == .cascade {
                        HStack(spacing: 12) {
                            DimensionField(title: "水平错位", value: $state.config.placement.cascadeOffsetX, range: 0...120, step: 4)
                            DimensionField(title: "垂直错位", value: $state.config.placement.cascadeOffsetY, range: 0...120, step: 4)
                            Spacer()
                        }
                    }
                }

                Section("后台与启动") {
                    Toggle(
                        "登录 macOS 时自动在后台启动",
                        isOn: Binding(
                            get: { state.launchAtLoginEnabled },
                            set: { state.setLaunchAtLogin($0) }
                        )
                    )

                    if let note = state.launchAtLoginStatusNote {
                        Text(note)
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }

                    if let event = state.lastResizeEvent {
                        HStack {
                            Text("最近调整")
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text(
                                "「\(event.title)」 \(Int(event.fromFrame.width))×\(Int(event.fromFrame.height)) → \(Int(event.toFrame.width))×\(Int(event.toFrame.height))"
                            )
                            .font(.caption.monospacedDigit())
                            .lineLimit(1)
                            .truncationMode(.middle)
                        }
                    }

                    if let saveError = state.saveError {
                        Text("保存配置失败：\(saveError)")
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }
            }
            .formStyle(.grouped)

            Divider()

            // Footer Bar
            HStack {
                Button("退出应用", role: .destructive) {
                    state.quitApp()
                }
                .buttonStyle(.bordered)

                Spacer()

                Text("关闭窗口后会静默留在后台")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Button("转入后台运行") {
                    state.hideToBackground()
                }
                .buttonStyle(.borderedProminent)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
    }

    @ViewBuilder
    private var statusSubtitle: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(statusColor)
                .frame(width: 8, height: 8)
            Text(statusText)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var statusColor: Color {
        if !state.isAccessibilityTrusted { return .orange }
        if !state.config.enabled { return .secondary }
        return state.isFinderAttached ? .green : .yellow
    }

    private var statusText: String {
        if !state.isAccessibilityTrusted {
            return "等待辅助功能权限"
        }
        if !state.config.enabled {
            return "已暂停"
        }
        if state.isFinderAttached {
            if state.resizedCount > 0 {
                return "正在监听 Finder · 本次已调整 \(state.resizedCount) 次"
            }
            return "正在监听 Finder 新窗口"
        }
        return "正在连接 Finder…"
    }
}

// MARK: - Shared Components

private struct OnboardingCard<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color(nsColor: .separatorColor).opacity(0.6), lineWidth: 1)
        )
    }
}

private struct AppBadgeIcon: View {
    var size: CGFloat = 48

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.22, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [Color(red: 0.49, green: 0.23, blue: 0.93), Color(red: 0.31, green: 0.27, blue: 0.90)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
            Image(systemName: "arrow.up.left.and.arrow.down.right")
                .font(.system(size: size * 0.44, weight: .semibold))
                .foregroundStyle(.white)
        }
        .frame(width: size, height: size)
        .shadow(color: Color.black.opacity(0.14), radius: 4, y: 2)
    }
}

private struct DimensionField: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var step: Double = 20

    var body: some View {
        HStack(spacing: 6) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            TextField(
                title,
                value: Binding(
                    get: { Int(value.rounded()) },
                    set: { newInt in
                        let clamped = min(max(Double(newInt), range.lowerBound), range.upperBound)
                        value = clamped
                    }
                ),
                format: .number.grouping(.never)
            )
            .textFieldStyle(.roundedBorder)
            .monospacedDigit()
            .frame(width: 68)
            Stepper("", value: $value, in: range, step: step)
                .labelsHidden()
        }
    }
}
