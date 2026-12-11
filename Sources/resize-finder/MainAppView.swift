import ResizeFinderCore
import SwiftUI

private struct SizePreset: Identifiable {
    let label: String
    let width, height: Double
    var id: String { label }
}

@MainActor private var rowDivider: some View { Divider().padding(.leading, 14) }

struct MainAppView: View {
    @ObservedObject var state: AppState

    var body: some View {
        ZStack(alignment: .bottom) {
            Group {
                if state.hasCompletedOnboarding { SettingsView(state: state) }
                else { OnboardingView(state: state) }
            }

            if let feedback = state.captureFeedback {
                ToastBubble(feedback: feedback) { state.dismissCaptureFeedback() }
                    .padding(.horizontal, 20)
                    .padding(.bottom, state.hasCompletedOnboarding ? 62 : 70)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.28, dampingFraction: 0.86), value: state.captureFeedback)
        .frame(minWidth: 500, maxWidth: .infinity, minHeight: 500, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

// MARK: - Live Screen Layout Preview

private struct ScreenLayoutPreview: View {
    let config: AppConfig
    let visibleScreenSize: CGSize

    private var screenSize: CGSize {
        visibleScreenSize.width > 200 && visibleScreenSize.height > 200 ? visibleScreenSize : CGSize(width: 1710, height: 1020)
    }

    private var plannedSize: CGSize {
        let rect = CGRect(origin: .zero, size: screenSize)
        return WindowFramePlanner.targetSize(on: ScreenDescriptor(frame: rect, visibleFrame: rect), config: config)
    }

    var body: some View {
        let summary = config.placement.mode == .cascade ? "多窗口错位" : (config.placement.mode == .center ? "屏幕居中" : "保持原位置")
        VStack(spacing: 8) {
            GeometryReader { geo in
                let aspect = max(1.15, min(2.2, screenSize.width / max(1, screenSize.height)))
                let h = min(geo.size.height, geo.size.width / aspect), w = h * aspect
                let menuH: CGFloat = 9, usableH = max(20, h - menuH - 10)
                let sx = w / max(1, screenSize.width), sy = usableH / max(1, screenSize.height)
                let winW = max(36, min(w - 6, plannedSize.width * sx)), winH = max(24, min(usableH - 4, plannedSize.height * sy))
                let mx = CGFloat(config.placement.screenMargin) * sx, my = CGFloat(config.placement.screenMargin) * sy
                let stepX = max(3, CGFloat(config.placement.cascadeOffsetX) * sx), stepY = max(3, CGFloat(config.placement.cascadeOffsetY) * sy)
                let count = config.placement.mode == .cascade ? 3 : 1
                let centerX = w / 2, centerY = menuH + usableH / 2
                let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)

                ZStack {
                    shape.fill(LinearGradient(
                        colors: [Color(red: 0.16, green: 0.14, blue: 0.28), Color(red: 0.10, green: 0.13, blue: 0.22), Color(red: 0.08, green: 0.10, blue: 0.16)],
                        startPoint: .topLeading, endPoint: .bottomTrailing
                    ))
                    RadialGradient(colors: [Color.accentColor.opacity(0.28), .clear], center: .topLeading, startRadius: 4, endRadius: w * 0.7).clipShape(shape)

                    VStack(spacing: 0) {
                        HStack(spacing: 4) {
                            Circle().fill(.white.opacity(0.55)).frame(width: 3, height: 3)
                            RoundedRectangle(cornerRadius: 1).fill(.white.opacity(0.35)).frame(width: 14, height: 2.5)
                            Spacer()
                            RoundedRectangle(cornerRadius: 1).fill(.white.opacity(0.35)).frame(width: 16, height: 2.5)
                        }
                        .padding(.horizontal, 6).frame(height: menuH).background(.black.opacity(0.28))
                        Spacer()
                        RoundedRectangle(cornerRadius: 3, style: .continuous).fill(.white.opacity(0.18)).frame(width: w * 0.36, height: 5).padding(.bottom, 3)
                    }

                    if config.placement.screenMargin > 0 {
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .strokeBorder(.white.opacity(0.14), style: StrokeStyle(lineWidth: 0.8, dash: [3, 3]))
                            .frame(width: max(12, w - mx * 2), height: max(12, usableH - my * 2))
                            .position(x: centerX, y: centerY)
                    }

                    ForEach(0..<count, id: \.self) { idx in
                        let isTop = idx == count - 1, off = CGFloat(idx) - (config.placement.mode == .cascade ? 1.0 : 0.0)
                        miniWindow(width: winW, height: winH, label: isTop ? "\(Int(plannedSize.width)) × \(Int(plannedSize.height))" : nil, isActive: isTop)
                            .position(
                                x: axisCenter(centerX, off, stepX, mx + winW / 2, w - mx - winW / 2, -w * 0.08),
                                y: axisCenter(centerY, off, stepY, menuH + my + winH / 2, menuH + usableH - my - winH / 2, -usableH * 0.06)
                            )
                    }
                }
                .frame(width: w, height: h).clipShape(shape)
                .overlay(shape.strokeBorder(.white.opacity(0.16), lineWidth: 1))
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
                Text("目标窗口 \(Int(plannedSize.width))×\(Int(plannedSize.height)) pt").foregroundStyle(.primary)
                Text("·")
                Text(summary)
            }
            .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            .lineLimit(1).minimumScaleFactor(0.9)
        }
    }

    private func axisCenter(_ base: CGFloat, _ off: CGFloat, _ step: CGFloat, _ minC: CGFloat, _ maxC: CGFloat, _ keepShift: CGFloat) -> CGFloat {
        switch config.placement.mode {
        case .center: base
        case .cascade: maxC >= minC ? min(max(base + off * step, minC), maxC) : base
        case .keepOrigin: max(minC, min(maxC, base + keepShift))
        }
    }

    @ViewBuilder
    private func miniWindow(width: CGFloat, height: CGFloat, label: String?, isActive: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 5, style: .continuous), paused = !config.enabled
        ZStack(alignment: .topLeading) {
            shape.fill(Color(nsColor: .windowBackgroundColor).opacity(isActive ? (paused ? 0.65 : 0.96) : 0.55))
            HStack(spacing: 0) {
                Rectangle().fill(Color.primary.opacity(isActive ? 0.07 : 0.04)).frame(width: max(12, width * 0.22))
                Divider().opacity(0.35); Spacer()
            }
            .clipShape(shape)
            HStack(spacing: 2.5) {
                ForEach([Color.red, .yellow, .green], id: \.self) {
                    Circle().fill(isActive ? $0.opacity(0.85) : Color.secondary.opacity(0.4)).frame(width: 3.5, height: 3.5)
                }
            }
            .padding(.leading, 5).padding(.top, 4)
            if let label, width >= 70, height >= 36 {
                Text(label).font(.system(size: 11, weight: .semibold, design: .rounded).monospacedDigit())
                    .lineLimit(1).minimumScaleFactor(0.85)
                    .foregroundStyle(paused ? .secondary : .primary)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(.ultraThinMaterial, in: Capsule())
                    .frame(maxWidth: .infinity, maxHeight: .infinity).padding(.leading, width * 0.16)
            }
        }
        .frame(width: width, height: height)
        .overlay(shape.strokeBorder(isActive ? Color.accentColor.opacity(paused ? 0.35 : 0.85) : .white.opacity(0.18), lineWidth: isActive ? 1.2 : 0.75))
        .shadow(color: .black.opacity(isActive ? 0.35 : 0.18), radius: isActive ? 6 : 3, y: 2)
    }
}

// MARK: - Onboarding View

private struct OnboardingView: View {
    @ObservedObject var state: AppState
    @State private var wantLaunchAtLogin = true

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 14) {
                        appBadgeIcon(size: 48)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("欢迎使用 Resize Finder").font(.title2.weight(.semibold))
                            Text("自动统一新打开 Finder 窗口的尺寸与位置，设置完成后静默在后台运行。")
                                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.top, 30).padding(.bottom, 2)

                    ScreenLayoutPreview(config: state.config, visibleScreenSize: state.primaryScreenVisibleSize).padding(12).cardSurface(cornerRadius: 12)

                    surfaceCard {
                        HStack(spacing: 12) {
                            stepBadge(1, done: state.isAccessibilityTrusted)
                            stepCopy("授予辅助功能权限", state.isAccessibilityTrusted ? "已获得权限并自动连接 Finder，新窗口将立即生效。" : "点击授权后系统会自动把应用加入列表，只需打开开关即可。")
                            Spacer(minLength: 8)
                            if state.isAccessibilityTrusted {
                                Text("已就绪").font(.callout.weight(.medium)).padding(.horizontal, 10).padding(.vertical, 4)
                                    .background(Color.green.opacity(0.14), in: Capsule()).foregroundStyle(.green)
                            } else {
                                permissionButtons("立即授权", state: state)
                            }
                        }
                    }

                    surfaceCard {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack(spacing: 12) {
                                stepBadge(2, done: true)
                                Text("设置默认窗口尺寸").font(.headline)
                                Spacer()
                                resetSizeButton(state: state)
                            }
                            HStack {
                                sizeStepperPair(width: $state.config.sizing.width, height: $state.config.sizing.height, suffix: "pt", spacing: 14, showMultiply: false)
                                Spacer()
                            }
                            .padding(.leading, 36)
                            if !state.openFinderWindows.isEmpty {
                                VStack(spacing: 6) {
                                    ForEach(state.openFinderWindows) { win in
                                        HStack(spacing: 8) {
                                            Image(systemName: "folder.fill").font(.system(size: 12)).foregroundStyle(Color.accentColor.opacity(0.85))
                                            Text(win.title).font(.callout).lineLimit(1).truncationMode(.middle)
                                            Spacer(minLength: 8)
                                            Text(verbatim: "\(win.width) × \(win.height)").font(.callout.monospacedDigit()).foregroundStyle(.secondary).fixedSize()
                                            Button("应用") { state.applyOpenFinderWindow(win) }.buttonStyle(.bordered).controlSize(.regular).fixedSize()
                                        }
                                    }
                                }
                                .padding(.leading, 36)
                                .padding(.top, 2)
                            }
                        }
                    }

                    surfaceCard {
                        HStack(spacing: 12) {
                            stepBadge(3, done: wantLaunchAtLogin)
                            Toggle(isOn: $wantLaunchAtLogin) {
                                stepCopy("开机自动在后台运行", "不占菜单栏、不占程序坞，随时从「应用程序」或聚焦搜索重新打开。")
                            }
                            .toggleStyle(.switch)
                        }
                    }
                }
                .padding(.horizontal, 22).padding(.bottom, 16)
            }
            Divider()
            HStack {
                Label(state.isAccessibilityTrusted ? "一切就绪" : "授权后立即生效", systemImage: state.isAccessibilityTrusted ? "checkmark.circle.fill" : "info.circle")
                    .font(.callout).foregroundStyle(state.isAccessibilityTrusted ? .green : .secondary)
                Spacer()
                Button("完成并转入后台运行") { state.completeOnboarding(enableLaunchAtLogin: wantLaunchAtLogin) }
                    .buttonStyle(.borderedProminent).controlSize(.large)
            }
            .padding(.horizontal, 22).padding(.vertical, 14).background(.bar)
        }
    }
}

// MARK: - Settings View

private struct SettingsView: View {
    @ObservedObject var state: AppState
    private let fileDialogPresets = [
        SizePreset(label: "960×660", width: 960, height: 660),
        SizePreset(label: "1100×740", width: 1100, height: 740),
        SizePreset(label: "1280×820", width: 1280, height: 820),
    ]

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                appBadgeIcon(size: 38)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Resize Finder").font(.title3.weight(.semibold))
                    HStack(spacing: 6) {
                        Circle().fill(statusColor).frame(width: 7, height: 7).shadow(color: statusColor.opacity(0.6), radius: 3)
                        Text(statusText).font(.callout).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                HStack(spacing: 8) {
                    Text(state.config.enabled ? "已启用" : "已暂停").font(.callout.weight(.medium)).foregroundStyle(state.config.enabled ? .primary : .secondary)
                    Toggle("启用", isOn: $state.config.enabled).toggleStyle(.switch).labelsHidden().help("开启或暂停自动调整新 Finder 窗口尺寸")
                }
            }
            .padding(.horizontal, 20).padding(.top, 30).padding(.bottom, 14)

            if !state.isAccessibilityTrusted {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text("尚未授予辅助功能权限，无法监听 Finder 窗口。").font(.callout).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    permissionButtons("请求授权", state: state)
                }
                .padding(.horizontal, 14).padding(.vertical, 10)
                .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.orange.opacity(0.28), lineWidth: 1))
                .padding(.horizontal, 20).padding(.bottom, 12)
            }

            ScrollView {
                VStack(spacing: 14) {
                    surfaceCard { ScreenLayoutPreview(config: state.config, visibleScreenSize: state.primaryScreenVisibleSize) }

                    settingsSection("窗口尺寸", icon: "arrow.up.left.and.arrow.down.right") {
                        segmentedRow("尺寸模式", selection: $state.config.sizing.mode, first: ("固定像素", SizingMode.fixed), second: ("屏幕比例", SizingMode.ratio))
                        if state.config.sizing.mode == .fixed {
                            rowDivider
                            settingsRow("目标尺寸") {
                                HStack(spacing: 10) {
                                    sizeStepperPair(width: $state.config.sizing.width, height: $state.config.sizing.height)
                                    resetSizeButton(state: state)
                                }
                            }
                            openFinderWindowsRows(state: state)
                        } else {
                            rowDivider; ratioSliderRow("宽度比例", value: $state.config.sizing.widthRatio)
                            rowDivider; ratioSliderRow("高度比例", value: $state.config.sizing.heightRatio)
                        }
                    }

                    settingsSection("窗口位置", icon: "macwindow") {
                        settingsRow("定位方式") {
                            Picker("", selection: $state.config.placement.mode) {
                                Text("多窗口错位").tag(PlacementMode.cascade)
                                Text("屏幕居中").tag(PlacementMode.center)
                                Text("保持原位置").tag(PlacementMode.keepOrigin)
                            }
                            .labelsHidden().frame(width: 148)
                        }
                        rowDivider
                        settingsRow("屏幕最小边距") {
                            CompactNumberStepper(suffix: "pt", value: $state.config.placement.screenMargin, range: 0...120, step: 4, fieldWidth: 52)
                        }
                        if state.config.placement.mode == .cascade {
                            rowDivider
                            settingsRow("错位偏移") {
                                HStack(spacing: 12) {
                                    CompactNumberStepper(prefix: "水平", value: $state.config.placement.cascadeOffsetX, range: 0...120, step: 4, fieldWidth: 48)
                                    CompactNumberStepper(prefix: "垂直", value: $state.config.placement.cascadeOffsetY, range: 0...120, step: 4, fieldWidth: 48)
                                }
                            }
                        }
                    }

                    settingsSection("文件选择窗口（打开 / 存储）", icon: "folder.badge.gearshape") {
                        toggleRow("自动调整各应用的文件选择框", isOn: $state.config.fileDialogs.enabled)
                        if state.config.fileDialogs.enabled {
                            rowDivider
                            segmentedRow("尺寸策略", selection: $state.config.fileDialogs.useSameSizeAsFinder, first: ("独立尺寸", false), second: ("跟随 Finder", true))
                            if !state.config.fileDialogs.useSameSizeAsFinder {
                                rowDivider
                                settingsRow("目标尺寸") { sizeStepperPair(width: $state.config.fileDialogs.width, height: $state.config.fileDialogs.height) }
                                rowDivider
                                settingsRow("快捷预设") {
                                    HStack(spacing: 6) {
                                        presetChipRow(fileDialogPresets, selectedWidth: state.config.fileDialogs.width, selectedHeight: state.config.fileDialogs.height, onSelect: state.applyFileDialogPreset)
                                    }
                                }
                            }
                        }
                    }

                    settingsSection("后台与启动", icon: "power") {
                        toggleRow("登录 macOS 时自动在后台启动", isOn: Binding(get: { state.launchAtLoginEnabled }, set: { state.setLaunchAtLogin($0) }))
                        if let note = state.launchAtLoginStatusNote { cardNoticeRow(note, color: .orange) }
                        if let event = state.lastResizeEvent {
                            rowDivider
                            settingsRow("最近调整") {
                                Text("「\(event.title)」 \(Int(event.fromFrame.width))×\(Int(event.fromFrame.height)) → \(Int(event.toFrame.width))×\(Int(event.toFrame.height))")
                                    .font(.callout.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                            }
                        }
                        if let err = state.saveError { cardNoticeRow("保存配置失败：\(err)", color: .red) }
                    }
                }
                .padding(.horizontal, 20).padding(.bottom, 16)
                .animation(.spring(response: 0.22, dampingFraction: 0.88), value: state.config)
                .animation(.spring(response: 0.22, dampingFraction: 0.88), value: state.openFinderWindows.map(\.id))
            }
            Divider()
            HStack(spacing: 12) {
                Button("退出应用") { state.quitApp() }.buttonStyle(.bordered).controlSize(.regular)
                Spacer()
                Text("关闭窗口后静默后台运行").font(.callout).foregroundStyle(.secondary)
                Button("转入后台运行") { state.hideToBackground() }.buttonStyle(.borderedProminent).controlSize(.regular)
            }
            .padding(.horizontal, 20).padding(.vertical, 12).background(.bar)
        }
    }

    private var statusColor: Color { !state.isAccessibilityTrusted ? .orange : !state.config.enabled ? .secondary : (state.isFinderAttached ? .green : .yellow) }

    private var statusText: String {
        if !state.isAccessibilityTrusted { return "等待辅助功能权限" }
        if !state.config.enabled { return "已暂停自动调整" }
        guard state.isFinderAttached else { return "正在连接 Finder…" }
        return state.resizedCount > 0 ? "正在监听 Finder · 本次已调整 \(state.resizedCount) 次" : "正在监听 Finder 新窗口"
    }
}

// MARK: - Design System Primitives

private extension View {
    func cardSurface(cornerRadius: CGFloat = 11) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return background(Color(nsColor: .controlBackgroundColor), in: shape)
            .overlay(shape.strokeBorder(Color(nsColor: .separatorColor).opacity(0.45), lineWidth: 1))
    }
}

@MainActor @ViewBuilder private func settingsSection<C: View>(_ title: String, icon: String, @ViewBuilder content: () -> C) -> some View {
    VStack(alignment: .leading, spacing: 6) {
        Label(title, systemImage: icon).font(.callout.weight(.semibold)).foregroundStyle(.secondary).padding(.leading, 4)
        VStack(spacing: 0) { content() }.cardSurface()
    }
}

@MainActor @ViewBuilder private func settingsRow<C: View>(_ title: String, @ViewBuilder control: () -> C) -> some View {
    HStack(spacing: 12) {
        Text(title).font(.body).foregroundStyle(.primary).fixedSize(horizontal: true, vertical: false)
        Spacer(minLength: 8)
        control()
    }
    .padding(.horizontal, 14).padding(.vertical, 10)
}

@MainActor @ViewBuilder private func toggleRow(_ title: String, isOn: Binding<Bool>) -> some View {
    settingsRow(title) { Toggle("", isOn: isOn).toggleStyle(.switch).labelsHidden() }
}

@MainActor @ViewBuilder private func segmentedRow<T: Hashable>(_ title: String, selection: Binding<T>, first: (String, T), second: (String, T)) -> some View {
    settingsRow(title) {
        Picker("", selection: selection) { Text(first.0).tag(first.1); Text(second.0).tag(second.1) }
            .pickerStyle(.segmented).labelsHidden().frame(width: 190)
    }
}

@MainActor @ViewBuilder private func surfaceCard<C: View>(@ViewBuilder content: () -> C) -> some View {
    VStack(alignment: .leading, spacing: 6) { content() }.padding(14).frame(maxWidth: .infinity, alignment: .leading).cardSurface()
}

@MainActor @ViewBuilder private func stepCopy(_ title: String, _ subtitle: String) -> some View {
    VStack(alignment: .leading, spacing: 2) {
        Text(title).font(.headline)
        Text(subtitle).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

@MainActor @ViewBuilder private func cardNoticeRow(_ text: String, color: Color, icon: String? = nil) -> some View {
    rowDivider
    HStack {
        if let icon { Image(systemName: icon).foregroundStyle(color) }
        Text(text).foregroundStyle(color); Spacer()
    }
    .font(.callout).padding(.horizontal, 14).padding(.vertical, 8)
}

@MainActor @ViewBuilder private func permissionButtons(_ primaryTitle: String, state: AppState) -> some View {
    HStack(spacing: 6) {
        Button(primaryTitle) { state.requestAccessibilityPermission() }.buttonStyle(.borderedProminent).controlSize(.regular)
        Button("打开设置") { state.openAccessibilitySettings() }.buttonStyle(.bordered).controlSize(.regular)
    }
    .fixedSize()
}

@MainActor @ViewBuilder private func resetSizeButton(state: AppState) -> some View {
    Button("重置") { state.resetFinderSize() }
        .buttonStyle(.bordered).controlSize(.regular).fixedSize()
        .disabled(state.isDefaultFinderSize)
        .help("重置为默认尺寸 1280×820")
}

@MainActor @ViewBuilder private func openFinderWindowsRows(state: AppState) -> some View {
    if !state.isAccessibilityTrusted {
        rowDivider
        HStack(spacing: 8) {
            Image(systemName: "macwindow").foregroundStyle(.tertiary)
            Text("授予辅助功能权限后可实时读取已打开的 Finder 窗口").font(.callout).foregroundStyle(.secondary)
            Spacer()
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
    } else if state.openFinderWindows.isEmpty {
        rowDivider
        HStack(spacing: 8) {
            Image(systemName: "macwindow").foregroundStyle(.tertiary)
            Text("当前没有已打开的 Finder 窗口").font(.callout).foregroundStyle(.secondary)
            Spacer()
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
    } else {
        ForEach(state.openFinderWindows) { win in
            rowDivider
            HStack(spacing: 10) {
                Image(systemName: "folder.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(Color.accentColor.opacity(0.85))
                Text(win.title)
                    .font(.body)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 8)
                Text(verbatim: "\(win.width) × \(win.height)")
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .fixedSize()
                Button("应用") { state.applyOpenFinderWindow(win) }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                    .fixedSize()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
        }
    }
}

@MainActor @ViewBuilder private func ratioSliderRow(_ title: String, value: Binding<Double>) -> some View {
    settingsRow(title) {
        HStack(spacing: 10) {
            Slider(value: value, in: 0.35...1.0, step: 0.05).frame(width: 176)
            Text("\(Int((value.wrappedValue * 100).rounded()))%").font(.callout.monospacedDigit()).foregroundStyle(.secondary).frame(width: 40, alignment: .trailing)
        }
    }
}

@MainActor @ViewBuilder private func sizeStepperPair(width: Binding<Double>, height: Binding<Double>, suffix: String? = nil, spacing: CGFloat = 10, showMultiply: Bool = true) -> some View {
    HStack(spacing: spacing) {
        CompactNumberStepper(prefix: "宽", suffix: suffix, value: width, range: 640...4096, step: 20)
        if showMultiply { Text("×").font(.callout).foregroundStyle(.tertiary) }
        CompactNumberStepper(prefix: "高", suffix: suffix, value: height, range: 420...2560, step: 20)
    }
}

@MainActor @ViewBuilder private func presetChipRow(_ presets: [SizePreset], selectedWidth: Double?, selectedHeight: Double?, onSelect: @escaping (Double, Double) -> Void) -> some View {
    ForEach(presets) { preset in
        let selected = selectedWidth.map { Int($0) == Int(preset.width) } == true && selectedHeight.map { Int($0) == Int(preset.height) } == true
        Button { onSelect(preset.width, preset.height) } label: {
            let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
            Text(preset.label).font(.callout.monospacedDigit().weight(selected ? .semibold : .regular))
                .fixedSize()
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(selected ? Color.accentColor.opacity(0.20) : Color.primary.opacity(0.06), in: shape)
                .overlay(shape.strokeBorder(selected ? Color.accentColor.opacity(0.65) : Color.primary.opacity(0.08), lineWidth: 1))
                .foregroundStyle(selected ? Color.accentColor : Color.primary)
        }
        .buttonStyle(.plain)
    }
}

@MainActor @ViewBuilder private func stepBadge(_ number: Int, done: Bool) -> some View {
    ZStack {
        Circle().fill((done ? Color.green : Color.accentColor).opacity(0.16))
        if done { Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(.green) }
        else { Text("\(number)").font(.system(size: 12, weight: .semibold, design: .rounded)).foregroundStyle(Color.accentColor) }
    }
    .frame(width: 24, height: 24)
}

@MainActor @ViewBuilder private func appBadgeIcon(size: CGFloat) -> some View {
    ZStack {
        RoundedRectangle(cornerRadius: size * 0.225, style: .continuous).fill(
            LinearGradient(colors: [Color(red: 0.49, green: 0.23, blue: 0.93), Color(red: 0.30, green: 0.26, blue: 0.88)], startPoint: .topLeading, endPoint: .bottomTrailing)
        )
        Image(systemName: "arrow.up.left.and.arrow.down.right").font(.system(size: size * 0.44, weight: .semibold)).foregroundStyle(.white)
    }
    .frame(width: size, height: size).shadow(color: .black.opacity(0.18), radius: 5, y: 2)
}

private struct ToastBubble: View {
    let feedback: CaptureFeedback
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: feedback.isSuccess ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(feedback.isSuccess ? .green : .orange)
            Text(feedback.message)
                .font(.callout.weight(.medium).monospacedDigit())
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(Color(nsColor: .separatorColor).opacity(0.65), lineWidth: 1))
        .shadow(color: .black.opacity(0.24), radius: 12, y: 4)
        .onTapGesture(perform: onDismiss)
        .accessibilityAddTraits(.isButton)
    }
}

private struct CompactNumberStepper: View {
    var prefix: String? = nil, suffix: String? = nil
    @Binding var value: Double
    let range: ClosedRange<Double>
    var step: Double = 20, fieldWidth: CGFloat = 58

    var body: some View {
        HStack(spacing: 5) {
            if let prefix { Text(prefix).font(.callout).foregroundStyle(.secondary).fixedSize() }
            TextField("", value: Binding(get: { Int(value.rounded()) }, set: { value = min(max(Double($0), range.lowerBound), range.upperBound) }), format: .number.grouping(.never))
                .labelsHidden().textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing).monospacedDigit().frame(width: fieldWidth)
            if let suffix { Text(suffix).font(.callout).foregroundStyle(.secondary).fixedSize() }
            Stepper("", value: $value, in: range, step: step).labelsHidden().fixedSize()
        }
        .fixedSize()
    }
}
