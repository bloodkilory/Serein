import AppKit
import ApplicationServices
import SwiftUI

enum SystemPermissionKind {
    case accessibility
    case fullDiskAccess

    var title: String {
        switch self {
        case .accessibility: L10n.tr("permission.accessibility.title")
        case .fullDiskAccess: L10n.tr("permission.fda.title")
        }
    }

    var systemSettingsTitle: String {
        switch self {
        case .accessibility: L10n.tr("permission.accessibility.settings")
        case .fullDiskAccess: L10n.tr("permission.fda.settings")
        }
    }

    var settingsURL: URL? {
        switch self {
        case .accessibility:
            return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
        case .fullDiskAccess:
            return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")
        }
    }

    var isGranted: Bool {
        switch self {
        case .accessibility:
            return AXIsProcessTrusted()
        case .fullDiskAccess:
            return false
        }
    }

    var supportsLivePolling: Bool {
        self == .accessibility
    }
}

/// Skydive 风格的独立置顶拖放授权浮窗：不预写失效开关，直接打开系统授权页并支持把 App 图标拖入列表
private final class EscapeClosablePanel: NSPanel {
    var onCancel: (() -> Void)?

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }
}

@MainActor
final class PermissionGuideController {
    static let shared = PermissionGuideController()

    private var panel: NSPanel?
    private var pollTimer: Timer?

    private init() {}

    func show(kind: SystemPermissionKind, onGranted: (@MainActor () -> Void)? = nil) {
        close()

        // 1. 直接打开对应的系统设置隐私页（不调用 AXIsProcessTrustedWithOptions(prompt: true) 预插关闭条目）
        if let url = kind.settingsURL {
            NSWorkspace.shared.open(url)
        }

        // 2. 创建独立置顶、非抢焦浮窗，停靠在屏幕一侧方便直接拖入系统设置列表
        let size = NSSize(width: 336, height: 392)
        let model = PermissionGuideViewModel(kind: kind)

        let view = PermissionGuideView(
            model: model,
            onOpenSettings: {
                if let url = kind.settingsURL {
                    NSWorkspace.shared.open(url)
                }
            },
            onRevealInFinder: {
                NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
            },
            onClose: { [weak self] in
                self?.close()
            }
        )

        let hosting = NSHostingController(rootView: view)
        let p = EscapeClosablePanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .fullSizeContentView, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.onCancel = { [weak self] in
            self?.close()
        }
        p.title = kind.title
        p.titleVisibility = .hidden
        p.titlebarAppearsTransparent = true
        p.isFloatingPanel = true
        p.level = .floating
        p.hidesOnDeactivate = false
        p.isMovableByWindowBackground = true
        p.isReleasedWhenClosed = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.contentViewController = hosting

        if let screen = NSScreen.main ?? NSScreen.screens.first {
            let vf = screen.visibleFrame
            let x = max(vf.minX + 24, vf.minX + 64)
            let y = vf.midY - size.height / 2 + 30
            p.setFrame(NSRect(x: x, y: y, width: size.width, height: size.height), display: true)
        } else {
            p.center()
        }

        p.orderFrontRegardless()
        self.panel = p

        if kind.supportsLivePolling {
            pollTimer = Timer.scheduledTimer(withTimeInterval: 0.6, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if kind.isGranted {
                        model.isGranted = true
                        self.pollTimer?.invalidate()
                        self.pollTimer = nil
                        onGranted?()
                        try? await Task.sleep(for: .milliseconds(900))
                        self.close()
                    }
                }
            }
        }
    }

    func close() {
        pollTimer?.invalidate()
        pollTimer = nil
        if let p = panel {
            p.orderOut(nil)
            panel = nil
        }
    }
}

@MainActor
private final class PermissionGuideViewModel: ObservableObject {
    let kind: SystemPermissionKind
    @Published var isGranted: Bool

    init(kind: SystemPermissionKind) {
        self.kind = kind
        self.isGranted = kind.isGranted
    }
}

private struct PermissionGuideView: View {
    @ObservedObject var model: PermissionGuideViewModel
    let onOpenSettings: () -> Void
    let onRevealInFinder: () -> Void
    let onClose: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    private var appName: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
            ?? Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String
            ?? "Serein"
    }
    private var ink: Color { MeterTone.toneColor(.storage) }

    var body: some View {
        let dark = colorScheme == .dark
        VStack(spacing: 14) {
            VStack(spacing: 4) {
                Text(model.kind.title)
                    .font(.system(size: 15, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Text(model.kind.systemSettingsTitle)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Color.sereinSecondary)
            }
            // 为顶部透明标题栏红绿灯按钮留出充足安全距离，避免标题贴近关闭按钮
            .padding(.top, 28)

            // Skydive 式可拖动 App 图标卡片
            VStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(model.isGranted
                              ? MeterTone.toneColor(.normal).opacity(dark ? 0.16 : 0.10)
                              : ink.opacity(dark ? 0.12 : 0.06))
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(
                            model.isGranted ? MeterTone.toneColor(.normal).opacity(0.45) : ink.opacity(0.35),
                            style: StrokeStyle(lineWidth: 1.5, dash: model.isGranted ? [] : [5, 4])
                        )

                    if model.isGranted {
                        VStack(spacing: 6) {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 38))
                                .foregroundStyle(MeterTone.toneColor(.normal))
                                .accessibilityHidden(true)
                            Text(L10n.tr("permission.granted"))
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(MeterTone.toneColor(.normal))
                        }
                    } else {
                        VStack(spacing: 6) {
                            DraggableAppBundleView(bundleURL: Bundle.main.bundleURL, appName: appName)
                                .frame(width: 72, height: 72)
                                .help(L10n.tr("permission.drag_help"))
                            HStack(spacing: 4) {
                                Image(systemName: "hand.draw")
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .accessibilityHidden(true)
                                Text(L10n.tr("permission.drag_prompt", appName))
                                    .font(.system(size: 11.5, weight: .medium))
                            }
                            .foregroundStyle(ink)
                        }
                    }
                }
                .frame(height: 132)
            }

            VStack(alignment: .leading, spacing: 7) {
                stepRow(num: "1", text: L10n.tr("permission.step1", appName))
                stepRow(num: "2", text: L10n.tr("permission.step2"))
            }
            .padding(11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(dark ? 0.06 : 0.04), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                    .allowsHitTesting(false)
            }

            if model.kind.supportsLivePolling {
                HStack(spacing: 6) {
                    PulseStatusDot(
                        color: model.isGranted ? MeterTone.toneColor(.normal) : MeterTone.toneColor(.warning),
                        size: 6,
                        active: !model.isGranted
                    )
                    .frame(width: 10, height: 10)
                    Text(model.isGranted ? L10n.tr("permission.waiting.granted") : L10n.tr("permission.waiting.pending"))
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(model.isGranted ? MeterTone.toneColor(.normal) : Color.sereinSecondary)
                    Spacer()
                }
                .padding(.horizontal, 2)
            }

            Spacer(minLength: 0)

            HStack(spacing: 10) {
                Button(L10n.tr("common.show_in_finder"), action: onRevealInFinder)
                    .buttonStyle(SubtlePillButtonStyle())
                    .help(L10n.tr("permission.reveal_help", appName))
                Spacer()
                Button(L10n.tr("permission.open_page"), action: onOpenSettings)
                    .buttonStyle(ProminentFillButtonStyle(fill: MeterTone.buttonFillColor(.storage)))
            }
            .padding(.bottom, 16)
        }
        .padding(.horizontal, 20)
        .frame(width: 336, height: 392)
        .background {
            SereinSurfaceBackground(tintOpacityLight: 0.64, tintOpacityDark: 0.58)
        }
        .overlay {
            Button("") { onClose() }
                .keyboardShortcut(.cancelAction)
                .frame(width: 0, height: 0)
                .opacity(0)
                .accessibilityHidden(true)
        }
    }

    private func stepRow(num: String, text: String) -> some View {
        HStack(alignment: .top, spacing: 7) {
            Text(num)
                .font(.system(size: 10, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
                .frame(width: 16, height: 16)
                .background(ink, in: Circle())
                .padding(.top, 1)
            Text(text)
                .font(.system(size: 11))
                .foregroundStyle(Color.sereinSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// 原生 AppKit 可拖拽 .app 图标控件（直接提供 NSURL 文件拖拽数据，与访达拖入系统设置完全一致）
private struct DraggableAppBundleView: NSViewRepresentable {
    let bundleURL: URL
    let appName: String

    func makeNSView(context: Context) -> DraggableBundleNSView {
        DraggableBundleNSView(bundleURL: bundleURL, appName: appName)
    }

    func updateNSView(_ nsView: DraggableBundleNSView, context: Context) {
        nsView.bundleURL = bundleURL
        nsView.setAccessibilityLabel(L10n.tr("permission.draggable.label", appName))
    }
}

private final class DraggableBundleNSView: NSView, NSDraggingSource {
    var bundleURL: URL
    private let iconImage: NSImage
    private var mouseDownPoint: NSPoint?
    private var didStartDrag = false

    init(bundleURL: URL, appName: String) {
        self.bundleURL = bundleURL
        self.iconImage = NSWorkspace.shared.icon(forFile: bundleURL.path)
        super.init(frame: .zero)
        self.iconImage.size = NSSize(width: 64, height: 64)
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel(L10n.tr("permission.draggable.label", appName))
        setAccessibilityHelp(L10n.tr("permission.draggable.help"))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let drawSize = min(bounds.width, bounds.height) - 4
        let rect = NSRect(
            x: (bounds.width - drawSize) / 2,
            y: (bounds.height - drawSize) / 2,
            width: drawSize,
            height: drawSize
        )
        iconImage.draw(in: rect)
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .openHand)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func mouseDown(with event: NSEvent) {
        mouseDownPoint = convert(event.locationInWindow, from: nil)
        didStartDrag = false
        NSCursor.closedHand.push()
    }

    override func mouseDragged(with event: NSEvent) {
        guard !didStartDrag, let start = mouseDownPoint else { return }
        let current = convert(event.locationInWindow, from: nil)
        if hypot(current.x - start.x, current.y - start.y) < 2 {
            return
        }
        didStartDrag = true

        // NSURL 直接实现 NSPasteboardWriting，写入标准 file:// URL 与传统文件路径，与从访达拖入完全一致
        let draggingItem = NSDraggingItem(pasteboardWriter: bundleURL as NSURL)
        let dragRect = NSRect(
            x: (bounds.width - 64) / 2,
            y: (bounds.height - 64) / 2,
            width: 64,
            height: 64
        )
        draggingItem.setDraggingFrame(dragRect, contents: iconImage)
        beginDraggingSession(with: [draggingItem], event: event, source: self)
    }

    override func mouseUp(with event: NSEvent) {
        NSCursor.pop()
        mouseDownPoint = nil
        didStartDrag = false
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        NSCursor.pop()
        mouseDownPoint = nil
        didStartDrag = false
    }
}
