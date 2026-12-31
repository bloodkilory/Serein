import AppKit
import SwiftUI

extension Color {
    /// 双外观次级文字色：浅色模式下略深于系统默认 secondaryLabelColor，增强对比度模式下进一步加深，确保小字满足 WCAG AA 4.5:1。
    static let sereinSecondary = Color(nsColor: NSColor(name: nil) { appearance in
        let best = appearance.bestMatch(from: [
            .accessibilityHighContrastDarkAqua,
            .accessibilityHighContrastAqua,
            .darkAqua,
            .aqua
        ])
        switch best {
        case .accessibilityHighContrastDarkAqua:
            return NSColor(white: 0.90, alpha: 0.92)
        case .accessibilityHighContrastAqua:
            return NSColor(white: 0, alpha: 0.80)
        case .darkAqua:
            return NSColor.secondaryLabelColor
        default:
            return NSColor(white: 0, alpha: 0.62)
        }
    })
}

/// 统一的弹窗/浮窗背景层：尊重「减少透明度」，同时在 macOS 26+ 保留柔和材质通透感与可读性。
struct SereinSurfaceBackground: View {
    var tintOpacityLight: Double = 0.62
    var tintOpacityDark: Double = 0.56

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        let shouldOpaque = reduceTransparency || NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        Group {
            if shouldOpaque {
                Color(nsColor: .windowBackgroundColor)
            } else {
                ZStack {
                    Rectangle().fill(.regularMaterial)
                    Color(nsColor: .windowBackgroundColor)
                        .opacity(colorScheme == .dark ? tintOpacityDark : tintOpacityLight)
                }
            }
        }
        .ignoresSafeArea()
    }
}

extension View {
    /// macOS 26+ Liquid Glass 滚动边缘柔和过渡；旧系统平滑降级为原生行为。
    @ViewBuilder
    func sereinScrollEdge() -> some View {
        if #available(macOS 26.0, *) {
            self.scrollEdgeEffectStyle(.soft, for: .all)
        } else {
            self
        }
    }
}

extension MeterTone {
    static func toneColor(_ tone: MeterTone) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            tone.color(dark: appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua)
        })
    }

    static func buttonFillColor(_ tone: MeterTone) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            tone.buttonFill(dark: appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua)
        })
    }
}

/// 扫描与卸载分类共用同一套语义图标和分段色板。
enum CategoryVisual {
    static func icon(for category: String) -> String {
        if let resolved = ScanCategory.resolve(category) {
            return icon(for: resolved)
        }
        if category == L10n.tr("stage.uninstall.caches_logs") { return "square.stack.3d.up" }
        if category == L10n.tr("stage.uninstall.data_containers") { return "archivebox" }
        if category == L10n.tr("stage.uninstall.launch_items") { return "bolt.circle" }
        return "doc"
    }

    static func icon(for category: ScanCategory) -> String {
        switch category {
        case .webCache: "globe"
        case .appCache: "square.stack.3d.up"
        case .devDownloadCache: "shippingbox"
        case .gradleCache: "hammer"
        case .gradleDist: "arrow.down.circle"
        case .steamCache: "gamecontroller"
        case .oldDiagnostics: "waveform.path.ecg"
        case .rotatedLogs: "doc.text"
        case .xcodeIntermediates: "wrench.and.screwdriver"
        case .xcodeDeviceSupport: "cpu"
        case .simulators: "iphone"
        case .duplicateInstallers: "doc.on.doc"
        case .downloadedInstallers: "arrow.down.doc"
        case .lemonResidue: "trash.slash"
        case .application: "app.badge"
        case .appLogs: "doc.plaintext"
        case .windowState: "macwindow"
        case .preferences: "slider.horizontal.3"
        case .appData: "folder"
        case .appWebData: "network"
        case .appContainers: "archivebox"
        case .appLaunchItems: "bolt.circle"
        }
    }

    static func itemIcon(for item: FileCandidate) -> String {
        if item.simulatorID != nil { return "iphone" }
        if item.requiresAdministrator { return "lock.doc" }
        return icon(for: item.categoryID)
    }

    static func segmentColor(index: Int, isOther: Bool, dark: Bool) -> Color {
        if isOther { return dark ? Color.white.opacity(0.42) : Color.black.opacity(0.48) }
        switch index {
        case 0: return dark ? Color(red: 0.38, green: 0.66, blue: 0.98) : Color(red: 0.12, green: 0.41, blue: 0.78)
        case 1: return dark ? Color(red: 0.96, green: 0.66, blue: 0.28) : Color(red: 0.62, green: 0.29, blue: 0.01)
        case 2: return dark ? Color(red: 0.29, green: 0.82, blue: 0.66) : Color(red: 0.04, green: 0.43, blue: 0.33)
        default: return dark ? Color(red: 0.66, green: 0.56, blue: 0.98) : Color(red: 0.37, green: 0.26, blue: 0.76)
        }
    }

    static func stableColor(for category: String, dark: Bool) -> Color? {
        guard let resolved = ScanCategory.resolve(category) else { return nil }
        return stableColor(for: resolved, dark: dark)
    }

    static func stableColor(for category: ScanCategory, dark: Bool) -> Color? {
        switch category {
        case .simulators: return MeterTone.toneColor(.critical)
        case .lemonResidue: return MeterTone.toneColor(.warning)
        case .application, .gradleCache, .gradleDist: return segmentColor(index: 0, isOther: false, dark: dark)
        case .xcodeDeviceSupport, .appCache, .steamCache: return segmentColor(index: 1, isOther: false, dark: dark)
        case .devDownloadCache, .xcodeIntermediates, .appData: return segmentColor(index: 2, isOther: false, dark: dark)
        case .webCache, .appContainers, .rotatedLogs, .oldDiagnostics, .downloadedInstallers, .duplicateInstallers: return segmentColor(index: 3, isOther: false, dark: dark)
        default: return nil
        }
    }

    static func color(for segment: StorageSegment, index: Int, dark: Bool) -> Color {
        if segment.isOther { return segmentColor(index: index, isOther: true, dark: dark) }
        return stableColor(for: segment.category, dark: dark) ?? segmentColor(index: index, isOther: false, dark: dark)
    }

    static func color(for category: String, in segments: [StorageSegment], dark: Bool) -> Color? {
        if let resolved = ScanCategory.resolve(category) {
            if resolved == .simulators { return MeterTone.toneColor(.critical) }
            if resolved == .lemonResidue { return MeterTone.toneColor(.warning) }
        }
        guard let index = segments.firstIndex(where: { !$0.isOther && $0.category == category }) else {
            return nil
        }
        return stableColor(for: category, dark: dark) ?? segmentColor(index: index, isOther: false, dark: dark)
    }
}

private struct AnimationsActiveKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    var sereinAnimationsActive: Bool {
        get { self[AnimationsActiveKey.self] }
        set { self[AnimationsActiveKey.self] = newValue }
    }
}

enum MotionFeedback {
    static var reduceMotion: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    static var snappy: Animation? {
        reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.84)
    }

    static var bouncy: Animation? {
        reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.68)
    }

    static var quick: Animation? {
        reduceMotion ? nil : .easeOut(duration: 0.15)
    }

    static var trayEnter: Animation? {
        reduceMotion ? nil : .spring(response: 0.26, dampingFraction: 0.84)
    }

    static var trayExit: Animation? {
        reduceMotion ? nil : .easeIn(duration: 0.16)
    }

    @MainActor
    static func haptic(_ pattern: NSHapticFeedbackManager.FeedbackPattern) {
        NSHapticFeedbackManager.defaultPerformer.perform(pattern, performanceTime: .now)
    }
}

/// 轻磨砂玻璃卡片表面，带顶部镜面高光渐变描边；增强对比度模式下自动加粗边缘区分。
struct GlassCardModifier: ViewModifier {
    let cornerRadius: CGFloat
    let tint: Color?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let dark = colorScheme == .dark
        let increased = contrast == .increased
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let topEdge = Color.white.opacity(dark ? (increased ? 0.34 : 0.17) : (increased ? 0.90 : 0.72))
        let midEdge = Color.primary.opacity(dark ? (increased ? 0.28 : 0.07) : (increased ? 0.26 : 0.06))
        let bottomEdge = Color.primary.opacity(dark ? (increased ? 0.36 : 0.14) : (increased ? 0.32 : 0.11))

        content
            .background {
                ZStack {
                    shape.fill(Color.primary.opacity(dark ? 0.055 : 0.04))
                    if let tint {
                        shape.fill(tint.opacity(dark ? 0.06 : 0.045))
                    }
                }
            }
            .overlay {
                shape
                    .strokeBorder(
                        LinearGradient(
                            colors: [topEdge, midEdge, bottomEdge],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: increased ? 1.25 : 1
                    )
                    .allowsHitTesting(false)
            }
            .shadow(color: .black.opacity(dark ? 0.22 : 0.045), radius: 7, y: 2)
    }
}

extension View {
    func glassCard(cornerRadius: CGFloat = 12, tint: Color? = nil) -> some View {
        modifier(GlassCardModifier(cornerRadius: cornerRadius, tint: tint))
    }
}

/// 高对比度胶囊开关样式：窗口失焦时仍保持明确色彩区分（开启态不褪成灰底）。
struct AccentSwitchToggleStyle: ToggleStyle {
    var onColor: Color
    var compact: Bool = false
    var showLabel: Bool = true

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let dark = colorScheme == .dark
        let increased = contrast == .increased
        let trackWidth: CGFloat = compact ? 28 : 34
        let trackHeight: CGFloat = compact ? 16 : 20
        let knobSize: CGFloat = compact ? 12 : 16
        let offset = (trackWidth - trackHeight) / 2
        let offTrack = dark ? Color.white.opacity(increased ? 0.56 : 0.42) : Color.black.opacity(increased ? 0.66 : 0.50)

        HStack(spacing: showLabel ? 5 : 0) {
            if showLabel {
                configuration.label
            }
            Button {
                guard isEnabled else { return }
                MotionFeedback.haptic(.alignment)
                withAnimation(MotionFeedback.snappy) {
                    configuration.isOn.toggle()
                }
            } label: {
                ZStack {
                    Capsule()
                        .fill(configuration.isOn ? onColor : offTrack)
                        .frame(width: trackWidth, height: trackHeight)
                        .overlay {
                            Capsule()
                                .strokeBorder(
                                    configuration.isOn
                                        ? Color.white.opacity(0.22)
                                        : Color.primary.opacity(dark ? 0.28 : 0.34),
                                    lineWidth: configuration.isOn ? 0.75 : 1
                                )
                        }
                    Circle()
                        .fill(.white)
                        .frame(width: knobSize, height: knobSize)
                        .shadow(color: .black.opacity(0.20), radius: 1.5, y: 0.75)
                        .offset(x: configuration.isOn ? offset : -offset)
                }
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityValue(configuration.isOn ? L10n.tr("common.toggle.on") : L10n.tr("common.toggle.off"))
            .sereinToggleTrait()
        }
        .accessibilityElement(children: .combine)
        .opacity(isEnabled ? 1 : 0.45)
    }
}

private extension View {
    @ViewBuilder
    func sereinToggleTrait() -> some View {
        if #available(macOS 14.0, *) {
            accessibilityAddTraits(.isToggle)
        } else {
            self
        }
    }
}

/// 统一连续圆角操作按钮样式，与主按钮保持一致的圆角和高度节奏。
struct SubtlePillButtonStyle: ButtonStyle {
    var tint: Color? = nil
    var active: Bool = false
    var compact: Bool = false
    var iconOnly: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        BodyView(configuration: configuration, tint: tint, active: active, compact: compact, iconOnly: iconOnly)
    }

    private struct BodyView: View {
        let configuration: Configuration
        let tint: Color?
        let active: Bool
        let compact: Bool
        let iconOnly: Bool
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.colorScheme) private var colorScheme
        @Environment(\.colorSchemeContrast) private var contrast
        @State private var isHovered = false

        var body: some View {
            let dark = colorScheme == .dark
            let increased = contrast == .increased
            let accent = tint ?? Color.accentColor
            let height: CGFloat = compact ? 24 : 29
            let shape = RoundedRectangle(cornerRadius: compact ? 7 : 8, style: .continuous)
            let fill: Color = {
                if active { return accent.opacity(isHovered ? 0.22 : (increased ? 0.20 : 0.15)) }
                if configuration.isPressed && isEnabled { return Color.primary.opacity(0.13) }
                if isHovered && isEnabled { return Color.primary.opacity(dark ? 0.11 : 0.085) }
                return Color.primary.opacity(dark ? (increased ? 0.11 : 0.075) : (increased ? 0.085 : 0.055))
            }()
            let stroke = active
                ? accent.opacity(dark ? (increased ? 0.68 : 0.45) : (increased ? 0.60 : 0.36))
                : Color.primary.opacity(isHovered ? (increased ? 0.34 : 0.18) : (increased ? 0.28 : 0.11))

            configuration.label
                .lineLimit(1)
                .font(.system(size: compact ? 11 : 12, weight: .medium))
                .foregroundStyle(active ? accent : .primary)
                .padding(.horizontal, iconOnly ? 0 : (compact ? 9 : 12))
                .frame(width: iconOnly ? height : nil, height: height)
                .background(fill, in: shape)
                .overlay {
                    shape.strokeBorder(stroke, lineWidth: 1)
                }
                .scaleEffect(configuration.isPressed && isEnabled && !MotionFeedback.reduceMotion ? 0.965 : 1)
                .opacity(isEnabled ? 1 : 0.48)
                .animation(MotionFeedback.quick, value: configuration.isPressed)
                .animation(MotionFeedback.quick, value: isHovered)
                .animation(MotionFeedback.quick, value: active)
                .onHover { isHovered = $0 }
        }
    }
}

/// 保持高对比度的实色主按钮样式，带顶部镜面高光与轻着色投影，失焦时不褪成灰底。
struct ProminentFillButtonStyle: ButtonStyle {
    let fill: Color

    func makeBody(configuration: Configuration) -> some View {
        BodyView(configuration: configuration, fill: fill)
    }

    private struct BodyView: View {
        let configuration: Configuration
        let fill: Color
        @Environment(\.isEnabled) private var isEnabled
        @State private var isHovered = false

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
            configuration.label
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .frame(height: 29)
                .background(
                    ZStack {
                        shape.fill(fill)
                        shape.fill(
                            LinearGradient(
                                colors: [Color.white.opacity(0.06), .clear, Color.black.opacity(0.08)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        if isHovered && isEnabled && !configuration.isPressed {
                            shape.fill(Color.white.opacity(0.09))
                        }
                        if configuration.isPressed && isEnabled {
                            shape.fill(Color.black.opacity(0.12))
                        }
                    }
                )
                .overlay {
                    shape.strokeBorder(
                        LinearGradient(
                            colors: [Color.white.opacity(0.32), Color.white.opacity(0.05)],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 0.85
                    )
                }
                .shadow(color: fill.opacity(isEnabled ? 0.28 : 0), radius: 6, y: 2)
                .scaleEffect(configuration.isPressed && isEnabled && !MotionFeedback.reduceMotion ? 0.97 : 1)
                .opacity(isEnabled ? 1 : 0.42)
                .animation(MotionFeedback.quick, value: configuration.isPressed)
                .animation(MotionFeedback.quick, value: isHovered)
                .onHover { isHovered = $0 }
        }
    }
}

/// 等宽数字文本（避免 macOS 27 上 `.contentTransition(.numericText)` 经 `RBInterpolatedDisplayListContents`
/// 软件光栅化持续泄漏 `CGGlyphBuilderLockBitmaps` 永久字形缓存并占高 CPU）。
struct RollingMetricText: View {
    let text: String
    let numericValue: Double
    let countsDown: Bool

    var body: some View {
        Text(text)
            .monospacedDigit()
    }
}

enum CheckState: Equatable {
    case off, mixed, on
}

struct CheckmarkShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX + rect.width * 0.14, y: rect.minY + rect.height * 0.54))
        path.addLine(to: CGPoint(x: rect.minX + rect.width * 0.42, y: rect.minY + rect.height * 0.80))
        path.addLine(to: CGPoint(x: rect.minX + rect.width * 0.88, y: rect.minY + rect.height * 0.22))
        return path
    }
}

struct MinusShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let midY = rect.midY
        path.move(to: CGPoint(x: rect.minX + rect.width * 0.16, y: midY))
        path.addLine(to: CGPoint(x: rect.minX + rect.width * 0.84, y: midY))
        return path
    }
}

/// 自定义精密圆角弹性选择框：笔画自绘、勾选涟漪、内凹未选态与镜面选中态。
struct TriStateCheckbox: View {
    let state: CheckState
    let tint: Color
    var fillColor: Color? = nil
    var disabled: Bool = false
    let label: String
    let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered = false
    @State private var checkProgress: CGFloat
    @State private var minusScale: CGFloat
    @State private var popScale: CGFloat = 1
    @State private var rippleProgress: CGFloat = 0
    @State private var showRipple = false

    init(state: CheckState, tint: Color, fillColor: Color? = nil, disabled: Bool = false, label: String, action: @escaping () -> Void) {
        self.state = state
        self.tint = tint
        self.fillColor = fillColor
        self.disabled = disabled
        self.label = label
        self.action = action
        _checkProgress = State(initialValue: state == .on ? 1 : 0)
        _minusScale = State(initialValue: state == .mixed ? 1 : 0)
    }

    var body: some View {
        let dark = colorScheme == .dark
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        let activeFill = state != .off

        Button(action: action) {
            ZStack {
                if showRipple && !MotionFeedback.reduceMotion {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .stroke(tint.opacity((1 - rippleProgress) * 0.62), lineWidth: 1.8 * (1 - rippleProgress * 0.45))
                        .frame(width: 18, height: 18)
                        .scaleEffect(0.90 + rippleProgress * 0.72)
                }

                ZStack {
                    if activeFill {
                        shape.fill(fillColor ?? tint)
                        shape.fill(
                            LinearGradient(
                                colors: [Color.white.opacity(0.06), .clear, Color.black.opacity(0.08)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        shape.strokeBorder(
                            LinearGradient(
                                colors: [Color.white.opacity(0.42), Color.white.opacity(0.08)],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: 0.9
                        )
                    } else {
                        shape.fill(Color.primary.opacity(isHovered && !disabled ? (dark ? 0.10 : 0.07) : (dark ? 0.065 : 0.04)))
                        shape.strokeBorder(
                            isHovered && !disabled
                                ? tint.opacity(0.75)
                                : (disabled ? Color.primary.opacity(0.16) : (dark ? Color.primary.opacity(0.42) : Color.black.opacity(0.48))),
                            lineWidth: 1.35
                        )
                    }

                    if state == .on {
                        CheckmarkShape()
                            .trim(from: 0, to: checkProgress)
                            .stroke(.white, style: StrokeStyle(lineWidth: 2.05, lineCap: .round, lineJoin: .round))
                            .frame(width: 10, height: 10)
                    } else if state == .mixed {
                        MinusShape()
                            .stroke(.white, style: StrokeStyle(lineWidth: 2.05, lineCap: .round))
                            .frame(width: 10, height: 10)
                            .scaleEffect(x: minusScale, y: 1, anchor: .center)
                    }
                }
                .frame(width: 18, height: 18)
                .shadow(color: activeFill ? tint.opacity(dark ? 0.38 : 0.28) : .clear, radius: 4, y: 1.5)
                .scaleEffect(popScale)
            }
            .frame(width: 24, height: 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(CheckboxPressStyle())
        .disabled(disabled)
        .opacity(disabled ? 0.45 : 1)
        .onHover { hovering in
            withAnimation(MotionFeedback.quick) { isHovered = hovering }
        }
        .onAppear {
            checkProgress = state == .on ? 1 : 0
            minusScale = state == .mixed ? 1 : 0
        }
        .onChange(of: state) { next in
            if MotionFeedback.reduceMotion {
                checkProgress = next == .on ? 1 : 0
                minusScale = next == .mixed ? 1 : 0
                popScale = 1
                showRipple = false
                return
            }

            if next == .on {
                checkProgress = 0
                withAnimation(.spring(response: 0.25, dampingFraction: 0.80)) {
                    checkProgress = 1
                }
                minusScale = 0
                triggerBounce(withRipple: true)
            } else if next == .mixed {
                checkProgress = 0
                minusScale = 0.2
                withAnimation(MotionFeedback.snappy) {
                    minusScale = 1
                }
                triggerBounce(withRipple: false)
            } else {
                withAnimation(MotionFeedback.quick) {
                    checkProgress = 0
                    minusScale = 0
                }
                popScale = 0.92
                withAnimation(MotionFeedback.snappy) {
                    popScale = 1
                }
            }
        }
        .accessibilityLabel(label)
        .accessibilityValue(state == .on ? L10n.tr("common.checkbox.on") : state == .mixed ? L10n.tr("common.checkbox.mixed") : L10n.tr("common.checkbox.off"))
    }

    private func triggerBounce(withRipple: Bool) {
        popScale = 0.84
        withAnimation(MotionFeedback.bouncy) {
            popScale = 1.09
        }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(110))
            withAnimation(MotionFeedback.snappy) {
                popScale = 1
            }
        }
        guard withRipple else { return }
        rippleProgress = 0
        showRipple = true
        withAnimation(.easeOut(duration: 0.34)) {
            rippleProgress = 1
        }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(360))
            showRipple = false
        }
    }
}

private struct CheckboxPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !MotionFeedback.reduceMotion ? 0.88 : 1)
            .animation(MotionFeedback.quick, value: configuration.isPressed)
    }
}

/// 实时呼吸状态指示点，用于扫描胶囊与内存压力徽章（纯 CoreAnimation 实现，零离屏 Canvas GPU 占用）。
struct PulseStatusDot: View {
    let color: Color
    var size: CGFloat = 6
    var active: Bool = true

    @Environment(\.sereinAnimationsActive) private var animationsActive
    @State private var pulsing = false

    var body: some View {
        let shouldPulse = active && animationsActive && !MotionFeedback.reduceMotion
        ZStack {
            if shouldPulse {
                Circle()
                    .fill(color)
                    .frame(width: size, height: size)
                    .scaleEffect(pulsing ? 2.7 : 1.0)
                    .opacity(pulsing ? 0.0 : 0.45)
                    .animation(
                        .easeOut(duration: 1.5).repeatForever(autoreverses: false),
                        value: pulsing
                    )
            }
            Circle()
                .fill(color)
                .frame(width: size, height: size)
        }
        .frame(width: size * 2.4, height: size * 2.4)
        .onAppear { pulsing = shouldPulse }
        .onChange(of: shouldPulse) { next in
            pulsing = false
            if next {
                DispatchQueue.main.async { pulsing = true }
            }
        }
        .onDisappear { pulsing = false }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// 卡片顶部边缘的流动光束，用于磁盘扫描、应用分析及清理内存等待期。
struct ScanningBorderBeam: View {
    let active: Bool
    let tint: Color
    var cornerRadius: CGFloat = 12

    @Environment(\.sereinAnimationsActive) private var animationsActive

    var body: some View {
        TimelineView(.animation(paused: !active || !animationsActive || MotionFeedback.reduceMotion)) { timeline in
            GeometryReader { proxy in
                if active && animationsActive && !MotionFeedback.reduceMotion {
                    let t = timeline.date.timeIntervalSinceReferenceDate
                        .truncatingRemainder(dividingBy: 1.55) / 1.55
                    let beamWidth = max(90, proxy.size.width * 0.36)
                    let x = -beamWidth + (proxy.size.width + beamWidth) * t

                    ZStack(alignment: .topLeading) {
                        LinearGradient(
                            colors: [.clear, tint.opacity(0.65), .white.opacity(0.85), tint.opacity(0.65), .clear],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                        .frame(width: beamWidth, height: 2.2)
                        .offset(x: x)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// 自绘完成徽章，用于清理完成空态与结果提示条。
struct AnimatedCheckmarkBadge: View {
    let tint: Color
    var size: CGFloat = 32

    @State private var ringScale: CGFloat = 0.72
    @State private var ringOpacity: Double = 0.55
    @State private var drawProgress: CGFloat = 0

    var body: some View {
        ZStack {
            if !MotionFeedback.reduceMotion {
                Circle()
                    .stroke(tint.opacity(ringOpacity), lineWidth: 1.8)
                    .frame(width: size, height: size)
                    .scaleEffect(ringScale)
            }
            Circle()
                .fill(tint.opacity(0.15))
                .frame(width: size, height: size)
            Circle()
                .strokeBorder(tint.opacity(0.40), lineWidth: 1)
                .frame(width: size, height: size)
            CheckmarkShape()
                .trim(from: 0, to: drawProgress)
                .stroke(tint, style: StrokeStyle(lineWidth: max(1.8, size * 0.08), lineCap: .round, lineJoin: .round))
                .frame(width: size * 0.44, height: size * 0.44)
        }
        .onAppear {
            if MotionFeedback.reduceMotion {
                drawProgress = 1
                ringScale = 1
                ringOpacity = 0
            } else {
                drawProgress = 0
                ringScale = 0.76
                ringOpacity = 0.58
                withAnimation(.spring(response: 0.36, dampingFraction: 0.78).delay(0.05)) {
                    drawProgress = 1
                }
                withAnimation(.easeOut(duration: 0.55)) {
                    ringScale = 1.48
                    ringOpacity = 0
                }
            }
        }
        .accessibilityHidden(true)
    }
}

/// 扫描完成后的分类行错峰入场，避免超过可视区的条目滞留透明。
struct StaggeredAppearModifier: ViewModifier {
    let index: Int
    let token: Int

    @State private var visible: Bool

    init(index: Int, token: Int) {
        self.index = index
        self.token = token
        _visible = State(initialValue: MotionFeedback.reduceMotion || index >= 8)
    }

    func body(content: Content) -> some View {
        content
            .opacity(visible ? 1 : 0)
            .offset(y: visible ? 0 : 10)
            .scaleEffect(visible ? 1 : 0.985)
            .onAppear {
                guard !visible else { return }
                let delay = Double(min(index, 7)) * 0.028
                withAnimation(.spring(response: 0.34, dampingFraction: 0.84).delay(delay)) {
                    visible = true
                }
            }
    }
}

extension View {
    func staggeredAppear(index: Int, token: Int) -> some View {
        modifier(StaggeredAppearModifier(index: index, token: token))
    }
}

/// 精密光学雷达扫描动效：旋转体积光束、实时阶段弧、声呐波纹、回波亮点与实时发现分类。
struct DiskRadarScannerView: View {
    enum Mode {
        case junk
        case uninstall(icon: NSImage, name: String)
    }

    let progress: ScanProgress?
    let tint: Color
    let mode: Mode
    let onCancel: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.sereinAnimationsActive) private var animationsActive
    @State private var animatedFraction: Double
    @State private var pulseDate: Date?
    @State private var knownItemCount: Int

    init(progress: ScanProgress?, tint: Color, mode: Mode, onCancel: @escaping () -> Void) {
        self.progress = progress
        self.tint = tint
        self.mode = mode
        self.onCancel = onCancel
        let stageIndex = progress?.stageIndex ?? 1
        let totalStages = max(1, progress?.totalStages ?? 12)
        _animatedFraction = State(initialValue: max(0.06, Double(max(0, stageIndex - 1)) / Double(totalStages)))
        _knownItemCount = State(initialValue: progress?.itemCount ?? 0)
    }

    private static let echoBlips: [(angle: Double, radius: Double, seed: Int)] = [
        (-2.45, 0.42, 0), (-1.70, 0.74, 1), (-0.95, 0.55, 2), (-0.30, 0.86, 3),
        (0.38, 0.48, 4), (1.05, 0.69, 5), (1.72, 0.88, 6), (2.35, 0.52, 7),
        (2.88, 0.79, 8), (-2.95, 0.64, 9), (-1.28, 0.39, 10), (0.72, 0.81, 11),
        (1.42, 0.46, 12), (2.08, 0.67, 13)
    ]

    var body: some View {
        let dark = colorScheme == .dark
        let currentStage = progress?.stage ?? L10n.tr("radar.preparing")
        let stageIndex = progress?.stageIndex ?? 1
        let totalStages = max(1, progress?.totalStages ?? 12)
        let targetFraction = max(0.06, Double(max(0, stageIndex - 1)) / Double(totalStages))
        let topCategories = topDiscoveredCategories

        VStack(spacing: 10) {
            ZStack {
                TimelineView(.animation(paused: !animationsActive || MotionFeedback.reduceMotion)) { timeline in
                    Canvas { context, size in
                        let center = CGPoint(x: size.width / 2, y: size.height / 2)
                        let outerRadius = min(size.width, size.height) * 0.46
                        let elapsed = timeline.date.timeIntervalSinceReferenceDate
                        let sweepAngleDeg = (MotionFeedback.reduceMotion || !animationsActive)
                            ? -45.0
                            : (elapsed / 2.0).truncatingRemainder(dividingBy: 1.0) * 360.0 - 90.0
                        let sweepRad = sweepAngleDeg * .pi / 180.0

                        // 环境辉光
                        let glowRect = CGRect(x: center.x - outerRadius, y: center.y - outerRadius,
                                              width: outerRadius * 2, height: outerRadius * 2)
                        context.fill(
                            Path(ellipseIn: glowRect),
                            with: .radialGradient(
                                Gradient(colors: [tint.opacity(dark ? 0.17 : 0.10), tint.opacity(0)]),
                                center: center,
                                startRadius: 14,
                                endRadius: outerRadius
                            )
                        )

                        // 同心精密环与十字准线
                        for ratio in [0.38, 0.58, 0.78, 0.97] {
                            let r = outerRadius * ratio
                            let rect = CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)
                            context.stroke(
                                Path(ellipseIn: rect),
                                with: .color(Color.primary.opacity(dark ? 0.10 : 0.085)),
                                lineWidth: ratio == 0.97 ? 1.1 : 0.85
                            )
                        }

                        var crosshair = Path()
                        crosshair.move(to: CGPoint(x: center.x - outerRadius * 0.94, y: center.y))
                        crosshair.addLine(to: CGPoint(x: center.x + outerRadius * 0.94, y: center.y))
                        crosshair.move(to: CGPoint(x: center.x, y: center.y - outerRadius * 0.94))
                        crosshair.addLine(to: CGPoint(x: center.x, y: center.y + outerRadius * 0.94))
                        context.stroke(crosshair, with: .color(Color.primary.opacity(dark ? 0.07 : 0.06)), lineWidth: 0.75)

                        // 外圈 24 根刻度
                        for tick in 0..<24 {
                            let angle = Double(tick) * (.pi / 12.0)
                            let innerR = outerRadius * (tick.isMultiple(of: 6) ? 0.88 : 0.925)
                            let outerTickR = outerRadius * 0.97
                            var path = Path()
                            path.move(to: CGPoint(x: center.x + cos(angle) * innerR, y: center.y + sin(angle) * innerR))
                            path.addLine(to: CGPoint(x: center.x + cos(angle) * outerTickR, y: center.y + sin(angle) * outerTickR))
                            context.stroke(
                                path,
                                with: .color(Color.primary.opacity(tick.isMultiple(of: 6) ? 0.24 : 0.12)),
                                lineWidth: tick.isMultiple(of: 6) ? 1.15 : 0.8
                            )
                        }

                        // 旋转体积扇形光束 + 前导扫描线
                        if !MotionFeedback.reduceMotion {
                            let beamRect = CGRect(x: center.x - outerRadius * 0.96, y: center.y - outerRadius * 0.96,
                                                  width: outerRadius * 1.92, height: outerRadius * 1.92)
                            let gradient = Gradient(stops: [
                                .init(color: tint.opacity(0), location: 0.0),
                                .init(color: tint.opacity(dark ? 0.06 : 0.05), location: 0.12),
                                .init(color: tint.opacity(dark ? 0.30 : 0.22), location: 0.315),
                                .init(color: .clear, location: 0.322),
                                .init(color: .clear, location: 1.0)
                            ])
                            context.fill(
                                Path(ellipseIn: beamRect),
                                with: .conicGradient(gradient, center: center, angle: Angle.degrees(sweepAngleDeg - 115))
                            )

                            var leadLine = Path()
                            leadLine.move(to: center)
                            leadLine.addLine(to: CGPoint(
                                x: center.x + cos(sweepRad) * outerRadius * 0.96,
                                y: center.y + sin(sweepRad) * outerRadius * 0.96
                            ))
                            context.stroke(leadLine, with: .color(tint.opacity(0.28)),
                                           style: StrokeStyle(lineWidth: 4.5, lineCap: .round))
                            context.stroke(leadLine, with: .color(tint.opacity(0.95)),
                                           style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
                        }

                        // 声呐扩散波纹
                        if let pulseDate, !MotionFeedback.reduceMotion {
                            let pElapsed = timeline.date.timeIntervalSince(pulseDate)
                            let pNorm = pElapsed / 0.72
                            if pNorm >= 0 && pNorm < 1 {
                                let pr = outerRadius * (0.28 + 0.70 * (1 - pow(1 - pNorm, 2)))
                                let pRect = CGRect(x: center.x - pr, y: center.y - pr, width: pr * 2, height: pr * 2)
                                context.stroke(
                                    Path(ellipseIn: pRect),
                                    with: .color(tint.opacity((1 - pNorm) * 0.52)),
                                    lineWidth: 1.6 * (1 - pNorm * 0.4)
                                )
                            }
                        }

                        // 荧光回波点（扫描线掠过点亮）
                        let activeBlips = min(Self.echoBlips.count, max(3, (progress?.itemCount ?? 0) / 3 + 3))
                        for blipIdx in 0..<activeBlips {
                            let blip = Self.echoBlips[blipIdx]
                            let delta = Self.positiveAngleDiff(sweep: sweepRad, target: blip.angle)
                            let afterglow = MotionFeedback.reduceMotion ? 0.35 : max(0.14, 1.0 - delta / 2.4)
                            let bx = center.x + cos(blip.angle) * outerRadius * blip.radius
                            let by = center.y + sin(blip.angle) * outerRadius * blip.radius
                            let dotColor = CategoryVisual.segmentColor(index: blipIdx % 4, isOther: false, dark: dark)
                            let haloSize: CGFloat = 6.5 * afterglow + 2.5
                            let haloRect = CGRect(x: bx - haloSize, y: by - haloSize, width: haloSize * 2, height: haloSize * 2)
                            context.opacity = afterglow * 0.34
                            context.fill(Path(ellipseIn: haloRect), with: .color(dotColor))
                            let dotRect = CGRect(x: bx - 2.1, y: by - 2.1, width: 4.2, height: 4.2)
                            context.opacity = min(1, 0.35 + afterglow * 0.65)
                            context.fill(Path(ellipseIn: dotRect), with: .color(dotColor))
                        }
                        context.opacity = 1

                        // 外圈实时扫描阶段进度弧
                        let arcRadius = outerRadius * 1.01
                        var progressArc = Path()
                        progressArc.addArc(
                            center: center,
                            radius: arcRadius,
                            startAngle: .degrees(-90),
                            endAngle: .degrees(-90 + 360 * min(1, animatedFraction)),
                            clockwise: false
                        )
                        context.stroke(progressArc, with: .color(tint.opacity(0.24)),
                                       style: StrokeStyle(lineWidth: 4.8, lineCap: .round))
                        context.stroke(progressArc, with: .color(tint),
                                       style: StrokeStyle(lineWidth: 2.3, lineCap: .round))
                    }
                }
                .frame(width: 138, height: 138)

                // 光学中心核
                ZStack {
                    Circle()
                        .fill(.regularMaterial)
                        .frame(width: 44, height: 44)
                    Circle()
                        .fill(tint.opacity(dark ? 0.14 : 0.08))
                        .frame(width: 44, height: 44)
                    Circle()
                        .strokeBorder(
                            LinearGradient(
                                colors: [Color.white.opacity(dark ? 0.34 : 0.78), tint.opacity(0.32)],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: 1.1
                        )
                        .frame(width: 44, height: 44)

                    switch mode {
                    case .junk:
                        Image(systemName: CategoryVisual.icon(for: currentStage))
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(tint)
                            .id(currentStage)
                            .transition(.opacity.combined(with: .scale(scale: 0.85)))
                    case let .uninstall(icon, _):
                        Image(nsImage: icon)
                            .resizable()
                            .frame(width: 26, height: 26)
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                }
                .shadow(color: tint.opacity(dark ? 0.25 : 0.14), radius: 8, y: 2)
                .animation(MotionFeedback.quick, value: currentStage)
            }
            .accessibilityHidden(true)

            VStack(spacing: 6) {
                HStack(spacing: 6) {
                    PulseStatusDot(color: tint, size: 5.5, active: true)
                    Text(stageLabel(currentStage))
                        .font(.system(size: 12.5, weight: .semibold))
                        .lineLimit(1)
                    Text("\(stageIndex)/\(totalStages)")
                        .font(.system(size: 10.5, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(tint)
                        .padding(.horizontal, 6).padding(.vertical, 1.5)
                        .background(tint.opacity(0.12), in: Capsule())
                }
                .padding(.horizontal, 10).padding(.vertical, 4)
                .background(Color.primary.opacity(0.05), in: Capsule())
                .overlay {
                    Capsule().strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                }

                Text(tickerText)
                    .font(.system(size: 11))
                    .foregroundStyle(Color.sereinSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 340)
                    .frame(height: 16)
                    .id(tickerText)
                    .transition(.opacity)
                    .animation(MotionFeedback.quick, value: tickerText)

                Group {
                    if topCategories.isEmpty {
                        Text(L10n.tr("radar.waiting_dirs"))
                            .font(.system(size: 10.5))
                            .foregroundStyle(Color.sereinSecondary)
                    } else {
                        ViewThatFits(in: .horizontal) {
                            radarChipsRow(Array(topCategories.prefix(3)), dark: dark)
                            radarChipsRow(Array(topCategories.prefix(2)), dark: dark)
                            radarChipsRow(Array(topCategories.prefix(1)), dark: dark)
                        }
                    }
                }
                .frame(maxWidth: 388)
                .frame(height: 22)
                .animation(MotionFeedback.snappy, value: topCategories.map(\.category))
            }

            Button(L10n.tr("radar.cancel"), action: onCancel)
                .buttonStyle(SubtlePillButtonStyle())
                .padding(.top, 2)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 16)
        .onAppear {
            animatedFraction = targetFraction
            knownItemCount = progress?.itemCount ?? 0
        }
        .onChange(of: targetFraction) { next in
            if MotionFeedback.reduceMotion {
                animatedFraction = next
            } else {
                withAnimation(.easeOut(duration: 0.25)) {
                    animatedFraction = next
                }
            }
        }
        .onChange(of: progress?.itemCount ?? 0) { next in
            if next > knownItemCount {
                knownItemCount = next
                pulseDate = Date()
            }
        }
    }

    private func stageLabel(_ currentStage: String) -> String {
        switch mode {
        case .junk:
            return L10n.tr("radar.stage.junk", currentStage)
        case let .uninstall(_, name):
            return L10n.tr("radar.stage.uninstall", name, currentStage)
        }
    }

    private var tickerText: String {
        if let latest = progress?.latestLabel, !latest.isEmpty {
            return L10n.tr("radar.ticker.checking", latest)
        }
        switch mode {
        case .junk:
            return L10n.tr("radar.ticker.junk_default")
        case .uninstall:
            return L10n.tr("radar.ticker.uninstall_default")
        }
    }

    private var topDiscoveredCategories: [(category: String, bytes: Int64)] {
        guard let map = progress?.categoryBytes else { return [] }
        return map.filter { $0.value > 0 }
            .map { (category: $0.key, bytes: $0.value) }
            .sorted {
                if $0.bytes != $1.bytes { return $0.bytes > $1.bytes }
                return $0.category.localizedStandardCompare($1.category) == .orderedAscending
            }
            .prefix(3)
            .map { $0 }
    }

    private func radarChipsRow(_ categories: [(category: String, bytes: Int64)], dark: Bool) -> some View {
        HStack(spacing: 5) {
            ForEach(Array(categories.enumerated()), id: \.element.category) { idx, entry in
                let segColor = CategoryVisual.stableColor(for: entry.category, dark: dark)
                    ?? CategoryVisual.segmentColor(index: idx, isOther: false, dark: dark)
                HStack(spacing: 4) {
                    Circle().fill(segColor).frame(width: 5.5, height: 5.5)
                    Text(shortCategoryName(entry.category))
                        .font(.system(size: 10.5, weight: .medium))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                    Text(formatBytes(entry.bytes))
                        .font(.system(size: 10.5))
                        .monospacedDigit()
                        .foregroundStyle(Color.sereinSecondary)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .padding(.horizontal, 6).padding(.vertical, 2.5)
                .background(segColor.opacity(dark ? 0.15 : 0.10), in: Capsule())
                .transition(.opacity.combined(with: .scale(scale: 0.92)))
            }
        }
    }

    private func shortCategoryName(_ name: String) -> String {
        ScanCategory.resolve(name)?.shortTitle ?? name
    }

    private static func positiveAngleDiff(sweep: Double, target: Double) -> Double {
        let diff = (sweep - target).truncatingRemainder(dividingBy: 2 * .pi)
        return diff < 0 ? diff + 2 * .pi : diff
    }
}

/// 按住确认永久删除按钮：按住期间红色实心层从左向右扫满，松手回弹。
struct HoldToDeleteButton: View {
    let title: String
    let holdingTitle: String
    let restingColor: Color
    let fillColor: Color
    var icon: String = "flame.fill"
    var duration: TimeInterval = 0.75
    var disabled: Bool = false
    let onCommit: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.sereinAnimationsActive) private var animationsActive
    @State private var isHolding = false
    @State private var isInside = true
    @State private var holdStart: Date?
    @State private var progress: Double = 0
    @State private var committed = false
    @State private var buttonSize = CGSize(width: 144, height: 30)

    var body: some View {
        let dark = colorScheme == .dark
        let activeHold = isHolding && isInside && !committed && !disabled
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        TimelineView(.animation(paused: !activeHold || !animationsActive)) { timeline in
            labelView(fillText: false)
                .foregroundStyle(restingColor)
                .background(shape.fill(dark ? Color.white.opacity(0.065) : Color.white.opacity(0.90)))
                .shadow(color: .black.opacity(dark ? 0.24 : 0.08), radius: 2, y: 1)
                .overlay {
                    shape.strokeBorder(restingColor.opacity(dark ? 0.70 : 0.78), lineWidth: 1.25)
                }
                .overlay {
                    ZStack(alignment: .leading) {
                        shape.fill(fillColor)
                        shape.fill(
                            LinearGradient(
                                colors: [Color.white.opacity(0.06), .clear],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        labelView(fillText: true)
                            .foregroundStyle(.white)
                        if progress > 0.02 && progress < 0.99 {
                            Rectangle()
                                .fill(Color.white.opacity(0.55))
                                .frame(width: 2.2)
                                .offset(x: max(0, buttonSize.width * progress - 2.2))
                        }
                    }
                    .clipShape(shape)
                    .mask(alignment: .leading) {
                        Rectangle().frame(width: max(0, buttonSize.width * progress))
                    }
                }
                .background {
                    GeometryReader { proxy in
                        Color.clear
                            .onAppear { buttonSize = proxy.size }
                            .onChange(of: proxy.size) { buttonSize = $0 }
                    }
                }
                .scaleEffect(activeHold && !MotionFeedback.reduceMotion ? 0.97 : 1)
                .animation(MotionFeedback.quick, value: activeHold)
                .opacity(disabled ? 0.5 : 1)
                .contentShape(shape)
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            guard !disabled, !committed else { return }
                            let hitBounds = CGRect(origin: .zero, size: buttonSize).insetBy(dx: -8, dy: -8)
                            let insideNow = hitBounds.contains(value.location)
                            if !isHolding {
                                isHolding = true
                                isInside = true
                                holdStart = Date()
                                MotionFeedback.haptic(.alignment)
                            } else if insideNow != isInside {
                                isInside = insideNow
                                if insideNow {
                                    holdStart = Date()
                                } else {
                                    holdStart = nil
                                    withAnimation(MotionFeedback.snappy) { progress = 0 }
                                }
                            }
                        }
                        .onEnded { _ in
                            isHolding = false
                            holdStart = nil
                            if !committed {
                                withAnimation(MotionFeedback.snappy) { progress = 0 }
                            }
                        }
                )
                .onChange(of: timeline.date) { now in
                    guard activeHold, let start = holdStart else { return }
                    let elapsed = now.timeIntervalSince(start)
                    let next = min(1, max(0, elapsed / duration))
                    progress = next
                    if next >= 1 && !committed {
                        committed = true
                        isHolding = false
                        holdStart = nil
                        MotionFeedback.haptic(.levelChange)
                        onCommit()
                    }
                }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(progress > 0 ? "\(Int((progress * 100).rounded()))%" : L10n.tr("hold.not_started"))
        .accessibilityHint(L10n.tr("hold.accessibility_hint", duration))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction {
            guard !disabled, !committed else { return }
            committed = true
            MotionFeedback.haptic(.levelChange)
            onCommit()
        }
    }

    private func labelView(fillText: Bool) -> some View {
        let showHolding = isHolding && isInside
        return HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .semibold))
            ZStack {
                Text(title).opacity(showHolding ? 0 : 1)
                Text(holdingTitle).opacity(showHolding ? 1 : 0)
            }
            .font(.system(size: 13, weight: .semibold))
        }
        .padding(.horizontal, 14)
        .frame(height: 29)
    }
}

/// 移入废纸篓完成时的冲击波 + 粒子飘散反馈（固定种子，尊重减少动态效果）。
struct PoofBurstOverlay: View {
    let trigger: Int
    let tint: Color
    var originXFraction: CGFloat = 0.55
    var originYFraction: CGFloat = 0.88

    @Environment(\.sereinAnimationsActive) private var animationsActive
    @State private var startDate: Date?
    @State private var active = false

    var body: some View {
        TimelineView(.animation(paused: !active || !animationsActive)) { timeline in
            Canvas { context, size in
                guard active, let start = startDate else { return }
                let duration: TimeInterval = 0.68
                let t = min(1, max(0, timeline.date.timeIntervalSince(start) / duration))
                guard t < 1 else { return }
                let ease = 1 - pow(1 - t, 3)
                let origin = CGPoint(x: size.width * originXFraction, y: size.height * originYFraction)

                let shockT = min(1, t * 1.4)
                if shockT < 1 {
                    let sr = 12 + 76 * (1 - pow(1 - shockT, 2))
                    let sRect = CGRect(x: origin.x - sr, y: origin.y - sr, width: sr * 2, height: sr * 2)
                    context.opacity = (1 - shockT) * 0.42
                    context.stroke(Path(ellipseIn: sRect), with: .color(tint), lineWidth: 2.0 * (1 - shockT * 0.5))
                }

                for index in 0..<34 {
                    let h1 = pseudoRandom(index, salt: 11)
                    let h2 = pseudoRandom(index, salt: 29)
                    let h3 = pseudoRandom(index, salt: 47)
                    let angle = -.pi * 0.08 - h1 * (.pi * 0.84)
                    let speed = 34 + h2 * 78
                    let px = origin.x + cos(angle) * speed * ease
                    let py = origin.y + sin(angle) * speed * ease - 20 * t
                    let radius = (2.4 + h3 * 3.0) * (1 - t * 0.52)
                    let alpha = (1 - t) * (0.52 + 0.38 * h2)
                    let color = index.isMultiple(of: 3) ? tint : (index.isMultiple(of: 2) ? Color.primary : tint.opacity(0.8))
                    context.opacity = alpha
                    if index.isMultiple(of: 5) {
                        var diamond = Path()
                        diamond.move(to: CGPoint(x: px, y: py - radius * 1.2))
                        diamond.addLine(to: CGPoint(x: px + radius * 1.2, y: py))
                        diamond.addLine(to: CGPoint(x: px, y: py + radius * 1.2))
                        diamond.addLine(to: CGPoint(x: px - radius * 1.2, y: py))
                        diamond.closeSubpath()
                        context.fill(diamond, with: .color(color))
                    } else {
                        let rect = CGRect(x: px - radius, y: py - radius, width: radius * 2, height: radius * 2)
                        context.fill(Path(ellipseIn: rect), with: .color(color))
                    }
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onChange(of: trigger) { newValue in
            guard newValue > 0, !MotionFeedback.reduceMotion else { return }
            startDate = Date()
            active = true
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(700))
                if trigger == newValue { active = false }
            }
        }
    }
}

/// 模拟器永久删除完成时的微粒向右上飘散消散效果（固定种子）。
struct DisintegrationOverlay: View {
    let trigger: Int
    let tint: Color

    @Environment(\.sereinAnimationsActive) private var animationsActive
    @State private var startDate: Date?
    @State private var active = false

    var body: some View {
        TimelineView(.animation(paused: !active || !animationsActive)) { timeline in
            Canvas { context, size in
                guard active, let start = startDate else { return }
                let duration: TimeInterval = 0.76
                let t = min(1, max(0, timeline.date.timeIntervalSince(start) / duration))
                guard t < 1 else { return }

                let ringCenter = CGPoint(x: size.width * 0.5, y: size.height * 0.55)
                let ringT = min(1, t * 1.5)
                if ringT < 1 {
                    let rr = 20 + 110 * (1 - pow(1 - ringT, 2))
                    let rRect = CGRect(x: ringCenter.x - rr, y: ringCenter.y - rr, width: rr * 2, height: rr * 2)
                    context.opacity = (1 - ringT) * 0.34
                    context.stroke(Path(ellipseIn: rRect), with: .color(tint), lineWidth: 2)
                }

                let cols = 18
                let rows = 12
                let cellW = size.width / CGFloat(cols)
                let cellH = size.height / CGFloat(rows)
                for row in 0..<rows {
                    for col in 0..<cols {
                        let idx = row * cols + col
                        let n1 = pseudoRandom(idx, salt: 7)
                        let n2 = pseudoRandom(idx, salt: 23)
                        let n3 = pseudoRandom(idx, salt: 53)
                        let delay = (Double(col) / Double(cols)) * 0.18 + n1 * 0.18
                        let local = min(1, max(0, (t - delay) / max(0.05, 1 - delay)))
                        guard local > 0, local < 1 else { continue }
                        let drift = local * local
                        let x = (CGFloat(col) + 0.5) * cellW + CGFloat((30 + n2 * 96) * drift)
                        let y = (CGFloat(row) + 0.5) * cellH + CGFloat((-42 + (n3 - 0.35) * 72) * drift)
                        let radius = CGFloat((1.6 + n1 * 1.6) * (1 - local * 0.45))
                        let rect = CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2)
                        context.opacity = (1 - local) * 0.84
                        context.fill(Path(ellipseIn: rect), with: .color(idx.isMultiple(of: 2) ? tint : Color.primary))
                    }
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onChange(of: trigger) { newValue in
            guard newValue > 0, !MotionFeedback.reduceMotion else { return }
            startDate = Date()
            active = true
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(780))
                if trigger == newValue { active = false }
            }
        }
    }
}

private func pseudoRandom(_ index: Int, salt: Int) -> Double {
    let value = sin(Double(index + 1) * 12.9898 + Double(salt) * 78.233) * 43758.5453
    return value - floor(value)
}

struct StorageSegment: Identifiable, Equatable {
    let id: String
    let category: String
    let bytes: Int64
    let selectedBytes: Int64
    let isOther: Bool

    static func build(from items: [FileCandidate], selected: Set<String>) -> [StorageSegment] {
        let grouped = Dictionary(grouping: items, by: \.category)
        let sorted = grouped.map { category, list -> (String, Int64, Int64) in
            let total = list.reduce(Int64(0)) { $0 + $1.bytes }
            let picked = list.filter { selected.contains($0.id) }.reduce(Int64(0)) { $0 + $1.bytes }
            return (category, total, picked)
        }
        .filter { $0.1 > 0 }
        .sorted {
            if $0.1 != $1.1 { return $0.1 > $1.1 }
            return $0.0.localizedStandardCompare($1.0) == .orderedAscending
        }
        return buildFromSorted(sorted)
    }

    static func build(from categoryBytes: [String: Int64]) -> [StorageSegment] {
        let sorted = categoryBytes
            .filter { $0.value > 0 }
            .map { ($0.key, $0.value, Int64(0)) }
            .sorted {
                if $0.1 != $1.1 { return $0.1 > $1.1 }
                return $0.0.localizedStandardCompare($1.0) == .orderedAscending
            }
        return buildFromSorted(sorted)
    }

    private static func buildFromSorted(_ sorted: [(String, Int64, Int64)]) -> [StorageSegment] {
        guard !sorted.isEmpty else { return [] }
        let top = sorted.prefix(4)
        var result = top.map {
            StorageSegment(id: $0.0, category: $0.0, bytes: $0.1, selectedBytes: $0.2, isOther: false)
        }
        let rest = sorted.dropFirst(4)
        if !rest.isEmpty {
            let restTotal = rest.reduce(Int64(0)) { $0 + $1.1 }
            let restPicked = rest.reduce(Int64(0)) { $0 + $1.2 }
            if restTotal > 0 {
                result.append(StorageSegment(id: "__other__", category: L10n.tr("common.other"),
                                             bytes: restTotal, selectedBytes: restPicked, isOther: true))
            }
        }
        return result
    }
}

/// 分段容量占比条 + 勾选预览 + 单一共享流体跟随气泡。
struct StorageBreakdownBar: View {
    let segments: [StorageSegment]
    let onSelectCategory: (String) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var hoveredID: String?
    @State private var barWidth: CGFloat = 350
    @State private var tooltipWidth: CGFloat = 120

    private let gap: CGFloat = 2.5

    var body: some View {
        let total = max(1, segments.reduce(Int64(0)) { $0 + $1.bytes })
        let hasSelection = segments.contains { $0.selectedBytes > 0 }
        let layout = computeLayout(total: total, availableWidth: barWidth)
        let dark = colorScheme == .dark

        ZStack(alignment: .topLeading) {
            HStack(spacing: gap) {
                ForEach(Array(segments.enumerated()), id: \.element.id) { index, seg in
                    let segWidth = layout.widths[safe: index] ?? 8
                    let color = CategoryVisual.color(for: seg, index: index, dark: dark)
                    let dimmed = hasSelection && seg.selectedBytes == 0
                    let selectedFraction = seg.bytes > 0 ? min(1, Double(seg.selectedBytes) / Double(seg.bytes)) : 0
                    let isHovered = hoveredID == seg.id

                    let segShape = RoundedRectangle(cornerRadius: 4, style: .continuous)
                    ZStack(alignment: .leading) {
                        if seg.selectedBytes > 0 && seg.selectedBytes < seg.bytes {
                            // 未选中部分降饱和留作底轨，已选中部分保持高饱和实色。
                            let trackAlpha = seg.isOther ? (dark ? 0.45 : 0.48) : (dark ? 0.30 : 0.26)
                            Rectangle()
                                .fill(color.opacity(trackAlpha))
                            Rectangle()
                                .fill(color)
                                .frame(width: max(4, segWidth * selectedFraction))
                                .overlay {
                                    LinearGradient(
                                        colors: [.white.opacity(0.14), .clear],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    )
                                }
                        } else {
                            Rectangle()
                                .fill(color)
                                .overlay {
                                    LinearGradient(
                                        colors: [.white.opacity(0.14), .clear],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    )
                                }
                        }
                    }
                    .frame(width: segWidth, height: isHovered ? 11.5 : 9)
                    .clipShape(segShape)
                    .opacity(dimmed ? (seg.isOther ? 0.46 : 0.30) : 1)
                    .animation(MotionFeedback.snappy, value: segWidth)
                    .animation(MotionFeedback.quick, value: isHovered)
                    .animation(MotionFeedback.quick, value: dimmed)
                    .contentShape(Rectangle().inset(by: -3))
                    .onHover { hovering in
                        withAnimation(MotionFeedback.reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.82)) {
                            if hovering { hoveredID = seg.id }
                            else if hoveredID == seg.id { hoveredID = nil }
                        }
                    }
                    .onTapGesture {
                        guard !seg.isOther else { return }
                        onSelectCategory(seg.category)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(seg.category) \(formatBytes(seg.bytes))")
                    .accessibilityAddTraits(seg.isOther ? [] : .isButton)
                    .accessibilityHint(seg.isOther ? "" : L10n.tr("bar.expand_hint"))
                    .accessibilityAction {
                        guard !seg.isOther else { return }
                        onSelectCategory(seg.category)
                    }
                }
            }
            .frame(height: 11.5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                GeometryReader { proxy in
                    Color.clear
                        .onAppear { barWidth = proxy.size.width }
                        .onChange(of: proxy.size.width) { barWidth = $0 }
                }
            }

            if let hoveredID,
               let index = segments.firstIndex(where: { $0.id == hoveredID }),
               let midX = layout.midXs[safe: index] {
                let seg = segments[index]
                let clampedX = min(max(0, midX - tooltipWidth / 2), max(0, barWidth - tooltipWidth))
                tooltipBubble(for: seg, color: CategoryVisual.color(for: seg, index: index, dark: dark))
                    .background {
                        GeometryReader { proxy in
                            Color.clear
                                .onAppear { tooltipWidth = proxy.size.width }
                                .onChange(of: proxy.size.width) { tooltipWidth = $0 }
                        }
                    }
                    .offset(x: clampedX, y: 17)
                    .animation(MotionFeedback.reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.82), value: clampedX)
                    .transition(.opacity.combined(with: .scale(scale: 0.94, anchor: .top)))
                    .allowsHitTesting(false)
                    .zIndex(10)
            }
        }
    }

    private func tooltipBubble(for seg: StorageSegment, color: Color) -> some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 7, height: 7)
            Group {
                HStack(spacing: 5) {
                    Text(seg.category).font(.system(size: 11, weight: .semibold))
                    Text(formatBytes(seg.bytes)).font(.system(size: 11)).monospacedDigit().foregroundStyle(Color.sereinSecondary)
                    if seg.selectedBytes > 0 {
                        Text(L10n.tr("bar.selected_amount", formatBytes(seg.selectedBytes)))
                            .font(.system(size: 10, weight: .medium)).monospacedDigit()
                            .foregroundStyle(color)
                    }
                }
                .id(seg.id)
                .transition(.opacity)
            }
        }
        .padding(.horizontal, 9).padding(.vertical, 5)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.16), radius: 8, y: 3)
        .fixedSize()
    }

    private func computeLayout(total: Int64, availableWidth: CGFloat) -> (widths: [CGFloat], midXs: [CGFloat]) {
        let count = segments.count
        guard count > 0, availableWidth > 0 else { return ([], []) }
        let totalGap = CGFloat(max(0, count - 1)) * gap
        let usable = max(CGFloat(count) * 6, availableWidth - totalGap)
        let minSeg: CGFloat = min(8, usable / CGFloat(count))
        var raw = segments.map { max(minSeg, usable * CGFloat($0.bytes) / CGFloat(total)) }
        let rawSum = raw.reduce(0, +)
        if rawSum > 0 {
            let scale = usable / rawSum
            raw = raw.map { $0 * scale }
        }
        var midXs: [CGFloat] = []
        var cursor: CGFloat = 0
        for w in raw {
            midXs.append(cursor + w / 2)
            cursor += w + gap
        }
        return (raw, midXs)
    }
}

/// 保留 SR-05 十格橙色渐变，支持平滑进度插值、回收完成波浪回弹与忙碌扫光。
struct MemoryMeter: View {
    let fraction: Double?
    var reclaimWaveToken: Int = 0
    var isBusy: Bool = false

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.sereinAnimationsActive) private var animationsActive
    @State private var animatedFraction: Double
    @State private var waveStart: Date?
    @State private var waveActive = false

    init(fraction: Double?, reclaimWaveToken: Int = 0, isBusy: Bool = false) {
        self.fraction = fraction
        self.reclaimWaveToken = reclaimWaveToken
        self.isBusy = isBusy
        _animatedFraction = State(initialValue: fraction ?? 0)
    }

    var body: some View {
        let dark = colorScheme == .dark
        let (fromNS, toNS) = StatusGlyph.memoryColors(dark: dark)
        let from = Color(nsColor: fromNS)
        let to = Color(nsColor: toNS)
        let shouldAnimate = (waveActive || isBusy) && animationsActive && !MotionFeedback.reduceMotion

        TimelineView(.animation(paused: !shouldAnimate)) { timeline in
            Canvas { context, size in
                let baseHeight: CGFloat = 5.5
                let gap: CGFloat = 4
                let count = CGFloat(StatusGlyph.memoryBars)
                let width = (size.width - (count - 1) * gap) / count
                let elapsed = waveActive ? timeline.date.timeIntervalSince(waveStart ?? timeline.date) : 0
                let busyPhase = isBusy
                    ? timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.0)
                    : 0
                let effectiveFraction: Double? = fraction == nil ? nil : animatedFraction

                for index in 0..<StatusGlyph.memoryBars {
                    var heightScale: CGFloat = 1
                    var flashAlpha: Double = 0
                    if waveActive && !MotionFeedback.reduceMotion {
                        let delay = Double(StatusGlyph.memoryBars - 1 - index) * 0.024
                        let local = min(1, max(0, (elapsed - delay) / 0.28))
                        if local > 0 && local < 1 {
                            let bounce = sin(local * .pi)
                            heightScale = 1 + 0.55 * bounce
                            flashAlpha = 0.44 * bounce
                        }
                    } else if isBusy && !MotionFeedback.reduceMotion {
                        let pos = Double(index) / Double(max(1, StatusGlyph.memoryBars - 1))
                        let dist = abs(pos - busyPhase * 1.2 + 0.1)
                        if dist < 0.28 {
                            let intensity = 1 - dist / 0.28
                            heightScale = 1 + 0.22 * intensity
                            flashAlpha = 0.30 * intensity
                        }
                    }
                    let barH = baseHeight * heightScale
                    let y = (size.height - barH) / 2
                    let rect = CGRect(x: CGFloat(index) * (width + gap), y: y, width: width, height: barH)
                    let segment = Path(roundedRect: rect, cornerRadius: barH / 2)
                    context.fill(segment, with: .color(.primary.opacity(0.13)))
                    let fill = StatusGlyph.barFill(index, memory: effectiveFraction)
                    if fill > 0 {
                        var filled = context
                        filled.clip(to: Path(CGRect(x: rect.minX, y: y, width: width * fill, height: barH)))
                        filled.fill(segment, with: .linearGradient(.init(colors: [from, to]),
                                                                   startPoint: .zero,
                                                                   endPoint: CGPoint(x: size.width, y: 0)))
                        if flashAlpha > 0 {
                            filled.fill(segment, with: .color(.white.opacity(flashAlpha)))
                        }
                    }
                }
            }
        }
        .onAppear { animatedFraction = fraction ?? 0 }
        .onChange(of: fraction) { next in
            let target = next ?? 0
            if MotionFeedback.reduceMotion {
                animatedFraction = target
            } else {
                withAnimation(.spring(response: 0.36, dampingFraction: 0.84)) {
                    animatedFraction = target
                }
            }
        }
        .onChange(of: reclaimWaveToken) { token in
            guard token > 0, !MotionFeedback.reduceMotion else { return }
            waveStart = Date()
            waveActive = true
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(540))
                if reclaimWaveToken == token { waveActive = false }
            }
        }
    }
}

/// 内存页背景平滑二次贝塞尔微趋势曲线 + 右端采样亮点。
struct MemorySparkline: View {
    let samples: [Double]
    let tint: Color

    var body: some View {
        Canvas { context, size in
            guard samples.count >= 3, size.width > 16, size.height > 8 else { return }
            let minSample = samples.min() ?? 0
            let maxSample = samples.max() ?? 1
            let lo = max(0, minSample - 0.06)
            let hi = min(1, max(lo + 0.16, maxSample + 0.04))
            let span = max(0.01, hi - lo)
            let leftInset: CGFloat = 1
            let rightInset: CGFloat = 5
            let usableWidth = max(1, size.width - leftInset - rightInset)
            let stepX = usableWidth / CGFloat(samples.count - 1)

            let points: [CGPoint] = samples.enumerated().map { index, value in
                let norm = min(1, max(0, (value - lo) / span))
                return CGPoint(
                    x: leftInset + CGFloat(index) * stepX,
                    y: size.height - 8 - CGFloat(norm) * (size.height - 16)
                )
            }

            var line = Path()
            if let first = points.first {
                line.move(to: first)
                if points.count == 2 {
                    line.addLine(to: points[1])
                } else {
                    for index in 1..<points.count {
                        let prev = points[index - 1]
                        let curr = points[index]
                        let mid = CGPoint(x: (prev.x + curr.x) / 2, y: (prev.y + curr.y) / 2)
                        if index == 1 {
                            line.addLine(to: mid)
                        } else {
                            line.addQuadCurve(to: mid, control: prev)
                        }
                    }
                    if let last = points.last {
                        line.addLine(to: last)
                    }
                }
            }

            var area = line
            area.addLine(to: CGPoint(x: leftInset + usableWidth, y: size.height))
            area.addLine(to: CGPoint(x: leftInset, y: size.height))
            area.closeSubpath()

            context.fill(area, with: .linearGradient(
                .init(colors: [tint.opacity(0.14), tint.opacity(0.0)]),
                startPoint: .zero,
                endPoint: CGPoint(x: 0, y: size.height)
            ))
            context.stroke(line, with: .color(tint.opacity(0.32)),
                           style: StrokeStyle(lineWidth: 1.35, lineCap: .round, lineJoin: .round))

            if let last = points.last {
                let halo = CGRect(x: last.x - 5, y: last.y - 5, width: 10, height: 10)
                context.fill(Path(ellipseIn: halo), with: .color(tint.opacity(0.22)))
                let dot = CGRect(x: last.x - 2.2, y: last.y - 2.2, width: 4.4, height: 4.4)
                context.fill(Path(ellipseIn: dot), with: .color(tint.opacity(0.85)))
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// 扫描或回收完成时沿卡片扫过的高光脉冲。
struct ShimmerSweepOverlay: View {
    let trigger: Int

    @Environment(\.sereinAnimationsActive) private var animationsActive
    @State private var startDate: Date?
    @State private var active = false

    var body: some View {
        TimelineView(.animation(paused: !active || !animationsActive)) { timeline in
            GeometryReader { proxy in
                if active && animationsActive && !MotionFeedback.reduceMotion {
                    let duration: TimeInterval = 0.56
                    let t = min(1, max(0, timeline.date.timeIntervalSince(startDate ?? timeline.date) / duration))
                    let x = -70 + (proxy.size.width + 140) * t
                    Rectangle()
                        .fill(LinearGradient(
                            colors: [.clear, .white.opacity(0.26), .clear],
                            startPoint: .leading,
                            endPoint: .trailing
                        ))
                        .frame(width: 72, height: proxy.size.height * 1.6)
                        .rotationEffect(.degrees(18))
                        .offset(x: x, y: -proxy.size.height * 0.3)
                        .opacity(t < 1 ? 1 : 0)
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onChange(of: trigger) { newValue in
            guard newValue > 0, !MotionFeedback.reduceMotion else { return }
            startDate = Date()
            active = true
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(580))
                if trigger == newValue { active = false }
            }
        }
    }
}

/// 拖入 `.app` 卸载的旋转收集环与成功光晕反馈。
struct DropCollectorOverlay: View {
    let isTargeted: Bool
    let successTrigger: Int
    let tint: Color

    @Environment(\.sereinAnimationsActive) private var animationsActive
    @State private var glowProgress: Double = 0
    @State private var glowActive = false

    var body: some View {
        ZStack {
            if isTargeted {
                ZStack {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
                              ? AnyShapeStyle(Color(nsColor: .windowBackgroundColor))
                              : AnyShapeStyle(.ultraThinMaterial))
                        .overlay {
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(tint.opacity(0.08))
                        }
                        .overlay {
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .strokeBorder(tint.opacity(0.35), lineWidth: 1)
                        }
                    VStack(spacing: 12) {
                        ZStack {
                            TimelineView(.animation(paused: !isTargeted || !animationsActive || MotionFeedback.reduceMotion)) { timeline in
                                let angle = (MotionFeedback.reduceMotion || !animationsActive)
                                    ? 0.0
                                    : timeline.date.timeIntervalSinceReferenceDate
                                        .truncatingRemainder(dividingBy: 5.0) * 72.0
                                Circle()
                                    .strokeBorder(tint.opacity(0.62), style: StrokeStyle(lineWidth: 1.6, dash: [6, 4]))
                                    .frame(width: 74, height: 74)
                                    .rotationEffect(.degrees(angle))
                            }
                            Circle()
                                .fill(tint.opacity(0.12))
                                .frame(width: 58, height: 58)
                            Image(systemName: "shippingbox.fill")
                                .font(.system(size: 26, weight: .medium))
                                .foregroundStyle(tint)
                                .scaleEffect(MotionFeedback.reduceMotion ? 1 : 1.06)
                        }
                        VStack(spacing: 4) {
                            Text(L10n.tr("drop.title"))
                                .font(.system(size: 14, weight: .semibold))
                            Text(L10n.tr("drop.subtitle"))
                                .font(.system(size: 11))
                                .foregroundStyle(Color.sereinSecondary)
                        }
                    }
                }
                .padding(14)
                .transition(.opacity.combined(with: .scale(scale: 0.96)))
            }
            if glowActive && !MotionFeedback.reduceMotion {
                Circle()
                    .strokeBorder(tint.opacity(0.68), lineWidth: 3)
                    .frame(width: 80, height: 80)
                    .scaleEffect(0.6 + glowProgress * 1.45)
                    .opacity(1 - glowProgress)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onChange(of: successTrigger) { newValue in
            guard newValue > 0, !MotionFeedback.reduceMotion else { return }
            glowProgress = 0
            glowActive = true
            withAnimation(.easeOut(duration: 0.45)) {
                glowProgress = 1
            }
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(470))
                if successTrigger == newValue { glowActive = false }
            }
        }
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
