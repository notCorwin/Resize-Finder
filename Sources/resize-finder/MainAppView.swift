import ResizeFinderCore
import SwiftUI

@MainActor private var rowDivider: some View { Divider().padding(.leading, 14) }

struct MainAppView: View {
    @ObservedObject var state: AppState
    var onContentHeightChange: ((CGFloat) -> Void)? = nil

    var body: some View {
        Group {
            if state.hasCompletedOnboarding { SettingsView(state: state) }
            else { OnboardingView(state: state) }
        }
        .frame(width: 540)
        .fixedSize(horizontal: false, vertical: true)
        .onHeightChange { onContentHeightChange?($0) }
        .overlay(alignment: .bottom) {
            if let feedback = state.captureFeedback {
                ToastBubble(feedback: feedback) { state.dismissCaptureFeedback() }
                    .padding(.horizontal, 20)
                    .padding(.bottom, state.hasCompletedOnboarding ? 62 : 70)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.28, dampingFraction: 0.86), value: state.captureFeedback)
    }
}

// MARK: - Onboarding View

private struct OnboardingView: View {
    @ObservedObject var state: AppState
    @State private var wantLaunchAtLogin = true

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 14) {
                    appBadgeIcon(size: 48)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("欢迎使用 Resize Finder").font(.title2.weight(.semibold))
                        Text("自动统一新打开 Finder 窗口的尺寸与位置，设置完成后静默在后台运行。")
                            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.top, 16).padding(.bottom, 2)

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
                            resetSizeButton(state: state, mode: .fixed)
                        }
                        HStack {
                            sizeFieldPair(sizing: $state.config.sizing, mode: .fixed, spacing: 14, showMultiply: false)
                            Spacer()
                        }
                        .padding(.leading, 36)
                        if !state.openFinderWindowGroups.isEmpty {
                            VStack(spacing: 6) {
                                ForEach(state.openFinderWindowGroups) { group in
                                    HStack(spacing: 8) {
                                        Image(systemName: "folder.fill").font(.system(size: 12)).foregroundStyle(Color.accentColor.opacity(0.85))
                                        Text(group.title).font(.callout).lineLimit(1).truncationMode(.middle)
                                        Spacer(minLength: 8)
                                        Text(verbatim: "\(group.size.width) × \(group.size.height)").font(.callout.monospacedDigit()).foregroundStyle(.secondary).fixedSize()
                                        Button("应用") { state.applyOpenFinderWindowGroup(group) }.buttonStyle(.bordered).controlSize(.regular).fixedSize()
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

    var body: some View {
        let mode = state.config.sizing.mode
        VStack(spacing: 0) {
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

            VStack(spacing: 14) {
                settingsSection {
                    segmentedRow("尺寸模式", selection: $state.config.sizing.mode, first: ("固定像素", SizingMode.fixed), second: ("屏幕比例", SizingMode.ratio))
                    rowDivider
                    settingsRow("目标尺寸") {
                        HStack(spacing: 10) {
                            sizeFieldPair(sizing: $state.config.sizing, mode: mode)
                            resetSizeButton(state: state, mode: mode)
                        }
                        .id(mode)
                    }
                    rowDivider
                    toggleRow("包括文件选择窗口", isOn: $state.config.fileDialogs.enabled)
                    if mode == .fixed { openFinderWindowsRows(state: state) }
                }

                settingsSection {
                    toggleRow("总是居中 Finder 窗口", isOn: $state.config.placement.alwaysCenter)
                }

                settingsSection {
                    toggleRow("登录 macOS 时自动在后台启动", isOn: Binding(get: { state.launchAtLoginEnabled }, set: { state.setLaunchAtLogin($0) }))
                    if let note = state.launchAtLoginStatusNote { cardNoticeRow(note, color: .orange) }
                    if let err = state.saveError { cardNoticeRow("保存配置失败：\(err)", color: .red) }
                }
            }
            .padding(.horizontal, 20).padding(.bottom, 16)
            Divider()
            HStack(spacing: 12) {
                Button("退出应用") { state.quitApp() }.buttonStyle(.bordered).controlSize(.regular)
                Spacer()
                Button("转入后台运行") { state.hideToBackground() }.buttonStyle(.borderedProminent).controlSize(.regular)
            }
            .padding(.horizontal, 20).padding(.vertical, 12).background(.bar)
        }
        .padding(.top, 14)
    }
}

// MARK: - Design System Primitives

private extension View {
    func cardSurface(cornerRadius: CGFloat = 11) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return background(Color(nsColor: .controlBackgroundColor), in: shape)
            .overlay(shape.strokeBorder(Color(nsColor: .separatorColor).opacity(0.45), lineWidth: 1))
    }

    @ViewBuilder
    func onValueChange<V: Equatable>(of value: V, perform: @escaping (V) -> Void) -> some View {
        if #available(macOS 14.0, *) {
            onChange(of: value) { _, newValue in perform(newValue) }
        } else {
            onChange(of: value, perform: perform)
        }
    }

    @ViewBuilder
    func onHeightChange(_ perform: @escaping (CGFloat) -> Void) -> some View {
        background(
            GeometryReader { geo in
                if #available(macOS 14.0, *) {
                    Color.clear
                        .onAppear { perform(geo.size.height) }
                        .onChange(of: geo.size.height) { _, newValue in perform(newValue) }
                } else {
                    Color.clear
                        .onAppear { perform(geo.size.height) }
                        .onChange(of: geo.size.height) { perform($0) }
                }
            }
        )
    }
}

@MainActor private func settingsSection<C: View>(@ViewBuilder content: () -> C) -> some View {
    VStack(spacing: 0, content: content).cardSurface()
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

@MainActor @ViewBuilder private func resetSizeButton(state: AppState, mode: SizingMode) -> some View {
    Button {
        state.resetFinderSize(in: mode)
    } label: {
        Label("重置", systemImage: "arrow.counterclockwise")
            .labelStyle(.iconOnly)
    }
    .buttonStyle(.bordered).controlSize(.regular).fixedSize()
    .disabled(state.isDefaultFinderSize(in: mode))
    .help("重置为当前模式的默认宽高")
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
    } else if state.openFinderWindowGroups.isEmpty {
        rowDivider
        HStack(spacing: 8) {
            Image(systemName: "macwindow").foregroundStyle(.tertiary)
            Text("当前没有已打开的 Finder 窗口").font(.callout).foregroundStyle(.secondary)
            Spacer()
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
    } else {
        ForEach(state.openFinderWindowGroups) { group in
            rowDivider
            HStack(spacing: 10) {
                Image(systemName: "folder.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(Color.accentColor.opacity(0.85))
                Text(group.title)
                    .font(.body)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 8)
                Text(verbatim: "\(group.size.width) × \(group.size.height)")
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .fixedSize()
                Button("应用") { state.applyOpenFinderWindowGroup(group) }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                    .fixedSize()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
        }
    }
}

@MainActor private func percentBinding(for ratio: Binding<Double>) -> Binding<Double> {
    Binding(get: { (ratio.wrappedValue * 100).rounded() }, set: { ratio.wrappedValue = $0 / 100 })
}

@MainActor @ViewBuilder private func sizeFieldPair(
    sizing: Binding<SizingConfig>, mode: SizingMode, spacing: CGFloat = 10, showMultiply: Bool = true
) -> some View {
    let fixed = mode == .fixed
    let suffix = fixed ? "px" : "%"
    let minWidth = min(max(sizing.wrappedValue.minWidth, 1), 4096)
    let minHeight = min(max(sizing.wrappedValue.minHeight, 1), 2560)
    HStack(spacing: spacing) {
        CompactNumberField(
            prefix: "宽", suffix: suffix, value: fixed ? sizing.width : percentBinding(for: sizing.widthRatio),
            range: fixed ? minWidth...4096 : 35...100
        )
        if showMultiply { Text("×").font(.callout).foregroundStyle(.tertiary) }
        CompactNumberField(
            prefix: "高", suffix: suffix, value: fixed ? sizing.height : percentBinding(for: sizing.heightRatio),
            range: fixed ? minHeight...2560 : 35...100
        )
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

private struct CompactNumberField: View {
    let prefix: String
    let suffix: String
    @Binding var value: Double
    let range: ClosedRange<Double>

    @State private var text: String
    @FocusState private var isFocused: Bool

    init(prefix: String, suffix: String, value: Binding<Double>, range: ClosedRange<Double>) {
        self.prefix = prefix
        self.suffix = suffix
        self._value = value
        self.range = range
        self._text = State(initialValue: String(Int(value.wrappedValue.rounded())))
    }

    var body: some View {
        HStack(spacing: 5) {
            Text(prefix).font(.callout).foregroundStyle(.secondary).fixedSize()
            TextField("", text: $text)
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .multilineTextAlignment(.center)
                .monospacedDigit()
                .frame(width: 58)
                .focused($isFocused)
                .onSubmit(commitAndNormalize)
                .onValueChange(of: text) { newText in
                    let digitsOnly = String(newText.filter { $0.isASCII && $0.isNumber }.prefix(5))
                    if digitsOnly != newText {
                        text = digitsOnly
                        return
                    }
                    if let parsed = Int(digitsOnly) {
                        let candidate = Double(parsed)
                        if range.contains(candidate) && value.rounded() != candidate {
                            value = candidate
                        }
                    }
                }
                .onValueChange(of: isFocused) { focused in
                    if !focused { commitAndNormalize() }
                }
                .onValueChange(of: value) { newValue in
                    let formatted = String(Int(newValue.rounded()))
                    if Int(text) != Int(newValue.rounded()) {
                        text = formatted
                    }
                }
                .onDisappear(perform: commitAndNormalize)
            Text(suffix).font(.callout).foregroundStyle(.secondary).fixedSize()
        }
        .fixedSize()
    }

    private func commitAndNormalize() {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let parsed = Int(trimmed) {
            let clamped = min(max(Double(parsed), range.lowerBound), range.upperBound)
            if value != clamped { value = clamped }
            text = String(Int(clamped.rounded()))
        } else {
            text = String(Int(value.rounded()))
        }
    }
}
