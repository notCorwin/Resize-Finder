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
        .frame(minWidth: 500, maxWidth: .infinity, minHeight: 500, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

// MARK: - Live Screen Layout Preview

private struct ScreenLayoutPreview: View {
    let config: AppConfig
    let visibleScreenSize: CGSize

    private var screenSize: CGSize {
        if visibleScreenSize.width > 200 && visibleScreenSize.height > 200 {
            return visibleScreenSize
        }
        return CGSize(width: 1710, height: 1020)
    }

    private var plannedSize: CGSize {
        let descriptor = ScreenDescriptor(
            frame: CGRect(origin: .zero, size: screenSize),
            visibleFrame: CGRect(origin: .zero, size: screenSize)
        )
        return WindowFramePlanner.targetSize(on: descriptor, config: config)
    }

    var body: some View {
        VStack(spacing: 8) {
            GeometryReader { geo in
                let aspect = max(1.15, min(2.2, screenSize.width / max(1, screenSize.height)))
                let maxW = geo.size.width
                let maxH = geo.size.height
                let displayH = min(maxH, maxW / aspect)
                let displayW = displayH * aspect

                let menuBarH: CGFloat = 9
                let dockH: CGFloat = 10
                let usableW = displayW
                let usableH = max(20, displayH - menuBarH - dockH)

                let scaleX = usableW / max(1, screenSize.width)
                let scaleY = usableH / max(1, screenSize.height)

                let winW = max(36, min(usableW - 6, plannedSize.width * scaleX))
                let winH = max(24, min(usableH - 4, plannedSize.height * scaleY))

                let marginX = CGFloat(config.placement.screenMargin) * scaleX
                let marginY = CGFloat(config.placement.screenMargin) * scaleY

                let stepX = max(3, CGFloat(config.placement.cascadeOffsetX) * scaleX)
                let stepY = max(3, CGFloat(config.placement.cascadeOffsetY) * scaleY)

                let windowCount = config.placement.mode == .cascade ? 3 : 1
                let baseCenterX = usableW / 2
                let baseCenterY = menuBarH + usableH / 2

                ZStack {
                    // Wallpaper / Display surface
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [
                                    Color(red: 0.16, green: 0.14, blue: 0.28),
                                    Color(red: 0.10, green: 0.13, blue: 0.22),
                                    Color(red: 0.08, green: 0.10, blue: 0.16),
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )

                    // Subtle wallpaper glow
                    RadialGradient(
                        colors: [Color.accentColor.opacity(0.28), .clear],
                        center: .topLeading,
                        startRadius: 4,
                        endRadius: displayW * 0.7
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                    // Menu bar strip
                    VStack(spacing: 0) {
                        HStack(spacing: 4) {
                            Circle().fill(.white.opacity(0.55)).frame(width: 3, height: 3)
                            RoundedRectangle(cornerRadius: 1).fill(.white.opacity(0.35)).frame(width: 14, height: 2.5)
                            Spacer()
                            RoundedRectangle(cornerRadius: 1).fill(.white.opacity(0.35)).frame(width: 16, height: 2.5)
                        }
                        .padding(.horizontal, 6)
                        .frame(height: menuBarH)
                        .background(Color.black.opacity(0.28))

                        Spacer()

                        // Dock pill
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(Color.white.opacity(0.18))
                            .frame(width: displayW * 0.36, height: 5)
                            .padding(.bottom, 3)
                    }

                    // Subtle safe-margin guide when margin > 0
                    if config.placement.screenMargin > 0 {
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .strokeBorder(
                                Color.white.opacity(0.14),
                                style: StrokeStyle(lineWidth: 0.8, dash: [3, 3])
                            )
                            .frame(
                                width: max(12, usableW - marginX * 2),
                                height: max(12, usableH - marginY * 2)
                            )
                            .position(x: baseCenterX, y: baseCenterY)
                    }

                    // Miniature Finder Window(s)
                    ForEach(0..<windowCount, id: \.self) { idx in
                        let isTop = idx == windowCount - 1
                        let offsetIndex = CGFloat(idx) - (config.placement.mode == .cascade ? 1.0 : 0.0)
                        let cx: CGFloat = {
                            switch config.placement.mode {
                            case .center:
                                return baseCenterX
                            case .cascade:
                                let raw = baseCenterX + offsetIndex * stepX
                                let minC = marginX + winW / 2
                                let maxC = usableW - marginX - winW / 2
                                return maxC >= minC ? min(max(raw, minC), maxC) : baseCenterX
                            case .keepOrigin:
                                return max(marginX + winW / 2, min(usableW - marginX - winW / 2, baseCenterX - displayW * 0.08))
                            }
                        }()
                        let cy: CGFloat = {
                            switch config.placement.mode {
                            case .center:
                                return baseCenterY
                            case .cascade:
                                let raw = baseCenterY + offsetIndex * stepY
                                let minC = menuBarH + marginY + winH / 2
                                let maxC = menuBarH + usableH - marginY - winH / 2
                                return maxC >= minC ? min(max(raw, minC), maxC) : baseCenterY
                            case .keepOrigin:
                                return max(menuBarH + marginY + winH / 2, min(menuBarH + usableH - marginY - winH / 2, baseCenterY - usableH * 0.06))
                            }
                        }()

                        MiniFinderWindow(
                            width: winW,
                            height: winH,
                            label: isTop ? "\(Int(plannedSize.width)) × \(Int(plannedSize.height))" : nil,
                            isActive: isTop,
                            isPaused: !config.enabled
                        )
                        .position(x: cx, y: cy)
                    }
                }
                .frame(width: displayW, height: displayH)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.16), lineWidth: 1)
                )
                .shadow(color: .black.opacity(0.28), radius: 10, y: 4)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(height: 124)
            .animation(.spring(response: 0.24, dampingFraction: 0.86), value: config.sizing)
            .animation(.spring(response: 0.24, dampingFraction: 0.86), value: config.placement)
            .animation(.easeInOut(duration: 0.2), value: config.enabled)

            HStack(spacing: 6) {
                Text("当前屏幕 \(Int(screenSize.width))×\(Int(screenSize.height)) pt")
                Text("·")
                Text("目标窗口 \(Int(plannedSize.width))×\(Int(plannedSize.height)) pt")
                    .foregroundStyle(.primary)
                Text("·")
                Text(placementSummary)
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.secondary)
        }
    }

    private var placementSummary: String {
        switch config.placement.mode {
        case .cascade: return "多窗口错位"
        case .center: return "屏幕居中"
        case .keepOrigin: return "保持原位置"
        }
    }
}

private struct MiniFinderWindow: View {
    let width: CGFloat
    let height: CGFloat
    let label: String?
    let isActive: Bool
    let isPaused: Bool

    var body: some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(isActive ? Color(nsColor: .windowBackgroundColor).opacity(isPaused ? 0.65 : 0.96) : Color(nsColor: .windowBackgroundColor).opacity(0.55))

            HStack(spacing: 0) {
                // Sidebar
                Rectangle()
                    .fill(Color.primary.opacity(isActive ? 0.07 : 0.04))
                    .frame(width: max(12, width * 0.22))

                Divider().opacity(0.35)

                Spacer()
            }
            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))

            // Traffic light dots
            HStack(spacing: 2.5) {
                Circle().fill(isActive ? Color.red.opacity(0.85) : Color.secondary.opacity(0.4)).frame(width: 3.5, height: 3.5)
                Circle().fill(isActive ? Color.yellow.opacity(0.85) : Color.secondary.opacity(0.4)).frame(width: 3.5, height: 3.5)
                Circle().fill(isActive ? Color.green.opacity(0.85) : Color.secondary.opacity(0.4)).frame(width: 3.5, height: 3.5)
            }
            .padding(.leading, 5)
            .padding(.top, 4)

            if let label, width >= 66, height >= 36 {
                Text(label)
                    .font(.system(size: 10, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(isPaused ? .secondary : .primary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(.ultraThinMaterial, in: Capsule())
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.leading, width * 0.16)
            }
        }
        .frame(width: width, height: height)
        .overlay(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .strokeBorder(
                    isActive ? Color.accentColor.opacity(isPaused ? 0.35 : 0.85) : Color.white.opacity(0.18),
                    lineWidth: isActive ? 1.2 : 0.75
                )
        )
        .shadow(color: .black.opacity(isActive ? 0.35 : 0.18), radius: isActive ? 6 : 3, y: 2)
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
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    // Hero Header (clears transparent titlebar traffic lights)
                    HStack(spacing: 14) {
                        AppBadgeIcon(size: 48)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("欢迎使用 Resize Finder")
                                .font(.title2.weight(.semibold))
                            Text("自动统一新打开 Finder 窗口的尺寸与位置，设置完成后静默在后台运行。")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.top, 30)
                    .padding(.bottom, 2)

                    // Live Preview
                    ScreenLayoutPreview(
                        config: state.config,
                        visibleScreenSize: state.primaryScreenVisibleSize
                    )
                    .padding(12)
                    .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(Color(nsColor: .separatorColor).opacity(0.45), lineWidth: 1)
                    )

                    // Step 1: Accessibility Permission
                    SurfaceCard {
                        HStack(alignment: .center, spacing: 12) {
                            StepBadge(number: 1, completed: state.isAccessibilityTrusted)

                            VStack(alignment: .leading, spacing: 2) {
                                Text("授予辅助功能权限")
                                    .font(.headline)
                                Text(
                                    state.isAccessibilityTrusted
                                        ? "已获得权限并自动连接 Finder，新窗口将立即生效。"
                                        : "点击授权后系统会自动把应用加入列表，只需打开开关即可。"
                                )
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            }

                            Spacer(minLength: 8)

                            if state.isAccessibilityTrusted {
                                StatusPill(text: "已就绪", color: .green)
                            } else {
                                HStack(spacing: 6) {
                                    Button("立即授权") {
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
                            }
                        }
                    }

                    // Step 2: Default Size
                    SurfaceCard {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack(spacing: 12) {
                                StepBadge(number: 2, completed: true)
                                Text("设置默认窗口尺寸")
                                    .font(.headline)
                                Spacer()
                                Button {
                                    state.captureFrontmostFinderWindowSize()
                                } label: {
                                    Label("读取当前 Finder", systemImage: "macwindow.on.rectangle")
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
                                    PresetChip(title: preset.label, isSelected: isSelected) {
                                        state.applyPreset(width: preset.width, height: preset.height)
                                    }
                                }
                                Spacer()
                            }
                            .padding(.leading, 36)

                            HStack(spacing: 14) {
                                CompactNumberStepper(
                                    prefix: "宽",
                                    suffix: "pt",
                                    value: $state.config.sizing.width,
                                    range: 640...4096,
                                    step: 20
                                )
                                CompactNumberStepper(
                                    prefix: "高",
                                    suffix: "pt",
                                    value: $state.config.sizing.height,
                                    range: 420...2560,
                                    step: 20
                                )
                                Spacer()
                            }
                            .padding(.leading, 36)

                            if let feedback = state.captureFeedback {
                                Text(feedback)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .padding(.leading, 36)
                            }
                        }
                    }

                    // Step 3: Launch at Login
                    SurfaceCard {
                        HStack(spacing: 12) {
                            StepBadge(number: 3, completed: wantLaunchAtLogin)
                            Toggle(isOn: $wantLaunchAtLogin) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("开机自动在后台运行")
                                        .font(.headline)
                                    Text("不占菜单栏、不占程序坞，随时从「应用程序」或聚焦搜索重新打开。")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            .toggleStyle(.switch)
                        }
                    }
                }
                .padding(.horizontal, 22)
                .padding(.bottom, 16)
            }

            Divider()

            HStack {
                if !state.isAccessibilityTrusted {
                    Label("授权后立即生效", systemImage: "info.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Label("一切就绪", systemImage: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.green)
                }
                Spacer()
                Button("完成并转入后台运行") {
                    state.completeOnboarding(enableLaunchAtLogin: wantLaunchAtLogin)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 14)
            .background(.bar)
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

    private let fileDialogPresets: [(label: String, width: Double, height: Double)] = [
        ("960×660", 960, 660),
        ("1100×740", 1100, 740),
        ("1280×820", 1280, 820),
    ]

    var body: some View {
        VStack(spacing: 0) {
            // Seamless Top Header (with space for transparent traffic lights)
            HStack(spacing: 12) {
                AppBadgeIcon(size: 38)

                VStack(alignment: .leading, spacing: 3) {
                    Text("Resize Finder")
                        .font(.title3.weight(.semibold))
                    statusSubtitle
                }

                Spacer()

                HStack(spacing: 8) {
                    Text(state.config.enabled ? "已启用" : "已暂停")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(state.config.enabled ? .primary : .secondary)
                    Toggle("启用", isOn: $state.config.enabled)
                        .toggleStyle(.switch)
                        .labelsHidden()
                        .help("开启或暂停自动调整新 Finder 窗口尺寸")
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 30)
            .padding(.bottom, 14)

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
                .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.orange.opacity(0.28), lineWidth: 1)
                )
                .padding(.horizontal, 20)
                .padding(.bottom, 12)
            }

            ScrollView {
                VStack(spacing: 14) {
                    // Live Screen Preview Card
                    SurfaceCard {
                        ScreenLayoutPreview(
                            config: state.config,
                            visibleScreenSize: state.primaryScreenVisibleSize
                        )
                    }

                    // Window Sizing Section
                    SettingsSection(title: "窗口尺寸", systemImage: "arrow.up.left.and.arrow.down.right") {
                        SettingsRow("尺寸模式") {
                            Picker("", selection: $state.config.sizing.mode) {
                                Text("固定像素").tag(SizingMode.fixed)
                                Text("屏幕比例").tag(SizingMode.ratio)
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .frame(width: 190)
                        }

                        if state.config.sizing.mode == .fixed {
                            Divider().padding(.leading, 14)

                            SettingsRow("目标尺寸") {
                                HStack(spacing: 10) {
                                    CompactNumberStepper(
                                        prefix: "宽",
                                        value: $state.config.sizing.width,
                                        range: 640...4096,
                                        step: 20
                                    )
                                    Text("×")
                                        .font(.callout)
                                        .foregroundStyle(.tertiary)
                                    CompactNumberStepper(
                                        prefix: "高",
                                        value: $state.config.sizing.height,
                                        range: 420...2560,
                                        step: 20
                                    )
                                }
                            }

                            Divider().padding(.leading, 14)

                            SettingsRow("快捷预设") {
                                HStack(spacing: 6) {
                                    ForEach(presets, id: \.label) { preset in
                                        let isSelected = Int(state.config.sizing.width) == Int(preset.width)
                                            && Int(state.config.sizing.height) == Int(preset.height)
                                        PresetChip(title: preset.label, isSelected: isSelected) {
                                            state.applyPreset(width: preset.width, height: preset.height)
                                        }
                                    }

                                    Button {
                                        state.captureFrontmostFinderWindowSize()
                                    } label: {
                                        Label("读取当前", systemImage: "macwindow.on.rectangle")
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                    .disabled(!state.isAccessibilityTrusted)
                                    .help("捕获当前最前方的 Finder 浏览器窗口尺寸")
                                }
                            }

                            if let feedback = state.captureFeedback {
                                Divider().padding(.leading, 14)
                                HStack {
                                    Image(systemName: "info.circle")
                                        .foregroundStyle(.secondary)
                                    Text(feedback)
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                }
                                .font(.caption)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                            }
                        } else {
                            Divider().padding(.leading, 14)

                            SettingsRow("宽度比例") {
                                HStack(spacing: 10) {
                                    Slider(value: $state.config.sizing.widthRatio, in: 0.35...1.0, step: 0.05)
                                        .frame(width: 176)
                                    Text("\(Int((state.config.sizing.widthRatio * 100).rounded()))%")
                                        .font(.callout.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                        .frame(width: 40, alignment: .trailing)
                                }
                            }

                            Divider().padding(.leading, 14)

                            SettingsRow("高度比例") {
                                HStack(spacing: 10) {
                                    Slider(value: $state.config.sizing.heightRatio, in: 0.35...1.0, step: 0.05)
                                        .frame(width: 176)
                                    Text("\(Int((state.config.sizing.heightRatio * 100).rounded()))%")
                                        .font(.callout.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                        .frame(width: 40, alignment: .trailing)
                                }
                            }
                        }
                    }

                    // Window Placement Section
                    SettingsSection(title: "窗口位置", systemImage: "macwindow") {
                        SettingsRow("定位方式") {
                            Picker("", selection: $state.config.placement.mode) {
                                Text("多窗口错位").tag(PlacementMode.cascade)
                                Text("屏幕居中").tag(PlacementMode.center)
                                Text("保持原位置").tag(PlacementMode.keepOrigin)
                            }
                            .labelsHidden()
                            .frame(width: 148)
                        }

                        Divider().padding(.leading, 14)

                        SettingsRow("屏幕最小边距") {
                            CompactNumberStepper(
                                suffix: "pt",
                                value: $state.config.placement.screenMargin,
                                range: 0...120,
                                step: 4,
                                fieldWidth: 52
                            )
                        }

                        if state.config.placement.mode == .cascade {
                            Divider().padding(.leading, 14)

                            SettingsRow("错位偏移") {
                                HStack(spacing: 12) {
                                    CompactNumberStepper(
                                        prefix: "水平",
                                        value: $state.config.placement.cascadeOffsetX,
                                        range: 0...120,
                                        step: 4,
                                        fieldWidth: 48
                                    )
                                    CompactNumberStepper(
                                        prefix: "垂直",
                                        value: $state.config.placement.cascadeOffsetY,
                                        range: 0...120,
                                        step: 4,
                                        fieldWidth: 48
                                    )
                                }
                            }
                        }
                    }

                    // File Open/Save Dialogs Section
                    SettingsSection(title: "文件选择窗口（打开 / 存储）", systemImage: "folder.badge.gearshape") {
                        SettingsRow("自动调整各应用的文件选择框") {
                            Toggle("", isOn: $state.config.fileDialogs.enabled)
                                .toggleStyle(.switch)
                                .labelsHidden()
                        }

                        if state.config.fileDialogs.enabled {
                            Divider().padding(.leading, 14)

                            SettingsRow("尺寸策略") {
                                Picker("", selection: $state.config.fileDialogs.useSameSizeAsFinder) {
                                    Text("独立尺寸").tag(false)
                                    Text("跟随 Finder").tag(true)
                                }
                                .pickerStyle(.segmented)
                                .labelsHidden()
                                .frame(width: 190)
                            }

                            if !state.config.fileDialogs.useSameSizeAsFinder {
                                Divider().padding(.leading, 14)

                                SettingsRow("目标尺寸") {
                                    HStack(spacing: 10) {
                                        CompactNumberStepper(
                                            prefix: "宽",
                                            value: $state.config.fileDialogs.width,
                                            range: 640...4096,
                                            step: 20
                                        )
                                        Text("×")
                                            .font(.callout)
                                            .foregroundStyle(.tertiary)
                                        CompactNumberStepper(
                                            prefix: "高",
                                            value: $state.config.fileDialogs.height,
                                            range: 420...2560,
                                            step: 20
                                        )
                                    }
                                }

                                Divider().padding(.leading, 14)

                                SettingsRow("快捷预设") {
                                    HStack(spacing: 6) {
                                        ForEach(fileDialogPresets, id: \.label) { preset in
                                            let isSelected = Int(state.config.fileDialogs.width) == Int(preset.width)
                                                && Int(state.config.fileDialogs.height) == Int(preset.height)
                                            PresetChip(title: preset.label, isSelected: isSelected) {
                                                state.applyFileDialogPreset(width: preset.width, height: preset.height)
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }

                    // Background & Startup Section
                    SettingsSection(title: "后台与启动", systemImage: "power") {
                        SettingsRow("登录 macOS 时自动在后台启动") {
                            Toggle(
                                "",
                                isOn: Binding(
                                    get: { state.launchAtLoginEnabled },
                                    set: { state.setLaunchAtLogin($0) }
                                )
                            )
                            .toggleStyle(.switch)
                            .labelsHidden()
                        }

                        if let note = state.launchAtLoginStatusNote {
                            Divider().padding(.leading, 14)
                            HStack {
                                Text(note)
                                    .font(.caption)
                                    .foregroundStyle(.orange)
                                Spacer()
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                        }

                        if let event = state.lastResizeEvent {
                            Divider().padding(.leading, 14)
                            SettingsRow("最近调整") {
                                Text(
                                    "「\(event.title)」 \(Int(event.fromFrame.width))×\(Int(event.fromFrame.height)) → \(Int(event.toFrame.width))×\(Int(event.toFrame.height))"
                                )
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            }
                        }

                        if let saveError = state.saveError {
                            Divider().padding(.leading, 14)
                            HStack {
                                Text("保存配置失败：\(saveError)")
                                    .font(.caption)
                                    .foregroundStyle(.red)
                                Spacer()
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 16)
                .animation(.spring(response: 0.22, dampingFraction: 0.88), value: state.config.sizing.mode)
                .animation(.spring(response: 0.22, dampingFraction: 0.88), value: state.config.placement.mode)
                .animation(.spring(response: 0.22, dampingFraction: 0.88), value: state.config.fileDialogs.enabled)
                .animation(.spring(response: 0.22, dampingFraction: 0.88), value: state.config.fileDialogs.useSameSizeAsFinder)
            }

            Divider()

            // Footer Bar
            HStack(spacing: 12) {
                Button("退出应用") {
                    state.quitApp()
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)

                Spacer()

                Text("关闭窗口后静默后台运行")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Button("转入后台运行") {
                    state.hideToBackground()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .background(.bar)
        }
    }

    @ViewBuilder
    private var statusSubtitle: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(statusColor)
                .frame(width: 7, height: 7)
                .shadow(color: statusColor.opacity(0.6), radius: 3)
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
            return "已暂停自动调整"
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

// MARK: - Design System Primitives

private struct SettingsSection<Content: View>: View {
    let title: String
    let systemImage: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: systemImage)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.leading, 4)

            VStack(spacing: 0) {
                content()
            }
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(Color(nsColor: .separatorColor).opacity(0.45), lineWidth: 1)
            )
        }
    }
}

private struct SettingsRow<Control: View>: View {
    let title: String
    @ViewBuilder let control: () -> Control

    init(_ title: String, @ViewBuilder control: @escaping () -> Control) {
        self.title = title
        self.control = control
    }

    var body: some View {
        HStack(spacing: 12) {
            Text(title)
                .font(.body)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: true, vertical: false)
            Spacer(minLength: 8)
            control()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}

private struct SurfaceCard<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor).opacity(0.45), lineWidth: 1)
        )
    }
}

private struct StepBadge: View {
    let number: Int
    let completed: Bool

    var body: some View {
        ZStack {
            Circle()
                .fill(completed ? Color.green.opacity(0.16) : Color.accentColor.opacity(0.16))
            if completed {
                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.green)
            } else {
                Text("\(number)")
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .foregroundStyle(Color.accentColor)
            }
        }
        .frame(width: 24, height: 24)
    }
}

private struct StatusPill: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .font(.caption.weight(.medium))
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(color.opacity(0.14), in: Capsule())
            .foregroundStyle(color)
    }
}

private struct PresetChip: View {
    let title: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.caption.monospacedDigit().weight(isSelected ? .semibold : .regular))
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(
                    isSelected ? Color.accentColor.opacity(0.20) : Color.primary.opacity(0.06),
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(
                            isSelected ? Color.accentColor.opacity(0.65) : Color.primary.opacity(0.08),
                            lineWidth: 1
                        )
                )
                .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
        }
        .buttonStyle(.plain)
    }
}

private struct AppBadgeIcon: View {
    var size: CGFloat = 48

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.225, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [Color(red: 0.49, green: 0.23, blue: 0.93), Color(red: 0.30, green: 0.26, blue: 0.88)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
            Image(systemName: "arrow.up.left.and.arrow.down.right")
                .font(.system(size: size * 0.44, weight: .semibold))
                .foregroundStyle(.white)
        }
        .frame(width: size, height: size)
        .shadow(color: Color.black.opacity(0.18), radius: 5, y: 2)
    }
}

private struct CompactNumberStepper: View {
    var prefix: String? = nil
    var suffix: String? = nil
    @Binding var value: Double
    let range: ClosedRange<Double>
    var step: Double = 20
    var fieldWidth: CGFloat = 58

    var body: some View {
        HStack(spacing: 5) {
            if let prefix {
                Text(prefix)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }

            TextField(
                "",
                value: Binding(
                    get: { Int(value.rounded()) },
                    set: { newInt in
                        value = min(max(Double(newInt), range.lowerBound), range.upperBound)
                    }
                ),
                format: .number.grouping(.never)
            )
            .labelsHidden()
            .textFieldStyle(.roundedBorder)
            .multilineTextAlignment(.trailing)
            .monospacedDigit()
            .frame(width: fieldWidth)

            if let suffix {
                Text(suffix)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }

            Stepper("", value: $value, in: range, step: step)
                .labelsHidden()
                .fixedSize()
        }
        .fixedSize()
    }
}
