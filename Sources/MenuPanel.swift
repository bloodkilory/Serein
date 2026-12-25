import AppKit
import SwiftUI
import UniformTypeIdentifiers

private enum Screen: Equatable {
    case overview
    case memory
    case junk
    case applications
    case menuBar
    case uninstall(InstalledApp)

    var title: String {
        switch self {
        case .overview: "Serein"
        case .memory: "清理内存"
        case .junk: "垃圾清理"
        case .applications: "强力卸载"
        case .menuBar: "状态栏隐藏"
        case let .uninstall(app): app.name
        }
    }

    var pageID: String {
        if case let .uninstall(app) = self { return app.id }
        return title
    }

    var preferredHeight: CGFloat {
        switch self {
        case .overview: 478
        case .memory: 500
        case .applications: 510
        case .menuBar: 528
        case .junk, .uninstall: 536
        }
    }

    static func == (lhs: Screen, rhs: Screen) -> Bool {
        switch (lhs, rhs) {
        case (.overview, .overview), (.memory, .memory), (.junk, .junk), (.applications, .applications), (.menuBar, .menuBar): true
        case let (.uninstall(a), .uninstall(b)): a.id == b.id
        default: false
        }
    }
}

private enum WorkKind: Equatable {
    case idle
    case scanning
    case moving
}

private enum AppSortOrder: Equatable {
    case sizeDesc
    case sizeAsc
    case nameAsc
}

@MainActor
private final class PanelState: ObservableObject {
    @Published var screen = Screen.overview
    @Published var items: [FileCandidate] = []
    @Published var selected = Set<String>()
    @Published var apps: [InstalledApp] = []
    @Published var appSort: AppSortOrder = .sizeDesc
    @Published var appSizes: [String: Int64] = [:]
    @Published var appSizing = false
    @Published var appSizedCount = 0
    @Published var inaccessible = Set<String>()
    @Published var appInaccessible = Set<String>()
    @Published var search = ""
    @Published var junkSearch = ""
    @Published var showJunkSearch = false
    @Published var workKind: WorkKind = .idle
    @Published var reclaiming = false
    @Published var memoryStatus: String?
    @Published var memoryStatusTone: MeterTone = .unknown
    @Published var appListError: String?
    @Published var overviewToast: String?
    @Published var running: [RunningEntry] = []
    @Published var runningBundlePaths = Set<String>()
    @Published var runningBundleIDsWithoutPath = Set<String>()
    @Published var terminatingPIDs = Set<pid_t>()
    var memoryQuitPIDs = Set<pid_t>()
    var runningRefreshToken = UUID()
    @Published var uninstallQuitStatus: String?
    @Published var copiedPermissions = false
    @Published var quitTarget: RunningEntry?
    @Published var moveResult: MoveResult?
    @Published var confirmMove = false
    @Published var showPermissions = false
    @Published var expanded = Set<String>()
    @Published var exitingIDs = Set<String>()
    @Published var scanProgress: ScanProgress?
    @Published var scanCompleteTrigger = 0
    @Published var bannerShimmerTrigger = 0
    @Published var navDirection: Int = 1
    @Published var poofTrigger = 0
    @Published var disintegrateTrigger = 0
    @Published var reclaimWaveTrigger = 0
    @Published var dropSuccessTrigger = 0
    @Published var isDropTargeted = false
    @Published var previousDiskAvailable: Int64 = 0
    @Published var previousUsedBytes: UInt64 = 0
    @Published var previousSelectedBytes: Int64 = 0
    @Published var menuBarCandidates: [MenuBarHideCandidate] = []
    @Published var menuBarSelected = Set<String>()
    @Published var menuBarSearch = ""
    @Published var menuBarLoading = false
    @Published var menuBarResult: MenuBarHideActionResult?
    @Published var menuBarPendingRelaunchIDs = Set<String>()
    @Published var menuBarHasAccessibility = MenuBarHiderTools.hasAccessibilityPermission

    var menuBarScanTask: Task<Void, Never>?

    var scanTask: Task<Void, Never>?
    var scanCancelFlag: ScanCancellation?
    var appSizingTask: Task<Void, Never>?
    var appSizingCancelFlag: ScanCancellation?
    var toastTask: Task<Void, Never>?
    var scanToken = UUID()
    private var iconCache: [String: NSImage] = [:]

    var working: Bool { workKind != .idle }

    func icon(for path: String) -> NSImage {
        if let cached = iconCache[path] { return cached }
        return autoreleasepool {
            let source = NSWorkspace.shared.icon(forFile: path)
            let thumbnail = Self.rasterizedThumbnail(source, pointSize: 36, scale: 2)
            iconCache[path] = thumbnail
            return thumbnail
        }
    }

    func icon(for app: NSRunningApplication) -> NSImage? {
        if let path = app.bundleURL?.path {
            return icon(for: path)
        }
        let key = "pid:\(app.processIdentifier)"
        if let cached = iconCache[key] { return cached }
        return autoreleasepool {
            guard let source = app.icon else { return nil }
            let thumbnail = Self.rasterizedThumbnail(source, pointSize: 36, scale: 2)
            iconCache[key] = thumbnail
            return thumbnail
        }
    }

    func appIcon(dark: Bool) -> NSImage {
        let key = dark ? "app:dark" : "app:light"
        if let cached = iconCache[key] { return cached }
        return autoreleasepool {
            let source = NSImage(named: NSImage.applicationIconName)
                ?? NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath)
            var thumbnail: NSImage?
            let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            let render = {
                thumbnail = Self.rasterizedThumbnail(source, pointSize: 32, scale: 2)
            }
            if let appearance {
                appearance.performAsCurrentDrawingAppearance(render)
            } else {
                render()
            }
            let result = thumbnail ?? source
            iconCache[key] = result
            return result
        }
    }

    func clearIconCache() {
        iconCache.removeAll()
    }

    private static func rasterizedThumbnail(_ source: NSImage, pointSize: CGFloat, scale: Int) -> NSImage {
        let pixels = Int(pointSize) * scale
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixels,
            pixelsHigh: pixels,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            source.size = NSSize(width: pointSize, height: pointSize)
            return source
        }
        rep.size = NSSize(width: pointSize, height: pointSize)
        NSGraphicsContext.saveGraphicsState()
        if let ctx = NSGraphicsContext(bitmapImageRep: rep) {
            NSGraphicsContext.current = ctx
            ctx.imageInterpolation = .high
            source.draw(
                in: NSRect(x: 0, y: 0, width: pointSize, height: pointSize),
                from: .zero,
                operation: .copy,
                fraction: 1
            )
        }
        NSGraphicsContext.restoreGraphicsState()
        let img = NSImage(size: NSSize(width: pointSize, height: pointSize))
        img.addRepresentation(rep)
        return img
    }
}

struct MenuPanel: View {
    static let width: CGFloat = 416
    static let size = NSSize(width: width, height: 470)

    let monitor: Monitoring
    @ObservedObject var coordinator: PopoverCoordinator
    var tools: FileTools = FileTools()
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage("serein.uninstall.permanentDelete") private var uninstallDirectDelete = false
    @AppStorage("serein.junk.permanentDelete") private var junkDirectDelete = false
    @StateObject private var state = PanelState()
    @FocusState private var appSearchFocused: Bool
    @FocusState private var junkSearchFocused: Bool
    @FocusState private var menuBarSearchFocused: Bool
    @State private var permissionPathsOverflow = false
    @Namespace private var trayNamespace

    private static let inset: CGFloat = 18
    private var ink: Color { MeterTone.toneColor(.storage) }
    private var isBusyForStatusBar: Bool { state.working || state.reclaiming }
    private var isOperating: Bool { state.reclaiming || state.workKind == .moving }
    private var isUninstallScreen: Bool {
        if case .uninstall = state.screen { return true }
        return false
    }
    private var activeDirectDelete: Bool {
        isUninstallScreen ? uninstallDirectDelete : junkDirectDelete
    }
    private var activeDirectDeleteBinding: Binding<Bool> {
        isUninstallScreen ? $uninstallDirectDelete : $junkDirectDelete
    }

    private var canReleaseAfterClosing: Bool {
        guard !state.working && !state.reclaiming && !state.menuBarLoading && !hasOverlay && state.terminatingPIDs.isEmpty else {
            return false
        }
        switch state.screen {
        case .overview, .memory, .applications, .menuBar:
            return true
        case .junk, .uninstall:
            return state.items.isEmpty && state.moveResult == nil
        }
    }

    private var hasOverlay: Bool {
        state.confirmMove || state.quitTarget != nil || state.showPermissions
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            VStack(spacing: 0) {
                header
                Divider()
                Group {
                    switch state.screen {
                    case .overview: overview
                    case .memory: memoryPanel
                    case .applications: appList
                    case .menuBar: menuBarPanel
                    case .junk, .uninstall: review
                    }
                }
                .id(state.screen.pageID)
                .transition(pageTransition)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .clipped()
                if state.screen != .overview && !isCompletedEmptyReview {
                    Divider()
                    footer
                }
            }
            .frame(width: Self.width)
            .frame(minHeight: 360, maxHeight: .infinity, alignment: .top)
            .blur(radius: hasOverlay && !MotionFeedback.reduceMotion ? 5 : 0)
            .scaleEffect(hasOverlay && !MotionFeedback.reduceMotion ? 0.985 : 1)
            .animation(MotionFeedback.trayEnter, value: hasOverlay)
            .allowsHitTesting(!hasOverlay)
            .accessibilityHidden(hasOverlay)

            if hasOverlay {
                overlayBackdrop
            }

            DropCollectorOverlay(isTargeted: state.isDropTargeted,
                                 successTrigger: state.dropSuccessTrigger,
                                 tint: ink)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            SereinSurfaceBackground()
        }
        .overlay {
            shortcutLayer
        }
        .environment(\.sereinAnimationsActive, coordinator.isPopoverVisible)
        .onDrop(of: [.fileURL], isTargeted: dropTargetBinding, perform: handleDrop(providers:))
        .onAppear {
            syncRunningBundleIDs()
            coordinator.canReleaseAfterClosing = canReleaseAfterClosing
            coordinator.isOperating = isOperating
            coordinator.setPreferredHeight(state.screen.preferredHeight, animated: false)
            coordinator.setBusy(isBusyForStatusBar)
            consumePendingRoute()
        }
        .onDisappear {
            if canReleaseAfterClosing {
                coordinator.setBusy(false)
                coordinator.isOperating = false
            }
            state.toastTask?.cancel()
            state.toastTask = nil
            if state.screen == .applications {
                state.appSizingCancelFlag?.cancel()
                state.appSizingTask?.cancel()
                state.appSizingTask = nil
                state.appSizing = false
            }
            state.clearIconCache()
        }
        .onChange(of: coordinator.isPopoverVisible) { visible in
            if !visible {
                state.clearIconCache()
            } else if state.screen == .memory {
                updateRunning()
            }
        }
        .onChange(of: isBusyForStatusBar) { busy in
            coordinator.setBusy(busy)
        }
        .onChange(of: isOperating) { value in
            coordinator.isOperating = value
        }
        .onChange(of: canReleaseAfterClosing) { value in
            coordinator.canReleaseAfterClosing = value
        }
        .onChange(of: state.search) { _ in
            if state.appListError != nil { state.appListError = nil }
        }
        .onChange(of: state.screen) { next in
            let height = (next == .overview && state.overviewToast != nil) ? 514 : next.preferredHeight
            coordinator.setPreferredHeight(height, animated: true)
        }
        .onChange(of: state.overviewToast) { toast in
            guard state.screen == .overview else { return }
            coordinator.setPreferredHeight(toast != nil ? 514 : state.screen.preferredHeight, animated: true)
        }
        .onChange(of: state.selected) { _ in
            state.previousSelectedBytes = selectedBytes
        }
        .onReceive(coordinator.$pendingRoute.compactMap { $0 }) { route in
            handleRoute(route)
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didLaunchApplicationNotification)) { _ in
            syncRunningBundleIDs()
            if state.screen == .memory { updateRunning() }
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didTerminateApplicationNotification)) { note in
            handleAppTerminated(note)
        }
    }

    private var pageTransition: AnyTransition {
        if MotionFeedback.reduceMotion { return .opacity }
        return .asymmetric(
            insertion: .opacity.combined(with: .offset(x: CGFloat(state.navDirection) * 18)),
            removal: .opacity.combined(with: .offset(x: CGFloat(-state.navDirection) * 14))
        )
    }

    @ViewBuilder
    private var shortcutLayer: some View {
        Button("") {
            guard !state.reclaiming, state.workKind != .moving else { return }
            NSApplication.shared.terminate(nil)
        }
        .keyboardShortcut("q", modifiers: .command)
        .frame(width: 0, height: 0).opacity(0)
        .accessibilityHidden(true)
    }

    private var dropTargetBinding: Binding<Bool> {
        Binding(
            get: { state.isDropTargeted },
            set: { next in
                let allow = !state.working && !hasOverlay && (state.screen == .overview || state.screen == .applications)
                state.isDropTargeted = allow && next
            }
        )
    }

    // MARK: - Overlay Trays

    private var overlayBackdrop: some View {
        ZStack(alignment: .bottom) {
            Color.black.opacity(0.18)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { dismissOverlay() }
                .accessibilityHidden(true)
                .transition(.opacity)

            Group {
                if state.showPermissions {
                    permissionsTray
                } else {
                    confirmationTray
                }
            }
            .matchedGeometryEffect(id: "traySurface", in: trayNamespace)
            .padding(.horizontal, Self.inset)
            .padding(.bottom, 12)
            .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .bottom)))
        }
        .zIndex(20)
    }

    private var confirmationTray: some View {
        let dark = colorScheme == .dark
        let quitting = state.quitTarget
        let hasSimulators = selectedSimulatorCount > 0
        let selectedItems = state.items.filter { state.selected.contains($0.id) }
        let selectedSystemCount = selectedItems.filter(\.requiresAdministrator).count
        let hasSystemFile = selectedSystemCount > 0
        let regularCount = max(0, state.selected.count - selectedSimulatorCount - selectedSystemCount)
        let hasRegular = regularCount > 0
        let directDelete = activeDirectDelete && hasRegular
        let isPermanent = directDelete || hasSimulators
        let isPartialPermanent = (hasSimulators && !directDelete && hasRegular) || (isPermanent && hasSystemFile)
        let title = quitting != nil ? "退出应用？" : isPartialPermanent ? "确认删除？" : isPermanent ? "确认永久删除？" : hasSystemFile ? "确认清理？" : "移到废纸篓？"
        let subtitle: String
        if let quitting {
            subtitle = "将向 \(quitting.name) 发送退出请求，未保存文稿可先保存。"
        } else if directDelete || hasSimulators {
            var parts: [String] = []
            if directDelete { parts.append("\(regularCount) 项直接删除（不经废纸篓）。") }
            if hasSimulators { parts.append("\(selectedSimulatorCount) 台模拟器通过 Xcode 删除。") }
            if hasSystemFile { parts.append("\(selectedSystemCount) 项系统残留需管理员授权移到系统恢复目录。") }
            if hasSimulators && !directDelete && hasRegular { parts.append("其余 \(regularCount) 项移到废纸篓。") }
            if hasSystemFile {
                if directDelete && hasSimulators {
                    parts.append("其中直接删除和模拟器删除不可恢复。")
                } else if directDelete {
                    parts.append("其中直接删除不可恢复。")
                } else {
                    parts.append("其中模拟器删除不可恢复。")
                }
            } else if hasSimulators && !directDelete && hasRegular {
                parts.append("其中模拟器删除不可恢复。")
            } else {
                parts.append("删除操作不可恢复。")
            }
            subtitle = parts.joined()
        } else if hasSystemFile {
            var parts = ["\(selectedSystemCount) 项系统残留需管理员授权移到系统恢复目录。"]
            if regularCount > 0 { parts.append("其余 \(regularCount) 项移到废纸篓。") }
            subtitle = parts.joined()
        } else {
            subtitle = "所选项目将移到废纸篓，随时可撤销恢复。"
        }

        let tone: MeterTone = quitting != nil ? .warning : (isPermanent ? .critical : (hasSystemFile ? .warning : .storage))
        let accent = MeterTone.toneColor(tone)
        let badgeIcon = isPermanent ? "flame.fill" : (hasSystemFile ? "lock.shield.fill" : "trash.fill")
        let traySegments = StorageSegment.build(from: state.items, selected: state.selected)
        let groupedSummary: [(category: String, count: Int, bytes: Int64)] = Dictionary(grouping: selectedItems, by: \.category)
            .map { (category: $0.key, count: $0.value.count, bytes: $0.value.reduce(0) { $0 + $1.bytes }) }
            .sorted {
                if $0.bytes != $1.bytes { return $0.bytes > $1.bytes }
                return $0.category.localizedStandardCompare($1.category) == .orderedAscending
            }
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)

        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                if let quitting, let appIcon = state.icon(for: quitting.app) {
                    Image(nsImage: appIcon)
                        .resizable()
                        .frame(width: 40, height: 40)
                        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .shadow(color: .black.opacity(0.16), radius: 5, y: 2)
                        .accessibilityHidden(true)
                } else {
                    ZStack {
                        Circle()
                            .fill(accent.opacity(dark ? 0.20 : 0.14))
                            .frame(width: 40, height: 40)
                        Circle()
                            .strokeBorder(accent.opacity(0.32), lineWidth: 1)
                            .frame(width: 40, height: 40)
                        Image(systemName: badgeIcon)
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(accent)
                    }
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.system(size: 15.5, weight: .semibold))
                        .accessibilityAddTraits(.isHeader)
                    Text(subtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(Color.sereinSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if quitting == nil {
                HStack(spacing: 6) {
                    trayStatPill(icon: "checkmark.circle", text: "\(state.selected.count) 项", tint: accent)
                    trayStatPill(icon: "internaldrive", text: formatBytes(selectedBytes), tint: accent)
                    let isAllPermanent = isPermanent && !hasSystemFile && (directDelete || !hasRegular)
                    trayStatPill(
                        icon: isPermanent ? "exclamationmark.triangle" : (hasSystemFile ? "lock.shield" : "arrow.uturn.backward.circle"),
                        text: isAllPermanent ? "不可恢复" : (isPermanent ? "含不可恢复项" : (hasSystemFile ? (hasRegular ? "含授权归档" : "需授权归档") : "可恢复")),
                        tint: isPermanent ? MeterTone.toneColor(.critical) : (hasSystemFile ? MeterTone.toneColor(.warning) : MeterTone.toneColor(.normal))
                    )
                }

                if !groupedSummary.isEmpty {
                    VStack(spacing: 5) {
                        ForEach(Array(groupedSummary.prefix(3)), id: \.category) { entry in
                            let dotColor = CategoryVisual.color(for: entry.category, in: traySegments, dark: dark)
                                ?? Color.sereinSecondary
                            HStack(spacing: 7) {
                                Circle().fill(dotColor).frame(width: 6, height: 6)
                                Text(entry.category)
                                    .font(.system(size: 11.5, weight: .medium))
                                    .lineLimit(1)
                                Text(entry.category == "模拟器设备" ? "\(entry.count) 台" : "\(entry.count) 项")
                                    .font(.system(size: 10.5))
                                    .monospacedDigit()
                                    .foregroundStyle(Color.sereinSecondary)
                                Spacer()
                                Text(formatBytes(entry.bytes))
                                    .font(.system(size: 11.5, weight: .medium))
                                    .monospacedDigit()
                                    .foregroundStyle(Color.sereinSecondary)
                            }
                        }
                        if groupedSummary.count > 3 {
                            HStack {
                                Text("另有 \(groupedSummary.count - 3) 类已选项目")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(Color.sereinSecondary)
                                Spacer()
                            }
                        }
                    }
                    .padding(.horizontal, 10).padding(.vertical, 8)
                    .background(Color.primary.opacity(dark ? 0.06 : 0.04), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                    }
                }
            }

            HStack(spacing: 9) {
                Spacer()
                Button("取消", role: .cancel, action: dismissOverlay)
                    .buttonStyle(SubtlePillButtonStyle())
                    .keyboardShortcut(.cancelAction)
                if quitting == nil && isPermanent {
                    let holdLabel = (hasSimulators && !directDelete && hasRegular) || hasSystemFile
                        ? "按住确认删除"
                        : "按住永久删除"
                    HoldToDeleteButton(
                        title: holdLabel,
                        holdingTitle: "继续按住…",
                        restingColor: MeterTone.toneColor(.critical),
                        fillColor: MeterTone.buttonFillColor(.critical),
                        icon: "flame.fill"
                    ) {
                        dismissOverlay()
                        moveSelection()
                    }
                } else {
                    Button(role: .destructive) {
                        if quitting != nil {
                            quitSelectedApp()
                        } else {
                            dismissOverlay()
                            moveSelection()
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: quitting != nil ? "power" : (hasSystemFile ? "lock.shield" : "trash"))
                                .font(.system(size: 11, weight: .semibold))
                            Text(quitting != nil ? "退出应用" : hasSystemFile ? "授权并清理" : "移到废纸篓")
                        }
                    }
                    .buttonStyle(ProminentFillButtonStyle(fill: MeterTone.buttonFillColor(quitting != nil ? .warning : (hasSystemFile ? .warning : .storage))))
                }
            }
        }
        .padding(16)
                .background {
                    SereinSurfaceBackground(tintOpacityLight: 0.62, tintOpacityDark: 0.68)
                        .clipShape(shape)
                        .shadow(color: .black.opacity(0.28), radius: 18, y: 8)
                    shape.fill(
                        RadialGradient(
                            colors: [accent.opacity(dark ? 0.14 : 0.08), .clear],
                            center: .topLeading,
                            startRadius: 8,
                            endRadius: 220
                        )
                    )
                }
        .overlay {
            shape.strokeBorder(
                LinearGradient(
                    colors: [Color.white.opacity(dark ? 0.22 : 0.78), Color.primary.opacity(0.10)],
                    startPoint: .top,
                    endPoint: .bottom
                ),
                lineWidth: 1
            )
            .allowsHitTesting(false)
        }
        .accessibilityElement(children: .contain)
    }

    private func trayStatPill(icon: String, text: String, tint: Color) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon).font(.system(size: 10, weight: .semibold))
            Text(text).font(.system(size: 10.5, weight: .medium)).monospacedDigit()
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 7).padding(.vertical, 3.5)
        .background(tint.opacity(0.08), in: Capsule())
    }

    private var permissionsTray: some View {
        let dark = colorScheme == .dark
        let accent = MeterTone.toneColor(.warning)
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        let sortedPaths = (state.screen == .applications ? state.appInaccessible : state.inaccessible).sorted()
        let paths = sortedPaths.joined(separator: "\n")
        let maxListHeight: CGFloat = 146

        func pathList(selectable: Bool) -> some View {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(sortedPaths, id: \.self) { path in
                    HStack(alignment: .top, spacing: 6) {
                        Circle()
                            .fill(accent.opacity(0.75))
                            .frame(width: 4.5, height: 4.5)
                            .padding(.top, 5)
                        let label = Text(path)
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(Color.sereinSecondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if selectable {
                            label.textSelection(.enabled)
                        } else {
                            label
                        }
                    }
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
        }

        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                ZStack {
                    Circle().fill(accent.opacity(dark ? 0.20 : 0.14)).frame(width: 40, height: 40)
                    Circle().strokeBorder(accent.opacity(0.32), lineWidth: 1).frame(width: 40, height: 40)
                    Image(systemName: "lock.shield.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(accent)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text("未能检查部分路径")
                        .font(.system(size: 15.5, weight: .semibold))
                        .accessibilityAddTraits(.isHeader)
                    Text("受保护目录需要「完全磁盘访问权限」，已被安全跳过。")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.sereinSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            CappedScrollHeightLayout(maxHeight: maxListHeight) {
                ScrollView {
                    pathList(selectable: true)
                        .background(
                            GeometryReader { proxy in
                                Color.clear.preference(key: PermissionListHeightKey.self, value: proxy.size.height)
                            }
                        )
                        .padding(.bottom, permissionPathsOverflow ? 10 : 0)
                }
                .scrollIndicators(.visible, axes: .vertical)
                .mask {
                    VStack(spacing: 0) {
                        Color.black
                        if permissionPathsOverflow {
                            LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                                .frame(height: 18)
                        }
                    }
                }
                pathList(selectable: false)
                    .fixedSize(horizontal: false, vertical: true)
                    .hidden()
                    .accessibilityHidden(true)
            }
            .onPreferenceChange(PermissionListHeightKey.self) { height in
                permissionPathsOverflow = height > maxListHeight + 0.5
            }
            .background(Color.primary.opacity(dark ? 0.06 : 0.04), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
            }

            HStack(spacing: 9) {
                Button {
                    let pb = NSPasteboard.general
                    pb.clearContents()
                    pb.setString(paths, forType: .string)
                    withAnimation(MotionFeedback.quick) { state.copiedPermissions = true }
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(1500))
                        withAnimation(MotionFeedback.quick) { state.copiedPermissions = false }
                    }
                } label: {
                    HStack(spacing: 4) {
                        if state.copiedPermissions {
                            Image(systemName: "checkmark").font(.system(size: 10, weight: .semibold))
                        }
                        Text(state.copiedPermissions ? "已拷贝" : "拷贝路径")
                    }
                }
                .buttonStyle(SubtlePillButtonStyle(tint: state.copiedPermissions ? MeterTone.toneColor(.normal) : nil,
                                                   active: state.copiedPermissions))
                Spacer()
                Button("关闭", role: .cancel, action: dismissOverlay)
                    .buttonStyle(SubtlePillButtonStyle())
                    .keyboardShortcut(.cancelAction)
                Button("打开系统设置") {
                    dismissOverlay()
                    PermissionGuideController.shared.show(kind: .fullDiskAccess)
                }
                .buttonStyle(ProminentFillButtonStyle(fill: MeterTone.buttonFillColor(.warning)))
            }
        }
        .padding(16)
                .background {
                    SereinSurfaceBackground(tintOpacityLight: 0.62, tintOpacityDark: 0.68)
                        .clipShape(shape)
                        .shadow(color: .black.opacity(0.28), radius: 18, y: 8)
                    shape.fill(
                        RadialGradient(
                            colors: [accent.opacity(dark ? 0.14 : 0.08), .clear],
                            center: .topLeading,
                            startRadius: 8,
                            endRadius: 220
                        )
                    )
                }
        .overlay {
            shape.strokeBorder(
                LinearGradient(
                    colors: [Color.white.opacity(dark ? 0.22 : 0.78), Color.primary.opacity(0.10)],
                    startPoint: .top,
                    endPoint: .bottom
                ),
                lineWidth: 1
            )
            .allowsHitTesting(false)
        }
        .accessibilityElement(children: .contain)
        .onDisappear { permissionPathsOverflow = false }
    }

    private func dismissOverlay() {
        withAnimation(MotionFeedback.trayExit) {
            state.quitTarget = nil
            state.confirmMove = false
            state.showPermissions = false
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 10) {
            if state.screen == .overview {
                Image(nsImage: state.appIcon(dark: colorScheme == .dark))
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 32, height: 32)
                    .accessibilityHidden(true)
            } else {
                IconActionButton(icon: "chevron.left", label: "返回", action: goBack)
                    .disabled(state.workKind == .moving || state.reclaiming || hasOverlay)
                    .keyboardShortcut("[", modifiers: .command)
            }
            Text(state.screen.title)
                .font(.system(size: state.screen == .overview ? 20 : 17, weight: .semibold))
                .lineLimit(1)
                .accessibilityAddTraits(.isHeader)
            Spacer()
            if state.screen == .overview {
                Menu {
                    Button("打开活动监视器") {
                        let url = URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app")
                        NSWorkspace.shared.open(url)
                    }
                    Button("打开废纸篓") {
                        let trash = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash")
                        NSWorkspace.shared.open(trash)
                    }
                    Divider()
                    Button("退出 Serein") {
                        NSApplication.shared.terminate(nil)
                    }
                    .disabled(state.reclaiming || state.workKind == .moving)
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(Color.sereinSecondary)
                        .frame(width: 27, height: 27)
                        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .tint(Color.sereinSecondary)
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("更多操作")
                .accessibilityLabel("更多操作")
            } else if state.screen == .junk {
                IconActionButton(
                    icon: "magnifyingglass",
                    label: "筛选扫描结果",
                    active: state.showJunkSearch,
                    tint: ink
                ) {
                    toggleJunkSearch()
                }
                .disabled(hasOverlay || ((state.workKind == .scanning || state.items.isEmpty) && !state.showJunkSearch))
                .keyboardShortcut("f", modifiers: .command)
            }
        }
        .padding(.horizontal, Self.inset)
        .frame(height: 55)
    }

    // MARK: - Overview

    private var overview: some View {
        VStack(spacing: 12) {
            LiveMetrics(monitor: monitor) { readings in overviewMetrics(readings) }
            VStack(spacing: 0) {
                ActionRowView(title: "清理内存", detail: "释放闲置内存，或退出所选应用", icon: "memorychip", ink: ink) {
                    show(.memory)
                    updateRunning()
                }
                Divider().padding(.leading, 52)
                ActionRowView(title: "强力卸载", detail: "查看应用程序和关联文件，支持拖入 .app", icon: "shippingbox", ink: ink) {
                    showApplications()
                }
                Divider().padding(.leading, 52)
                ActionRowView(title: "垃圾清理", detail: "扫描缓存、日志和构建产物", icon: "sparkle.magnifyingglass", ink: ink) {
                    scanJunk()
                }
                Divider().padding(.leading, 52)
                ActionRowView(title: "状态栏隐藏", detail: "选择可原生隐藏的菜单栏图标并执行隐藏", icon: "eye.slash", ink: ink) {
                    openMenuBarHider()
                }
            }
            .padding(.vertical, 2)
            if let toast = state.overviewToast {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 10.5))
                        .accessibilityHidden(true)
                    Text(toast)
                        .font(.system(size: 11.5, weight: .medium))
                }
                .foregroundStyle(MeterTone.toneColor(.warning))
                .padding(.horizontal, 12).padding(.vertical, 5)
                .background(MeterTone.toneColor(.warning).opacity(0.10), in: Capsule())
                .overlay {
                    Capsule().strokeBorder(MeterTone.toneColor(.warning).opacity(0.24), lineWidth: 1)
                }
                .frame(maxWidth: .infinity, alignment: .center)
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .padding(.horizontal, Self.inset)
        .padding(.vertical, 16)
    }

    private func overviewMetrics(_ readings: Monitoring) -> some View {
        let diskAvailable = readings.disk?.available ?? 0
        let diskCountsDown = diskAvailable < state.previousDiskAvailable
        let usedPctText: String = readings.disk.map { disk in
            let usedPrefix = disk.usedFraction.map { "已用 \(Int(($0 * 100).rounded()))% · " } ?? ""
            return "\(usedPrefix)总容量 \(formatBytes(disk.total))"
        } ?? "容量暂不可用"

        return HStack(alignment: .top, spacing: 0) {
            Button { scanJunk() } label: {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 4) {
                        Label("启动盘可用", systemImage: "internaldrive")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Color.sereinSecondary)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(Color.sereinSecondary)
                    }
                    RollingMetricText(
                        text: readings.disk.map { formatBytes($0.available) } ?? "—",
                        numericValue: Double(diskAvailable),
                        countsDown: diskCountsDown
                    )
                    .font(.system(size: 26, weight: .semibold, design: .rounded))
                    .lineLimit(1).minimumScaleFactor(0.7)
                    .frame(height: 32, alignment: .leading)
                    GeometryReader { box in
                        ZStack(alignment: .leading) {
                            Capsule().fill(ink.opacity(0.15))
                            if let ratio = readings.disk?.usedFraction {
                                let barColor = MeterTone.toneColor(.disk(ratio))
                                let fillWidth = max(6, box.size.width * ratio)
                                ZStack(alignment: .trailing) {
                                    Capsule()
                                        .fill(
                                            LinearGradient(
                                                colors: [barColor.opacity(0.84), barColor],
                                                startPoint: .leading,
                                                endPoint: .trailing
                                            )
                                        )
                                    Circle()
                                        .fill(Color.white.opacity(0.72))
                                        .frame(width: 3.5, height: 3.5)
                                        .padding(.trailing, 1.5)
                                }
                                .frame(width: fillWidth)
                                .animation(MotionFeedback.snappy, value: ratio)
                            }
                        }
                        .frame(height: 5.5).frame(maxHeight: .infinity)
                    }
                    .frame(height: 22)
                    Text(usedPctText)
                        .font(.system(size: 10.5))
                        .monospacedDigit()
                        .foregroundStyle(Color.sereinSecondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .frame(height: 18, alignment: .leading)
                }
                .modifier(MetricCard())
            }
            .buttonStyle(CardHoverButtonStyle())
            .onChange(of: diskAvailable) { state.previousDiskAvailable = $0 }

            Rectangle()
                .fill(Color.primary.opacity(0.10))
                .frame(width: 1, height: 98)
                .padding(.vertical, 17)
                .accessibilityHidden(true)

            Button {
                show(.memory)
                updateRunning()
            } label: {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 4) {
                        Label("内存占用", systemImage: "memorychip")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Color.sereinSecondary)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(Color.sereinSecondary)
                    }
                    RollingMetricText(
                        text: readings.memory?.percent.map { "\($0)%" } ?? "—",
                        numericValue: Double(readings.memory?.percent ?? 0),
                        countsDown: false
                    )
                    .font(.system(size: 26, weight: .semibold, design: .rounded))
                    .lineLimit(1).minimumScaleFactor(0.65)
                    .frame(height: 32, alignment: .leading)
                    MemoryMeter(fraction: readings.memory?.fraction)
                        .frame(height: 22)
                        .accessibilityHidden(true)
                    HStack(spacing: 6) {
                        Text(readings.memory.map { "\(formatMemoryBytes(Int64($0.used))) / \(formatMemoryBytes(Int64($0.total)))" } ?? "等待内存读数")
                            .font(.system(size: 10.5))
                            .monospacedDigit()
                            .foregroundStyle(Color.sereinSecondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                        Spacer(minLength: 2)
                        pressureBadge(readings.pressure)
                    }
                    .frame(height: 18)
                }
                .modifier(MetricCard())
            }
            .buttonStyle(CardHoverButtonStyle())
        }
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .glassCard(cornerRadius: 14)
    }

    @ViewBuilder
    private func pressureBadge(_ pressure: MemoryPressure?) -> some View {
        let tone = MeterTone.pressure(pressure)
        let color = MeterTone.toneColor(tone)
        let pulseActive = pressure == .warning || pressure == .critical
        HStack(spacing: 4) {
            PulseStatusDot(color: color, size: 5.5, active: pulseActive)
                .frame(width: 9, height: 9)
            Text(pressure?.rawValue ?? "未知")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(color)
        }
        .padding(.horizontal, 6.5).padding(.vertical, 2)
        .background(color.opacity(0.12), in: Capsule())
        .fixedSize()
    }

    // MARK: - Applications

    private var appList: some View {
        let dark = colorScheme == .dark
        let matches = matchingApps
        return VStack(spacing: 0) {
            HStack(spacing: 9) {
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass").foregroundStyle(Color.sereinSecondary)
                        .accessibilityHidden(true)
                    TextField("", text: $state.search, prompt: Text("搜索应用").foregroundColor(Color.sereinSecondary))
                        .textFieldStyle(.plain)
                        .focused($appSearchFocused)
                        .onExitCommand {
                            if !state.search.isEmpty {
                                state.search = ""
                            } else {
                                goBack()
                            }
                        }
                    if !state.search.isEmpty {
                        Button { state.search = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(Color.sereinSecondary)
                                .frame(width: 20, height: 20)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("清除搜索")
                        .accessibilityLabel("清除搜索")
                    }
                }
                .padding(.horizontal, 9).frame(height: 29)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(appSearchFocused ? ink.opacity(0.82) : (dark ? Color.white.opacity(0.36) : Color.black.opacity(0.45)),
                                      lineWidth: appSearchFocused ? 1.2 : 1)
                        .allowsHitTesting(false)
                }
                .animation(MotionFeedback.quick, value: appSearchFocused)
                Button("选择 .app…", action: pickApplication)
                    .buttonStyle(SubtlePillButtonStyle())
                    .disabled(state.working)
            }
            .padding(.horizontal, Self.inset).frame(height: 53)
            .background {
                Button("") { appSearchFocused = true }
                    .keyboardShortcut("f", modifiers: .command)
                    .frame(width: 0, height: 0).opacity(0)
                    .accessibilityHidden(true)
            }
            if !state.apps.isEmpty && !state.working {
                let totalAppBytes = state.apps.reduce(Int64(0)) { $0 + (state.appSizes[$1.id] ?? 0) }
                HStack(spacing: 6) {
                    if state.appSizing {
                        HStack(spacing: 5) {
                            PulseStatusDot(color: ink, size: 4.5, active: true)
                                .frame(width: 9, height: 9)
                            Text("计算体积 \(state.appSizedCount)/\(state.apps.count)")
                                .font(.system(size: 11, weight: .medium))
                                .monospacedDigit()
                                .foregroundStyle(Color.sereinSecondary)
                        }
                    } else {
                        Text("主程序合计 \(formatBytes(totalAppBytes))")
                            .font(.system(size: 11, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(Color.sereinSecondary)
                            .help("列表按 .app 主程序体积排序；点进应用可查看关联缓存与数据")
                    }
                    Spacer()
                    HStack(spacing: 5) {
                        Button {
                            MotionFeedback.haptic(.alignment)
                            withAnimation(MotionFeedback.snappy) {
                                state.appSort = state.appSort == .sizeDesc ? .sizeAsc : .sizeDesc
                            }
                        } label: {
                            HStack(spacing: 3) {
                                Text("大小")
                                Image(systemName: state.appSort == .sizeAsc ? "arrow.up" : "arrow.down")
                                    .font(.system(size: 9, weight: .bold))
                            }
                        }
                        .buttonStyle(SubtlePillButtonStyle(tint: ink, active: state.appSort != .nameAsc, compact: true))
                        .help("按空间占用排序（默认从高到低）")

                        Button("名称") {
                            MotionFeedback.haptic(.alignment)
                            withAnimation(MotionFeedback.snappy) {
                                state.appSort = .nameAsc
                            }
                        }
                        .buttonStyle(SubtlePillButtonStyle(tint: ink, active: state.appSort == .nameAsc, compact: true))
                        .help("按名称 A–Z 排序")

                        Button {
                            showApplications(direction: 0, forceRefreshSizes: true)
                        } label: {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 10.5, weight: .semibold))
                        }
                        .buttonStyle(SubtlePillButtonStyle(compact: true, iconOnly: true))
                        .disabled(state.working || hasOverlay)
                        .keyboardShortcut("r", modifiers: .command)
                        .help("刷新应用列表与体积")
                        .accessibilityLabel("刷新应用列表与体积")
                    }
                }
                .padding(.horizontal, Self.inset)
                .padding(.bottom, 8)
            }
            Divider()
            if state.working {
                VStack(spacing: 12) {
                    ZStack {
                        Circle()
                            .stroke(ink.opacity(0.18), lineWidth: 1.5)
                            .frame(width: 44, height: 44)
                        PulseStatusDot(color: ink, size: 7, active: true)
                    }
                    Text("正在检索已安装应用")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Color.sereinSecondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if matches.isEmpty {
                loading(state.search.isEmpty ? "没有找到已安装的应用" : "没有匹配的应用", spinner: false)
            } else {
                let maxAppBytes = max(1, state.apps.compactMap { state.appSizes[$0.id] }.max() ?? 1)
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(matches.enumerated()), id: \.element.id) { index, app in
                            AppRowView(
                                app: app,
                                icon: state.icon(for: app.url.path),
                                size: state.appSizes[app.id],
                                maxBytes: maxAppBytes,
                                isSizing: state.appSizing,
                                isRunning: isAppRunning(app)
                            ) {
                                scanUninstall(app)
                            }
                            if index < matches.count - 1 {
                                Divider().padding(.leading, 46)
                            }
                        }
                    }
                    .padding(.horizontal, 10).padding(.vertical, 5)
                }
                .sereinScrollEdge()
            }
        }
        .onAppear {
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(60))
                if state.screen == .applications { appSearchFocused = true }
            }
        }
    }

    // MARK: - Menu Bar Hider

    private var matchingMenuBarCandidates: [MenuBarHideCandidate] {
        let q = state.menuBarSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return state.menuBarCandidates }
        return state.menuBarCandidates.filter {
            $0.name.localizedCaseInsensitiveContains(q)
                || $0.bundleIdentifier.localizedCaseInsensitiveContains(q)
                || ($0.note?.localizedCaseInsensitiveContains(q) ?? false)
        }
    }

    private var nativeHideableCandidates: [MenuBarHideCandidate] {
        matchingMenuBarCandidates.filter(\.canNativeHide)
    }

    private var sandboxedMenuBarCandidates: [MenuBarHideCandidate] {
        matchingMenuBarCandidates.filter { !$0.canNativeHide }
    }

    private var selectedMenuBarCandidates: [MenuBarHideCandidate] {
        state.menuBarCandidates.filter { state.menuBarSelected.contains($0.id) && $0.canNativeHide }
    }

    private var menuBarSelectionAllHidden: Bool {
        let sel = selectedMenuBarCandidates
        return !sel.isEmpty && sel.allSatisfy(\.isSystemHidden)
    }

    private var menuBarPanel: some View {
        let dark = colorScheme == .dark
        let hideable = nativeHideableCandidates
        let sandboxed = sandboxedMenuBarCandidates

        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(Color.sereinSecondary)
                        .accessibilityHidden(true)
                    TextField("", text: $state.menuBarSearch, prompt: Text("搜索可原生隐藏的应用").foregroundColor(Color.sereinSecondary))
                        .textFieldStyle(.plain)
                        .focused($menuBarSearchFocused)
                        .onExitCommand {
                            if !state.menuBarSearch.isEmpty {
                                state.menuBarSearch = ""
                            } else {
                                goBack()
                            }
                        }
                    if !state.menuBarSearch.isEmpty {
                        Button { state.menuBarSearch = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(Color.sereinSecondary)
                                .frame(width: 20, height: 20)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("清除搜索")
                        .accessibilityLabel("清除搜索")
                    }
                }
                .padding(.horizontal, 9).frame(height: 29)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(menuBarSearchFocused ? ink.opacity(0.82) : (dark ? Color.white.opacity(0.36) : Color.black.opacity(0.45)),
                                      lineWidth: menuBarSearchFocused ? 1.2 : 1)
                        .allowsHitTesting(false)
                }
                .animation(MotionFeedback.quick, value: menuBarSearchFocused)

                Button {
                    refreshMenuBarCandidates()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11.5, weight: .semibold))
                }
                .buttonStyle(SubtlePillButtonStyle(iconOnly: true))
                .disabled(state.menuBarLoading || hasOverlay)
                .keyboardShortcut("r", modifiers: .command)
                .help("重新扫描菜单栏图标")
                .accessibilityLabel("重新扫描菜单栏图标")

                Button("系统设置") {
                    MenuBarHiderTools.openMenuBarSystemSettings()
                }
                .buttonStyle(SubtlePillButtonStyle())
                .help("打开 macOS「系统设置 → 菜单栏」")
            }
            .padding(.horizontal, Self.inset)
            .frame(height: 53)
            .background {
                Button("") { menuBarSearchFocused = true }
                    .keyboardShortcut("f", modifiers: .command)
                    .frame(width: 0, height: 0).opacity(0)
                    .accessibilityHidden(true)
            }

            if !state.menuBarHasAccessibility {
                HStack(spacing: 8) {
                    Image(systemName: "info.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(ink)
                        .accessibilityHidden(true)
                    Text("已读取偏好中的可隐藏应用；授辅助功能可补充扫描全部实时折叠区。")
                        .font(.system(size: 11))
                        .foregroundStyle(Color.sereinSecondary)
                        .lineLimit(2)
                    Spacer(minLength: 4)
                    Button("去授权") {
                        PermissionGuideController.shared.show(kind: .accessibility) {
                            state.menuBarHasAccessibility = MenuBarHiderTools.hasAccessibilityPermission
                            if state.screen == .menuBar {
                                refreshMenuBarCandidates()
                            }
                        }
                    }
                    .buttonStyle(SubtlePillButtonStyle(tint: ink, active: true, compact: true))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(ink.opacity(dark ? 0.14 : 0.08), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .padding(.horizontal, Self.inset)
                .padding(.bottom, 8)
            }

            if let result = state.menuBarResult {
                menuBarResultBanner(result, dark: dark)
                    .padding(.horizontal, Self.inset)
                    .padding(.bottom, 8)
            }

            Divider()

            if state.menuBarLoading {
                VStack(spacing: 12) {
                    ZStack {
                        Circle()
                            .stroke(ink.opacity(0.18), lineWidth: 1.5)
                            .frame(width: 44, height: 44)
                        PulseStatusDot(color: ink, size: 7, active: true)
                    }
                    Text("正在扫描可原生隐藏的状态栏图标")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Color.sereinSecondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if hideable.isEmpty && sandboxed.isEmpty {
                loading(state.menuBarSearch.isEmpty ? "没有发现可原生隐藏的第三方图标" : "没有匹配的应用", spinner: false)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 3) {
                        if !hideable.isEmpty {
                            HStack(spacing: 6) {
                                Text("支持原生隐藏（\(hideable.count)）")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(Color.sereinSecondary)
                                Spacer()
                                let selectableIDs = hideable.filter { !$0.isSystemHidden }.map(\.id)
                                if !selectableIDs.isEmpty {
                                    let allSelected = selectableIDs.allSatisfy { state.menuBarSelected.contains($0) }
                                    Button(allSelected ? "取消全选" : "全选未隐藏") {
                                        MotionFeedback.haptic(.alignment)
                                        if allSelected {
                                            state.menuBarSelected.subtract(selectableIDs)
                                        } else {
                                            state.menuBarSelected.formUnion(selectableIDs)
                                        }
                                    }
                                    .buttonStyle(.link)
                                    .font(.system(size: 11))
                                    .foregroundStyle(ink)
                                }
                            }
                            .padding(.horizontal, 8)
                            .padding(.top, 4)
                            .padding(.bottom, 2)

                            ForEach(hideable) { item in
                                MenuBarHideRowView(
                                    item: item,
                                    icon: item.appPath.map { state.icon(for: $0) },
                                    isSelected: state.menuBarSelected.contains(item.id),
                                    needsRelaunch: state.menuBarPendingRelaunchIDs.contains(item.id),
                                    tint: ink,
                                    fillColor: MeterTone.buttonFillColor(.storage),
                                    onToggleSelect: {
                                        MotionFeedback.haptic(.alignment)
                                        if state.menuBarSelected.contains(item.id) {
                                            state.menuBarSelected.remove(item.id)
                                        } else {
                                            state.menuBarSelected.insert(item.id)
                                        }
                                    },
                                    onQuickRestore: {
                                        applyMenuBarVisibility(hidden: false, targets: [item])
                                    },
                                    onRelaunch: {
                                        relaunchMenuBarCandidates([item])
                                    }
                                )
                            }
                        }

                        if !sandboxed.isEmpty {
                            Divider()
                                .padding(.vertical, 6)
                                .padding(.horizontal, 8)

                            HStack(spacing: 6) {
                                Text("沙盒应用 · 请在系统设置中即时开关（\(sandboxed.count)）")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(Color.sereinSecondary)
                                Spacer()
                            }
                            .padding(.horizontal, 8)
                            .padding(.bottom, 2)

                            ForEach(sandboxed) { item in
                                HStack(spacing: 9) {
                                    Group {
                                        if let path = item.appPath {
                                            Image(nsImage: state.icon(for: path)).resizable()
                                        } else {
                                            Image(systemName: "app")
                                        }
                                    }
                                    .frame(width: 24, height: 24)
                                    .clipShape(RoundedRectangle(cornerRadius: 5.5, style: .continuous))
                                    .accessibilityHidden(true)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.name)
                                            .font(.system(size: 12.5, weight: .medium))
                                            .lineLimit(1)
                                        Text("容器受系统保护，不支持直接写入偏好")
                                            .font(.system(size: 10.5))
                                            .foregroundStyle(Color.sereinSecondary)
                                            .lineLimit(1)
                                    }
                                    Spacer(minLength: 6)
                                    Button("去设置") {
                                        MenuBarHiderTools.openMenuBarSystemSettings()
                                    }
                                    .buttonStyle(SubtlePillButtonStyle(compact: true))
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 6)
                                .contextMenu {
                                    if let path = item.appPath {
                                        Button("在访达中显示") {
                                            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                                        }
                                    }
                                    Button("拷贝 Bundle ID") {
                                        let pb = NSPasteboard.general
                                        pb.clearContents()
                                        pb.setString(item.bundleIdentifier, forType: .string)
                                    }
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                }
                .sereinScrollEdge()
            }
        }
    }

    private func menuBarResultBanner(_ result: MenuBarHideActionResult, dark: Bool) -> some View {
        let hasFailure = !result.failed.isEmpty
        let tone: MeterTone = hasFailure ? .warning : .normal
        let tint = MeterTone.toneColor(tone)
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        let affectedRunning = state.menuBarCandidates.filter {
            result.appliedIDs.contains($0.id)
                && state.menuBarPendingRelaunchIDs.contains($0.id)
                && $0.isRunning
        }

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 7) {
                Image(systemName: hasFailure ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(tint)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1.5) {
                    Text(result.wasRestoring
                         ? "已恢复 \(result.appliedNames.count) 个应用的原生显示"
                         : "已为 \(result.appliedNames.count) 个应用写入原生隐藏")
                        .font(.system(size: 12, weight: .semibold))
                    if !affectedRunning.isEmpty {
                        Text("重启对应运行中的应用后即可立即生效（彻底从菜单栏消失或恢复）")
                            .font(.system(size: 10.5))
                            .foregroundStyle(Color.sereinSecondary)
                    } else if let firstFail = result.failed.first {
                        Text("\(firstFail.name)：\(firstFail.reason)")
                            .font(.system(size: 10.5))
                            .foregroundStyle(Color.sereinSecondary)
                    }
                }
                Spacer(minLength: 4)
                Button {
                    withAnimation(MotionFeedback.quick) { state.menuBarResult = nil }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color.sereinSecondary)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("关闭提示")
                .accessibilityLabel("关闭提示")
            }

            if !affectedRunning.isEmpty && !selectedMenuBarCandidates.isEmpty {
                HStack(spacing: 8) {
                    Button("重启这 \(affectedRunning.count) 个应用立即生效") {
                        relaunchMenuBarCandidates(affectedRunning)
                    }
                    .buttonStyle(SubtlePillButtonStyle(tint: ink, active: true, compact: true))
                    Spacer()
                }
                .padding(.leading, 20)
            }
        }
        .padding(10)
        .background(tint.opacity(dark ? 0.12 : 0.08), in: shape)
        .overlay {
            shape.strokeBorder(tint.opacity(0.24), lineWidth: 1)
                .allowsHitTesting(false)
        }
    }

    @ViewBuilder
    private var menuBarFooterContent: some View {
        let selected = selectedMenuBarCandidates
        let isRestoring = menuBarSelectionAllHidden
        let pendingRunning = state.menuBarCandidates.filter {
            state.menuBarPendingRelaunchIDs.contains($0.id) && $0.isRunning
        }

        VStack(alignment: .leading, spacing: 2.5) {
            if !selected.isEmpty {
                Text(isRestoring ? "已选 \(selected.count) 项 · 将恢复原生显示" : "已选 \(selected.count) 项 · 将执行原生隐藏")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Color.primary)
                    .lineLimit(1)
                Text("通过 macOS 原生 VisibleCC 偏好控制，可随时恢复")
                    .font(.caption2)
                    .foregroundStyle(Color.sereinSecondary)
                    .lineLimit(1)
            } else if !pendingRunning.isEmpty {
                Text("\(pendingRunning.count) 个应用待重启生效")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(MeterTone.toneColor(.warning))
                Text("点击右侧按钮或手动重启对应应用即可生效")
                    .font(.caption2)
                    .foregroundStyle(Color.sereinSecondary)
            } else {
                Text("勾选不关心的第三方图标")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Color.sereinSecondary)
                Text("写入原生隐藏后，系统原生 >> 展开也不会再出现")
                    .font(.caption2)
                    .foregroundStyle(Color.sereinSecondary)
            }
        }
        Spacer()
        if selected.isEmpty && !pendingRunning.isEmpty {
            Button("重启生效 (\(pendingRunning.count))") {
                relaunchMenuBarCandidates(pendingRunning)
            }
            .buttonStyle(ProminentFillButtonStyle(fill: MeterTone.buttonFillColor(.storage)))
        } else {
            Button {
                applyMenuBarVisibility(hidden: !isRestoring, targets: selected)
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: isRestoring ? "eye" : "eye.slash")
                        .font(.system(size: 11, weight: .semibold))
                        .accessibilityHidden(true)
                    Text(isRestoring ? "恢复显示" : "执行隐藏")
                }
            }
            .buttonStyle(ProminentFillButtonStyle(fill: MeterTone.buttonFillColor(isRestoring ? .normal : .storage)))
            .disabled(selected.isEmpty || state.menuBarLoading || hasOverlay)
        }
    }

    private func openMenuBarHider() {
        guard state.workKind != .moving && !state.reclaiming && !hasOverlay else { return }
        cancelActiveScan()
        state.menuBarResult = nil
        show(.menuBar, direction: 1)
        refreshMenuBarCandidates()
    }

    private func refreshMenuBarCandidates() {
        state.menuBarScanTask?.cancel()
        state.menuBarLoading = true
        state.menuBarHasAccessibility = MenuBarHiderTools.hasAccessibilityPermission
        state.menuBarScanTask = Task { @MainActor in
            let discovered = await MenuBarHiderTools.scanCandidates(includeOverflowScan: true)
            guard !Task.isCancelled else { return }
            state.menuBarCandidates = discovered
            let validIDs = Set(discovered.filter(\.canNativeHide).map(\.id))
            state.menuBarSelected = state.menuBarSelected.intersection(validIDs)
            state.menuBarLoading = false
        }
    }

    private func applyMenuBarVisibility(hidden: Bool, targets: [MenuBarHideCandidate]) {
        guard !targets.isEmpty else { return }
        let result = MenuBarHiderTools.setNativeHidden(hidden, for: targets)
        state.menuBarResult = result
        for id in result.appliedIDs {
            state.menuBarSelected.remove(id)
            if targets.first(where: { $0.id == id })?.isRunning == true {
                state.menuBarPendingRelaunchIDs.insert(id)
            }
        }
        MotionFeedback.haptic(.levelChange)
        refreshMenuBarCandidates()
    }

    private func relaunchMenuBarCandidates(_ targets: [MenuBarHideCandidate]) {
        guard !targets.isEmpty else { return }
        MotionFeedback.haptic(.alignment)
        let targetIDs = Set(targets.map(\.id))
        withAnimation(MotionFeedback.quick) {
            if let result = state.menuBarResult,
               result.failed.isEmpty,
               Set(result.appliedIDs).isSubset(of: targetIDs) {
                state.menuBarResult = nil
            }
        }
        state.menuBarLoading = true
        Task { @MainActor in
            let relaunchedIDs = await MenuBarHiderTools.relaunchApplications(targets)
            state.menuBarPendingRelaunchIDs.subtract(relaunchedIDs)
            if let result = state.menuBarResult,
               result.failed.isEmpty,
               !result.appliedIDs.contains(where: { state.menuBarPendingRelaunchIDs.contains($0) }) {
                withAnimation(MotionFeedback.quick) {
                    state.menuBarResult = nil
                }
            }
            if !relaunchedIDs.isEmpty {
                try? await Task.sleep(for: .seconds(2.0))
            }
            if state.screen == .menuBar {
                refreshMenuBarCandidates()
            } else {
                state.menuBarLoading = false
            }
        }
    }

    // MARK: - Memory Panel

    private var memoryPanel: some View {
        VStack(spacing: 0) {
            LiveMetrics(monitor: monitor) { readings in
                let usedBytes = readings.memory?.used ?? 0
                let usedCountsDown = usedBytes < state.previousUsedBytes
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 12) {
                        Image(systemName: "memorychip")
                            .font(.system(size: 18, weight: .medium)).foregroundStyle(ink)
                            .frame(width: 37, height: 37)
                            .background(ink.opacity(0.10), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("内存占用").font(.system(size: 12)).foregroundStyle(Color.sereinSecondary)
                            HStack(alignment: .firstTextBaseline, spacing: 4) {
                                RollingMetricText(
                                    text: readings.memory.map { formatMemoryBytes(Int64($0.used)) } ?? "暂不可读",
                                    numericValue: Double(usedBytes),
                                    countsDown: usedCountsDown
                                )
                                .font(.system(size: 21, weight: .semibold, design: .rounded))
                                if let total = readings.memory?.total {
                                    Text("/ \(formatMemoryBytes(Int64(total)))")
                                        .font(.system(size: 11.5, weight: .medium))
                                        .monospacedDigit()
                                        .foregroundStyle(Color.sereinSecondary)
                                }
                            }
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                        }
                        Spacer()
                        Button {
                            reclaim()
                        } label: {
                            HStack(spacing: 5) {
                                if state.reclaiming {
                                    ProgressView().controlSize(.mini).colorScheme(.dark)
                                }
                                Text(state.reclaiming ? "正在清理…" : "清理内存")
                            }
                        }
                        .buttonStyle(ProminentFillButtonStyle(fill: MeterTone.buttonFillColor(.storage)))
                        .disabled(state.reclaiming || hasOverlay)
                        .help("需管理员授权。清理系统可释放缓存，活跃应用内存需退出对应应用释放")
                    }
                    HStack(spacing: 8) {
                        MemoryMeter(
                            fraction: readings.memory?.fraction,
                            reclaimWaveToken: state.reclaimWaveTrigger,
                            isBusy: state.reclaiming
                        )
                        .frame(height: 12)
                        Text(readings.memory?.percent.map { "已用 \($0)%" } ?? "—")
                            .font(.system(size: 11, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(Color.sereinSecondary)
                            .fixedSize()
                        pressureBadge(readings.pressure)
                    }
                    if readings.memoryHistory.count >= 3 {
                        Divider().opacity(0.55)
                        MemorySparkline(samples: readings.memoryHistory, tint: ink)
                            .frame(height: 24)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .overlay {
                    ShimmerSweepOverlay(trigger: state.reclaimWaveTrigger)
                }
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .glassCard(cornerRadius: 12)
                .overlay {
                    ScanningBorderBeam(active: state.reclaiming, tint: ink, cornerRadius: 12)
                }
                .onChange(of: usedBytes) { state.previousUsedBytes = $0 }
            }
            .padding(.horizontal, Self.inset).padding(.vertical, 12)

            Divider()
            HStack(spacing: 7) {
                Text("可退出的应用").font(.system(size: 12, weight: .semibold))
                Spacer()
                Text("应用内存占用").font(.system(size: 11)).foregroundStyle(Color.sereinSecondary)
                Image(systemName: "info.circle")
                    .font(.system(size: 11))
                    .foregroundStyle(Color.sereinSecondary)
                    .help("汇总应用主进程及其子进程树的实际物理内存占用")
                    .accessibilityLabel("汇总应用主进程及其子进程树的实际物理内存占用")
                Button(action: updateRunning) {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 10.5, weight: .semibold))
                }
                .buttonStyle(SubtlePillButtonStyle(compact: true, iconOnly: true))
                .disabled(hasOverlay)
                .keyboardShortcut("r", modifiers: .command)
                .help("刷新应用列表")
                .accessibilityLabel("刷新应用列表")
            }
            .padding(.horizontal, Self.inset).frame(height: 38)

            if state.running.isEmpty {
                loading("没有可退出的用户应用", spinner: false)
            } else {
                let maxRunningBytes = max(1, state.running.compactMap(\.bytes).max() ?? 1)
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(state.running.enumerated()), id: \.element.id) { index, entry in
                            RunningAppRowView(
                                entry: entry,
                                icon: state.icon(for: entry.app),
                                maxBytes: maxRunningBytes,
                                isTerminating: state.terminatingPIDs.contains(entry.id)
                            ) {
                                withAnimation(MotionFeedback.trayEnter) {
                                    state.quitTarget = entry
                                }
                            }
                            if index < state.running.count - 1 {
                                Divider().padding(.leading, 42)
                            }
                        }
                    }
                    .padding(.horizontal, 10)
                }
                .sereinScrollEdge()
            }
        }
    }

    // MARK: - Review (Junk & Uninstall)

    private var review: some View {
        let dark = colorScheme == .dark
        let filtered = filteredReviewItems
        let sortedCategories = orderedCategories(from: filtered)
        let runningTarget = activeUninstallRunningApp
        let isScanningEmpty = state.workKind == .scanning && state.items.isEmpty
        let displayTotalBytes = isScanningEmpty ? (state.scanProgress?.totalBytes ?? 0) : totalBytes
        let segments = isScanningEmpty
            ? StorageSegment.build(from: state.scanProgress?.categoryBytes ?? [:])
            : StorageSegment.build(from: state.items, selected: state.selected)
        let recommendedIDs = Set(state.items.filter { $0.selectedByDefault && $0.blockedReason == nil }.map(\.id))
        let allExpanded = !sortedCategories.isEmpty && sortedCategories.allSatisfy { state.expanded.contains($0) }

        return VStack(spacing: 0) {
            if !isCompletedEmptyReview {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center, spacing: 9) {
                    VStack(alignment: .leading, spacing: 4) {
                        if isScanningEmpty {
                            HStack(spacing: 6) {
                                PulseStatusDot(color: ink, size: 5, active: true)
                                    .frame(width: 9, height: 9)
                                Text(state.screen == .junk ? "正在检索磁盘" : "正在分析关联文件")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(Color.sereinSecondary)
                                if let count = state.scanProgress?.itemCount, count > 0 {
                                    Text("\(count) 项")
                                        .font(.system(size: 10, weight: .semibold))
                                        .monospacedDigit()
                                        .foregroundStyle(ink)
                                        .padding(.horizontal, 5.5).padding(.vertical, 1)
                                        .background(ink.opacity(0.12), in: Capsule())
                                }
                            }
                        } else {
                            Label(state.screen == .junk ? "扫描发现" : "关联文件",
                                  systemImage: state.screen == .junk ? "internaldrive" : "doc.on.doc")
                                .font(.system(size: 12, weight: .medium)).foregroundStyle(Color.sereinSecondary)
                        }
                        RollingMetricText(
                            text: displayTotalBytes > 0 ? formatBytes(displayTotalBytes) : (isScanningEmpty ? "0 B" : formatBytes(0)),
                            numericValue: Double(displayTotalBytes),
                            countsDown: !isScanningEmpty
                        )
                        .font(.system(size: 25, weight: .semibold, design: .rounded))
                        .lineLimit(1).minimumScaleFactor(0.7)
                    }
                    Spacer()
                    if !isScanningEmpty {
                        Button {
                            if case let .uninstall(app) = state.screen {
                                scanUninstall(app)
                            } else {
                                scanJunk()
                            }
                        } label: {
                            Label("重新扫描", systemImage: "arrow.clockwise")
                        }
                        .buttonStyle(SubtlePillButtonStyle())
                        .disabled(state.working || hasOverlay)
                        .keyboardShortcut("r", modifiers: .command)
                    }
                }

                if !segments.isEmpty {
                    StorageBreakdownBar(segments: segments) { category in
                        guard !state.working else { return }
                        withAnimation(MotionFeedback.snappy) {
                            _ = state.expanded.insert(category)
                        }
                    }
                    .transition(.opacity.combined(with: .scale(scale: 0.98, anchor: .leading)))
                }
            }
            .padding(.horizontal, 13).padding(.vertical, 11)
            .glassCard(cornerRadius: 12)
            .overlay {
                ScanningBorderBeam(active: state.working, tint: ink, cornerRadius: 12)
            }
            .overlay {
                ShimmerSweepOverlay(trigger: state.scanCompleteTrigger)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .padding(.horizontal, Self.inset).padding(.vertical, 10)
            .zIndex(5)

            if state.screen == .junk && state.showJunkSearch {
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(Color.sereinSecondary)
                        .font(.system(size: 12))
                        .accessibilityHidden(true)
                    TextField("", text: $state.junkSearch, prompt: Text("筛选文件名、分类或路径").foregroundColor(Color.sereinSecondary))
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                        .focused($junkSearchFocused)
                        .onExitCommand { toggleJunkSearch() }
                    if !state.junkSearch.isEmpty {
                        Text("匹配 \(filtered.count)/\(state.items.count)")
                            .font(.system(size: 10.5)).monospacedDigit().foregroundStyle(Color.sereinSecondary)
                        Button { state.junkSearch = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(Color.sereinSecondary)
                                .frame(width: 20, height: 20)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("清除筛选")
                    }
                }
                .padding(.horizontal, 9).frame(height: 29)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(junkSearchFocused ? ink.opacity(0.82) : (dark ? Color.white.opacity(0.36) : Color.black.opacity(0.45)),
                                      lineWidth: junkSearchFocused ? 1.2 : 1)
                        .allowsHitTesting(false)
                }
                .animation(MotionFeedback.quick, value: junkSearchFocused)
                .padding(.horizontal, Self.inset)
                .padding(.bottom, 8)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }

            if !state.items.isEmpty && state.workKind == .idle {
                VStack(spacing: 7) {
                    HStack(spacing: 6) {
                        Text("已选 \(state.selected.count)/\(state.items.count) 项")
                            .font(.system(size: 11, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(Color.sereinSecondary)
                        Spacer()
                        if state.screen == .junk && !recommendedIDs.isEmpty {
                            Button {
                                MotionFeedback.haptic(.alignment)
                                withAnimation(MotionFeedback.snappy) {
                                    state.selected = recommendedIDs
                                }
                            } label: {
                                HStack(spacing: 4) {
                                    Circle().fill(MeterTone.toneColor(.normal)).frame(width: 5.5, height: 5.5)
                                    Text("选推荐")
                                }
                            }
                            .buttonStyle(SubtlePillButtonStyle(
                                tint: MeterTone.toneColor(.normal),
                                active: state.selected == recommendedIDs,
                                compact: true
                            ))
                        }
                        let isSearchingJunk = state.screen == .junk && !state.junkSearch.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        if !isSearchingJunk {
                            Button(allExpanded ? "收起全部" : "展开全部") {
                                withAnimation(MotionFeedback.snappy) {
                                    if allExpanded {
                                        state.expanded.removeAll()
                                    } else {
                                        state.expanded.formUnion(sortedCategories)
                                    }
                                }
                            }
                            .buttonStyle(SubtlePillButtonStyle(compact: true))
                        }
                        if !state.selected.isEmpty {
                            Button("清空") {
                                MotionFeedback.haptic(.alignment)
                                withAnimation(MotionFeedback.quick) {
                                    state.selected.removeAll()
                                }
                            }
                            .buttonStyle(SubtlePillButtonStyle(compact: true))
                        }
                    }

                    HStack(spacing: 7) {
                        Image(systemName: activeDirectDelete ? "flame.fill" : "trash")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(activeDirectDelete ? MeterTone.toneColor(.critical) : Color.sereinSecondary)
                            .accessibilityHidden(true)
                        Text(activeDirectDelete ? "直接删除，不经废纸篓" : "移到废纸篓，可撤销恢复")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(activeDirectDelete ? MeterTone.toneColor(.critical) : Color.sereinSecondary)
                        Spacer()
                        Toggle("直接删除", isOn: activeDirectDeleteBinding.animation(MotionFeedback.quick))
                            .toggleStyle(AccentSwitchToggleStyle(onColor: MeterTone.buttonFillColor(.critical), compact: true, showLabel: false))
                            .accessibilityLabel("直接删除")
                            .help("开启后直接删除文件，不移动到废纸篓；关闭后移到废纸篓")
                    }
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(
                        (activeDirectDelete ? MeterTone.toneColor(.critical) : Color.primary)
                            .opacity(dark ? (activeDirectDelete ? 0.12 : 0.05) : (activeDirectDelete ? 0.075 : 0.035)),
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(
                                activeDirectDelete
                                    ? MeterTone.toneColor(.critical).opacity(0.22)
                                    : Color.primary.opacity(0.07),
                                lineWidth: 1
                            )
                    }
                }
                .padding(.horizontal, Self.inset)
                .padding(.bottom, 8)
            }

            Divider()
            }

            if let runningApp = runningTarget {
                let isStopping = isAppTerminating(runningApp)
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(MeterTone.toneColor(.warning))
                        .accessibilityHidden(true)
                    Text(state.uninstallQuitStatus ?? "\(runningApp.name) 正在运行，卸载前需先退出")
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1)
                        .help(state.uninstallQuitStatus ?? "")
                    Spacer()
                    Button {
                        terminateRunningApp(runningApp)
                    } label: {
                        HStack(spacing: 4) {
                            if isStopping {
                                ProgressView().controlSize(.mini)
                                Text("退出中…")
                            } else {
                                Text("退出应用")
                            }
                        }
                    }
                    .buttonStyle(SubtlePillButtonStyle(tint: MeterTone.toneColor(.warning), active: true, compact: true))
                    .disabled(isStopping || state.working)
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(MeterTone.toneColor(.warning).opacity(0.10), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(MeterTone.toneColor(.warning).opacity(0.24), lineWidth: 1)
                }
                .padding(.horizontal, Self.inset).padding(.top, 9)
            }

            if let result = state.moveResult, !(state.items.isEmpty && result.hasSuccess && result.failures.isEmpty) {
                moveResultBanner(result)
                    .padding(.horizontal, Self.inset)
                    .padding(.top, 9)
            }

            ZStack {
                if isScanningEmpty {
                    let radarMode: DiskRadarScannerView.Mode = {
                        if case let .uninstall(app) = state.screen {
                            return .uninstall(icon: state.icon(for: app.url.path), name: app.name)
                        }
                        return .junk
                    }()
                    DiskRadarScannerView(
                        progress: state.scanProgress,
                        tint: ink,
                        mode: radarMode,
                        onCancel: cancelActiveScanAndGoBack
                    )
                    .transition(.opacity)
                } else if state.items.isEmpty, let result = state.moveResult, result.hasSuccess && result.failures.isEmpty {
                    let deletedBytes = result.deleted.reduce(Int64(0)) { $0 + $1.bytes }
                    let movedBytes = result.moved.reduce(Int64(0)) { $0 + $1.bytes }
                    let simBytes = result.deletedSimulators.reduce(Int64(0)) { $0 + $1.bytes }
                    let summaryParts: [String] = {
                        var parts: [String] = []
                        if !result.deleted.isEmpty { parts.append("已直接删除 \(result.deleted.count) 项（\(formatBytes(deletedBytes))）") }
                        if !result.moved.isEmpty { parts.append("已移到废纸篓 \(result.moved.count) 项（\(formatBytes(movedBytes))）") }
                        if !result.deletedSimulators.isEmpty { parts.append("已删除 \(result.deletedSimulators.count) 台模拟器（\(formatBytes(simBytes))）") }
                        if !result.archived.isEmpty { parts.append("已归档 \(result.archived.count) 项系统残留") }
                        return parts
                    }()
                    VStack(spacing: 11) {
                        AnimatedCheckmarkBadge(tint: MeterTone.toneColor(.normal), size: 38)
                        VStack(spacing: 3) {
                            Text(isUninstallScreen ? "卸载完成" : "全部清理完成")
                                .font(.system(size: 13.5, weight: .semibold))
                            Text(summaryParts.isEmpty ? "列表中的可清理项已处理完毕" : summaryParts.joined(separator: " · "))
                                .font(.system(size: 11.5))
                                .foregroundStyle(Color.sereinSecondary)
                                .multilineTextAlignment(.center)
                            if !state.inaccessible.isEmpty {
                                Button("\(state.inaccessible.count) 处受保护路径未检查") {
                                    withAnimation(MotionFeedback.trayEnter) {
                                        state.showPermissions = true
                                    }
                                }
                                .buttonStyle(.link)
                                .foregroundStyle(MeterTone.toneColor(.warning))
                                .font(.caption2)
                                .padding(.top, 2)
                            }
                        }
                        HStack(spacing: 8) {
                            if !result.moved.isEmpty {
                                Button("打开废纸篓") {
                                    let trash = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash")
                                    NSWorkspace.shared.open(trash)
                                }
                                .buttonStyle(SubtlePillButtonStyle())
                            }
                            if let location = result.recoveryLocation {
                                Button("恢复目录") {
                                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: location)])
                                }
                                .buttonStyle(SubtlePillButtonStyle())
                            }
                            if isUninstallScreen {
                                Button("返回应用列表") {
                                    state.moveResult = nil
                                    showApplications(direction: -1)
                                }
                                .buttonStyle(SubtlePillButtonStyle())
                            } else {
                                Button("重新扫描") {
                                    state.moveResult = nil
                                    scanJunk()
                                }
                                .buttonStyle(SubtlePillButtonStyle())
                            }
                            Button("返回总览") {
                                state.moveResult = nil
                                show(.overview, direction: -1)
                            }
                            .buttonStyle(SubtlePillButtonStyle())
                        }
                    }
                    .padding(.horizontal, 16)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if state.items.isEmpty {
                    VStack(spacing: 9) {
                        Text(state.inaccessible.isEmpty ? "没有可移除的项目" : "没有可移除的项目（部分路径未能读取）")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Color.sereinSecondary)
                        if !state.inaccessible.isEmpty {
                            Button("查看未检查路径") {
                                withAnimation(MotionFeedback.trayEnter) {
                                    state.showPermissions = true
                                }
                            }
                            .buttonStyle(SubtlePillButtonStyle(compact: true))
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if filtered.isEmpty {
                    VStack(spacing: 9) {
                        Text("没有匹配的清理项目")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Color.sereinSecondary)
                        Button("清除筛选") { state.junkSearch = "" }
                            .buttonStyle(SubtlePillButtonStyle(compact: true))
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    let groupedMap = Dictionary(grouping: filtered, by: \.category)
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(Array(sortedCategories.enumerated()), id: \.element) { index, category in
                                if let group = groupedMap[category] {
                                    categoryView(category, group, segments: segments, dark: dark, isLast: index == sortedCategories.count - 1)
                                        .staggeredAppear(index: index, token: state.scanCompleteTrigger)
                                }
                            }
                        }
                        .padding(.horizontal, 10).padding(.vertical, 6)
                    }
                    .sereinScrollEdge()
                    .disabled(state.working)
                }

                PoofBurstOverlay(trigger: state.poofTrigger, tint: ink, originYFraction: 0.88)
                DisintegrationOverlay(trigger: state.disintegrateTrigger, tint: MeterTone.toneColor(.critical))
            }
        }
    }

    private func moveResultBanner(_ result: MoveResult) -> some View {
        let dark = colorScheme == .dark
        let movedBytes = result.moved.reduce(Int64(0)) { $0 + $1.bytes }
        let deletedBytes = result.deleted.reduce(Int64(0)) { $0 + $1.bytes }
        let simBytes = result.deletedSimulators.reduce(Int64(0)) { $0 + $1.bytes }
        let archivedCount = result.archived.count
        let hasSuccess = result.hasSuccess
        let hasFailures = !result.failures.isEmpty
        let bannerTone: MeterTone = hasFailures ? .warning : .normal
        let bannerColor = MeterTone.toneColor(bannerTone)
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)

        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 9) {
                if hasFailures {
                    ZStack {
                        Circle().fill(bannerColor.opacity(0.16)).frame(width: 24, height: 24)
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(bannerColor)
                    }
                    .padding(.top, 1)
                    .accessibilityHidden(true)
                } else {
                    AnimatedCheckmarkBadge(tint: bannerColor, size: 24)
                        .padding(.top, 1)
                }
                VStack(alignment: .leading, spacing: 3) {
                    if hasSuccess && hasFailures {
                        Text("部分操作已完成")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(bannerColor)
                    }
                    if !result.deleted.isEmpty {
                        Text("已直接删除 \(result.deleted.count) 项（\(formatBytes(deletedBytes))）")
                            .font(.system(size: hasSuccess && hasFailures ? 11 : 12, weight: hasSuccess && hasFailures ? .regular : .semibold))
                            .foregroundStyle(hasSuccess && hasFailures ? Color.primary : bannerColor)
                    }
                    if !result.moved.isEmpty {
                        Text("已移到废纸篓 \(result.moved.count) 项（\(formatBytes(movedBytes))）")
                            .font(.system(size: hasSuccess && hasFailures ? 11 : 12, weight: hasSuccess && hasFailures ? .regular : .semibold))
                            .foregroundStyle(hasSuccess && hasFailures ? Color.primary : bannerColor)
                    }
                    if result.deleted.isEmpty && result.moved.isEmpty && (!result.deletedSimulators.isEmpty || archivedCount > 0) && !hasFailures {
                        Text("已完成所选处理")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(bannerColor)
                    } else if !hasSuccess && hasFailures {
                        Text("未能完成所选操作")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(bannerColor)
                    }
                    if !result.deletedSimulators.isEmpty {
                        Text("已删除 \(result.deletedSimulators.count) 台模拟器（\(formatBytes(simBytes))）")
                            .font(.system(size: 11))
                    }
                    if let location = result.recoveryLocation {
                        Text("已归档 \(archivedCount) 项系统残留到 \(location)")
                            .font(.system(size: 11))
                            .textSelection(.enabled)
                    }
                    ForEach(result.failures.indices, id: \.self) { index in
                        Text(result.failures[index])
                            .font(.caption)
                            .foregroundStyle(MeterTone.toneColor(.warning))
                    }
                }
                Spacer()
                Button {
                    withAnimation(MotionFeedback.quick) { state.moveResult = nil }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color.sereinSecondary)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("关闭提示")
                .accessibilityLabel("关闭结果提示")
            }

            if !result.moved.isEmpty || result.recoveryLocation != nil {
                HStack(spacing: 7) {
                    if !result.moved.isEmpty {
                        Button("打开废纸篓") {
                            let trash = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash")
                            NSWorkspace.shared.open(trash)
                        }
                        .buttonStyle(SubtlePillButtonStyle(compact: true))
                    }
                    if let location = result.recoveryLocation {
                        Button("在访达中显示恢复目录") {
                            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: location)])
                        }
                        .buttonStyle(SubtlePillButtonStyle(compact: true))
                    }
                }
                .padding(.leading, 33)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background {
            ZStack {
                shape.fill(bannerColor.opacity(dark ? 0.12 : 0.08))
                if hasSuccess {
                    ShimmerSweepOverlay(trigger: state.bannerShimmerTrigger)
                        .clipShape(shape)
                }
            }
        }
        .overlay {
            shape.strokeBorder(bannerColor.opacity(0.24), lineWidth: 1)
                .allowsHitTesting(false)
        }
        .transition(.opacity.combined(with: .move(edge: .top)))
    }

    private func categoryView(_ category: String, _ group: [FileCandidate], segments: [StorageSegment], dark: Bool, isLast: Bool) -> some View {
        let available = group.filter { $0.blockedReason == nil }
        let selectedInGroup = available.filter { state.selected.contains($0.id) }
        let checkState: CheckState = available.isEmpty || selectedInGroup.isEmpty
            ? .off
            : selectedInGroup.count == available.count ? .on : .mixed
        let expanded = state.expanded.contains(category) || !state.junkSearch.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let groupTotal = group.reduce(Int64(0)) { $0 + $1.bytes }
        let selectedBytesInGroup = selectedInGroup.reduce(Int64(0)) { $0 + $1.bytes }
        let hasSimulator = group.contains { $0.simulatorID != nil }
        let isRecommended = state.screen == .junk && !available.isEmpty && available.allSatisfy(\.selectedByDefault)
        let segColor = CategoryVisual.color(for: category, in: segments, dark: dark)
        let badgeColor = hasSimulator ? MeterTone.toneColor(.critical) : (segColor ?? Color.sereinSecondary)
        let allAdmin = !available.isEmpty && available.allSatisfy(\.requiresAdministrator)
        let groupTone: MeterTone = hasSimulator ? .critical : (allAdmin ? .warning : (activeDirectDelete ? .critical : (isRecommended ? .normal : .storage)))
        let checkboxTint = MeterTone.toneColor(groupTone)
        let checkboxFill = MeterTone.buttonFillColor(groupTone)
        let maxGroupBytes = max(1, group.map(\.bytes).max() ?? 1)

        return VStack(spacing: 3) {
            CategoryHeaderView(
                category: category,
                icon: CategoryVisual.icon(for: category),
                badgeColor: badgeColor,
                checkState: checkState,
                tint: checkboxTint,
                fillColor: checkboxFill,
                canToggle: !available.isEmpty && !state.working,
                isRecommended: isRecommended,
                expanded: expanded,
                selectedCount: selectedInGroup.count,
                totalCount: group.count,
                selectedBytes: selectedBytesInGroup,
                totalBytes: groupTotal,
                onToggleSelect: {
                    guard !state.working else { return }
                    MotionFeedback.haptic(.alignment)
                    if checkState == .on {
                        state.selected.subtract(group.map(\.id))
                    } else {
                        state.selected.formUnion(available.map(\.id))
                    }
                },
                onToggleExpand: {
                    withAnimation(MotionFeedback.snappy) {
                        if !state.expanded.insert(category).inserted {
                            state.expanded.remove(category)
                        }
                    }
                }
            )
            if expanded {
                VStack(spacing: 3) {
                    ForEach(group) { item in
                        let rowTone: MeterTone = item.simulatorID != nil
                            ? .critical
                            : (item.requiresAdministrator
                                ? .warning
                                : (activeDirectDelete ? .critical : (isRecommended ? .normal : .storage)))
                        let rowTint = MeterTone.toneColor(rowTone)
                        let rowFill = MeterTone.buttonFillColor(rowTone)
                        let rowIconColor: Color = item.simulatorID != nil
                            ? MeterTone.toneColor(.critical)
                            : (item.requiresAdministrator ? MeterTone.toneColor(.warning) : badgeColor)
                        CandidateRowView(
                            item: item,
                            maxCategoryBytes: maxGroupBytes,
                            isSelected: state.selected.contains(item.id),
                            isExiting: state.exitingIDs.contains(item.id),
                            isDisabled: state.working,
                            tint: rowTint,
                            fillColor: rowFill,
                            iconColor: rowIconColor
                        ) {
                            guard !state.working, item.blockedReason == nil else { return }
                            MotionFeedback.haptic(.alignment)
                            if state.selected.contains(item.id) {
                                state.selected.remove(item.id)
                            } else {
                                state.selected.insert(item.id)
                            }
                        }
                    }
                }
            }
            if !isLast {
                Divider().padding(.leading, 36).padding(.vertical, 2)
            }
        }
    }

    // MARK: - Footer

    private var footer: some View {
        let selectedItems = state.items.filter { state.selected.contains($0.id) }
        let simCount = selectedSimulatorCount
        let sysCount = selectedItems.filter(\.requiresAdministrator).count
        let regularCount = max(0, state.selected.count - simCount - sysCount)
        let hasSimulators = simCount > 0
        let hasSystemFile = sysCount > 0
        let hasRegular = regularCount > 0
        let directDelete = activeDirectDelete && hasRegular
        let isPermanent = directDelete || hasSimulators
        let uninstallMissingApp = isUninstallMissingMainApp
        let uninstallRunning = activeUninstallRunningApp != nil
        let selectedValue = selectedBytes
        let selectedCountsDown = selectedValue < state.previousSelectedBytes
        let footerPrefix: String = {
            if state.selected.isEmpty { return activeDirectDelete ? "直接删除 ·" : "移到废纸篓 ·" }
            if hasSimulators && !directDelete && hasRegular { return "含永久删除 ·" }
            if isPermanent && hasSystemFile { return "含永久删除 ·" }
            if isPermanent { return "将永久删除 ·" }
            if hasSystemFile && hasRegular { return "含授权归档 ·" }
            if hasSystemFile { return "需授权归档 ·" }
            return "将移到废纸篓 ·"
        }()
        let footerButtonTitle: String = {
            if directDelete && hasSimulators && !hasSystemFile { return "永久删除全部" }
            if directDelete && hasSystemFile { return "确认删除" }
            if directDelete { return "永久删除" }
            if hasSimulators && !hasRegular && !hasSystemFile { return "永久删除模拟器" }
            if hasSimulators { return "确认删除" }
            if hasSystemFile { return "授权并清理" }
            return activeDirectDelete && state.selected.isEmpty ? "永久删除" : "移到废纸篓"
        }()
        let footerNote: String = {
            if state.selected.isEmpty {
                return activeDirectDelete ? "直接删除模式，不经废纸篓" : "废纸篓模式，可撤销恢复"
            }
            if directDelete && hasSimulators && hasSystemFile {
                return state.inaccessible.isEmpty
                    ? "已选 \(state.selected.count) 项 · 直接删除/模拟器/归档"
                    : "直接删除/模拟器/归档"
            }
            if directDelete && hasSimulators {
                return "已选 \(state.selected.count) 项 · 含直接删除及模拟器"
            }
            if directDelete && hasSystemFile {
                return "已选 \(state.selected.count) 项 · 含直接删除及授权归档项"
            }
            if directDelete {
                return "已选 \(state.selected.count) 项 · 直接删除，不经废纸篓"
            }
            if hasSimulators && !hasRegular && !hasSystemFile {
                return "已选 \(state.selected.count) 项 · 永久删除不可恢复"
            }
            if hasSystemFile && !hasRegular && !hasSimulators {
                return "已选 \(state.selected.count) 项 · 需管理员授权归档"
            }
            if hasSimulators && hasSystemFile {
                return "已选 \(state.selected.count) 项 · 含永久删除及归档项"
            }
            if hasSimulators {
                return "已选 \(state.selected.count) 项 · 含永久删除项"
            }
            if hasSystemFile {
                return "已选 \(state.selected.count) 项 · 含授权归档项"
            }
            return "已选 \(state.selected.count) 项 · 废纸篓清空后释放"
        }()

        return HStack(spacing: 8) {
            switch state.screen {
            case .overview:
                Spacer()
            case .memory:
                Text(state.memoryStatus ?? "清理内存需管理员授权；退出应用时可提示保存。")
                    .font(.caption)
                    .foregroundStyle(state.memoryStatus != nil && state.memoryStatusTone != .unknown
                                     ? MeterTone.toneColor(state.memoryStatusTone)
                                     : Color.sereinSecondary)
                    .lineLimit(2)
                    .help(state.memoryStatus ?? "")
                Spacer()
            case .applications:
                VStack(alignment: .leading, spacing: 2.5) {
                    Text(state.appListError ?? (state.search.isEmpty
                        ? "\(state.apps.count) 个应用" : "匹配 \(matchingApps.count) 个应用"))
                        .font(.caption)
                        .foregroundStyle(state.appListError != nil ? MeterTone.toneColor(.warning) : Color.sereinSecondary)
                        .lineLimit(state.appInaccessible.isEmpty ? 2 : 1)
                    if !state.appInaccessible.isEmpty {
                        Button("\(state.appInaccessible.count) 处未检查") {
                            withAnimation(MotionFeedback.trayEnter) {
                                state.showPermissions = true
                            }
                        }
                        .buttonStyle(.link)
                        .foregroundStyle(MeterTone.toneColor(.warning))
                        .font(.caption2)
                        .fixedSize()
                    }
                }
                Spacer()
            case .menuBar:
                menuBarFooterContent
            case .junk, .uninstall:
                if state.workKind == .scanning && state.items.isEmpty {
                    VStack(alignment: .leading, spacing: 2.5) {
                        Text("完成后将自动勾选安全推荐项")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(Color.sereinSecondary)
                            .lineLimit(1)
                        Text("可随时点击取消中断扫描")
                            .font(.caption2)
                            .foregroundStyle(Color.sereinSecondary)
                            .lineLimit(1)
                    }
                } else if state.items.isEmpty {
                    VStack(alignment: .leading, spacing: 2.5) {
                        Text(state.moveResult?.hasSuccess == true ? "已处理完成" : "暂无可移除项")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(Color.sereinSecondary)
                        if !state.inaccessible.isEmpty {
                            Button("\(state.inaccessible.count) 处未检查") {
                                withAnimation(MotionFeedback.trayEnter) {
                                    state.showPermissions = true
                                }
                            }
                            .buttonStyle(.link)
                            .foregroundStyle(MeterTone.toneColor(.warning))
                            .font(.caption2)
                        }
                    }
                } else {
                    VStack(alignment: .leading, spacing: 2.5) {
                        HStack(spacing: 4) {
                            Text(footerPrefix)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(Color.sereinSecondary)
                                .lineLimit(1)
                            RollingMetricText(
                                text: formatBytes(selectedValue),
                                numericValue: Double(selectedValue),
                                countsDown: selectedCountsDown
                            )
                            .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                            .lineLimit(1)
                        }
                        HStack(spacing: 4) {
                            if uninstallMissingApp {
                                Text("需先勾选主程序")
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(MeterTone.toneColor(.warning))
                                if case let .uninstall(app) = state.screen {
                                    Button("勾选主程序") {
                                        MotionFeedback.haptic(.alignment)
                                        state.selected.insert(app.id)
                                    }
                                    .buttonStyle(.link)
                                    .foregroundStyle(ink)
                                    .font(.caption2)
                                }
                            } else {
                                Text(footerNote)
                                    .font(.caption2)
                                    .monospacedDigit()
                                    .foregroundStyle(Color.sereinSecondary)
                                    .lineLimit(1)
                                if !state.inaccessible.isEmpty {
                                    Text("·")
                                        .font(.caption2)
                                        .foregroundStyle(Color.sereinSecondary)
                                    Button("\(state.inaccessible.count) 处未检查") {
                                        withAnimation(MotionFeedback.trayEnter) {
                                            state.showPermissions = true
                                        }
                                    }
                                    .buttonStyle(.link)
                                    .foregroundStyle(MeterTone.toneColor(.warning))
                                    .font(.caption2)
                                    .fixedSize()
                                }
                            }
                        }
                    }
                }
                Spacer()
                if !state.items.isEmpty {
                    Button {
                        withAnimation(MotionFeedback.trayEnter) {
                            state.confirmMove = true
                        }
                    } label: {
                        HStack(spacing: 5) {
                            if state.workKind == .moving {
                                ProgressView().controlSize(.mini).colorScheme(.dark)
                                Text("正在清理…")
                            } else {
                                Image(systemName: (isPermanent || (activeDirectDelete && state.selected.isEmpty)) ? "flame.fill" : hasSystemFile ? "lock.shield" : "trash")
                                    .font(.system(size: 11, weight: .semibold))
                                Text(footerButtonTitle)
                            }
                        }
                    }
                    .buttonStyle(ProminentFillButtonStyle(fill: MeterTone.buttonFillColor((isPermanent || (activeDirectDelete && state.selected.isEmpty)) ? .critical : (hasSystemFile ? .warning : .storage))))
                    .disabled(state.selected.isEmpty || state.working || hasOverlay || uninstallMissingApp || uninstallRunning)
                }
            }
        }
        .padding(.horizontal, Self.inset)
        .padding(.vertical, 8)
        .frame(minHeight: 56)
        .background {
            if !hasOverlay {
                Color.clear.matchedGeometryEffect(id: "traySurface", in: trayNamespace)
            }
        }
    }

    // MARK: - Computed Helpers

    private var filteredReviewItems: [FileCandidate] {
        guard state.screen == .junk else { return state.items }
        let q = state.junkSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return state.items }
        return state.items.filter {
            $0.displayName.localizedCaseInsensitiveContains(q)
                || $0.category.localizedCaseInsensitiveContains(q)
                || $0.url.path.localizedCaseInsensitiveContains(q)
        }
    }

    private func orderedCategories(from items: [FileCandidate]) -> [String] {
        let grouped = Dictionary(grouping: items, by: \.category)
        let isUninstall: Bool
        if case .uninstall = state.screen { isUninstall = true } else { isUninstall = false }
        return grouped.keys.sorted { lhs, rhs in
            if isUninstall {
                if lhs == "应用程序" && rhs != "应用程序" { return true }
                if rhs == "应用程序" && lhs != "应用程序" { return false }
            }
            let lBytes = (grouped[lhs] ?? []).reduce(Int64(0)) { $0 + $1.bytes }
            let rBytes = (grouped[rhs] ?? []).reduce(Int64(0)) { $0 + $1.bytes }
            if lBytes != rBytes { return lBytes > rBytes }
            return lhs.localizedStandardCompare(rhs) == .orderedAscending
        }
    }

    private var activeUninstallRunningApp: InstalledApp? {
        guard case let .uninstall(app) = state.screen, isAppRunning(app) else { return nil }
        return app
    }

    private var isCompletedEmptyReview: Bool {
        switch state.screen {
        case .uninstall, .junk:
            guard state.items.isEmpty, let result = state.moveResult else { return false }
            return result.hasSuccess && result.failures.isEmpty
        default:
            return false
        }
    }

    private func isAppRunning(_ app: InstalledApp) -> Bool {
        let path = FileTools.normalizedMatchPath(app.url.standardizedFileURL.path)
        return state.runningBundlePaths.contains(path) || state.runningBundleIDsWithoutPath.contains(app.identifier)
    }

    private func isAppTerminating(_ app: InstalledApp) -> Bool {
        matchingRunningApps(for: app).contains { state.terminatingPIDs.contains($0.processIdentifier) }
    }

    private func matchingRunningApps(for app: InstalledApp) -> [NSRunningApplication] {
        let path = FileTools.normalizedMatchPath(app.url.standardizedFileURL.path)
        return NSWorkspace.shared.runningApplications.filter { running in
            guard !running.isTerminated, running.processIdentifier > 0 else { return false }
            if let bundlePath = running.bundleURL?.standardizedFileURL.path {
                return FileTools.normalizedMatchPath(bundlePath) == path
            }
            return running.bundleIdentifier == app.identifier
        }
    }

    private var isUninstallMissingMainApp: Bool {
        guard case let .uninstall(app) = state.screen else { return false }
        return state.items.contains(where: { $0.id == app.id }) && !state.selected.contains(app.id)
    }

    private var totalBytes: Int64 { state.items.reduce(0) { $0 + $1.bytes } }
    private var selectedBytes: Int64 { state.items.filter { state.selected.contains($0.id) }.reduce(0) { $0 + $1.bytes } }
    private var selectedSimulatorCount: Int { state.items.filter { $0.simulatorID != nil && state.selected.contains($0.id) }.count }

    private var matchingApps: [InstalledApp] {
        let search = state.search.trimmingCharacters(in: .whitespacesAndNewlines)
        let filtered = search.isEmpty ? state.apps : state.apps.filter {
            $0.name.localizedCaseInsensitiveContains(search) || $0.identifier.localizedCaseInsensitiveContains(search)
        }
        return filtered.sorted { lhs, rhs in
            switch state.appSort {
            case .sizeDesc:
                let lSize = state.appSizes[lhs.id]
                let rSize = state.appSizes[rhs.id]
                switch (lSize, rSize) {
                case let (l?, r?) where l != r: return l > r
                case (_?, nil): return true
                case (nil, _?): return false
                default: return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
                }
            case .sizeAsc:
                let lSize = state.appSizes[lhs.id]
                let rSize = state.appSizes[rhs.id]
                switch (lSize, rSize) {
                case let (l?, r?) where l != r: return l < r
                case (_?, nil): return true
                case (nil, _?): return false
                default: return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
                }
            case .nameAsc:
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
        }
    }

    // MARK: - Actions & Navigation

    private func consumePendingRoute() {
        guard let route = coordinator.pendingRoute else { return }
        handleRoute(route)
    }

    private func handleRoute(_ route: PanelRoute) {
        coordinator.pendingRoute = nil
        guard state.workKind != .moving && !state.reclaiming else { return }
        dismissOverlay()
        switch route {
        case .overview:
            cancelActiveScan()
            state.moveResult = nil
            show(.overview)
        case .memory:
            cancelActiveScan()
            show(.memory)
            updateRunning()
        case .applications:
            cancelActiveScan()
            showApplications()
        case .junk:
            scanJunk()
        case .menuBar:
            openMenuBarHider()
        }
    }

    private func show(_ screen: Screen, direction: Int = 1) {
        state.navDirection = direction
        withAnimation(MotionFeedback.snappy) {
            state.screen = screen
        }
    }

    private func toggleJunkSearch() {
        guard !hasOverlay else { return }
        if !state.showJunkSearch && (state.workKind == .scanning || state.items.isEmpty) { return }
        withAnimation(MotionFeedback.quick) {
            state.showJunkSearch.toggle()
            if !state.showJunkSearch {
                state.junkSearch = ""
                junkSearchFocused = false
            }
        }
        if state.showJunkSearch {
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(50))
                junkSearchFocused = true
            }
        }
    }

    private func loading(_ title: String, spinner: Bool = true) -> some View {
        VStack(spacing: 8) {
            if spinner { ProgressView().controlSize(.small) }
            Text(title).font(.system(size: 12, weight: .medium)).foregroundStyle(Color.sereinSecondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func goBack() {
        guard state.workKind != .moving && !state.reclaiming && !hasOverlay else { return }
        cancelActiveScan()
        state.moveResult = nil
        state.uninstallQuitStatus = nil
        if case .uninstall = state.screen {
            showApplications(direction: -1)
        } else {
            show(.overview, direction: -1)
        }
    }

    private func cancelActiveScan() {
        state.scanCancelFlag?.cancel()
        state.scanCancelFlag = nil
        state.scanTask?.cancel()
        state.scanTask = nil
        state.appSizingCancelFlag?.cancel()
        state.appSizingCancelFlag = nil
        state.appSizingTask?.cancel()
        state.appSizingTask = nil
        state.appSizing = false
        state.menuBarScanTask?.cancel()
        state.menuBarScanTask = nil
        state.menuBarLoading = false
        state.scanToken = UUID()
        state.scanProgress = nil
        if state.workKind == .scanning {
            state.workKind = .idle
        }
    }

    private func cancelActiveScanAndGoBack() {
        cancelActiveScan()
        if case .uninstall = state.screen {
            showApplications(direction: -1)
        } else {
            show(.overview, direction: -1)
        }
    }

    private func reclaim() {
        guard !state.reclaiming && !hasOverlay else { return }
        state.reclaiming = true
        state.memoryStatusTone = .unknown
        state.memoryStatus = "等待系统授权或清理完成…"
        coordinator.beginModalInteraction()
        Task {
            let outcome = await Task.detached(priority: .utility) { SystemMetrics.reclaim() }.value
            coordinator.endModalInteraction(reopenIfClosed: true)
            state.memoryStatus = outcome.message
            state.memoryStatusTone = outcome.succeeded ? .normal : (outcome.cancelled ? .unknown : .warning)
            state.reclaiming = false
            monitor.refreshDisk()
            monitor.refreshMemory()
            if outcome.succeeded {
                state.reclaimWaveTrigger += 1
                MotionFeedback.haptic(.levelChange)
            }
        }
    }

    private func showApplications(direction: Int = 1, forceRefreshSizes: Bool = false) {
        guard state.workKind != .moving && !state.reclaiming && !hasOverlay else { return }
        cancelActiveScan()
        state.uninstallQuitStatus = nil
        show(.applications, direction: direction)
        state.search = ""
        state.appListError = nil
        state.appInaccessible = []
        if forceRefreshSizes {
            state.appSizes.removeAll()
            coordinator.cachedAppSizes.removeAll()
        } else if state.appSizes.isEmpty && !coordinator.cachedAppSizes.isEmpty {
            state.appSizes = coordinator.cachedAppSizes
        }
        state.workKind = .scanning
        let token = UUID()
        state.scanToken = token
        let tools = tools
        let runningURLs = NSWorkspace.shared.runningApplications.compactMap(\.bundleURL)
        syncRunningBundleIDs()
        let panelState = self.state
        let coordinator = self.coordinator
        state.scanTask = Task {
            let (loaded, inaccessible) = await Task.detached(priority: .userInitiated) {
                let installedResult = tools.installedApps()
                var installed = installedResult.values
                for url in runningURLs {
                    if let app = tools.application(at: url), !installed.contains(where: { $0.id == app.id }) {
                        installed.append(app)
                    }
                }
                return (
                    installed.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending },
                    installedResult.inaccessible
                )
            }.value
            guard !Task.isCancelled, state.scanToken == token else { return }
            state.apps = loaded
            state.appInaccessible = inaccessible
            state.workKind = .idle

            let missing = loaded.filter { state.appSizes[$0.id] == nil }
            let cachedCount = loaded.count - missing.count
            state.appSizedCount = cachedCount
            guard !missing.isEmpty else {
                state.appSizing = false
                return
            }

            state.appSizing = true
            let sizingCancel = ScanCancellation()
            state.appSizingCancelFlag = sizingCancel
            state.appSizingTask = Task {
                await Task.detached(priority: .userInitiated) {
                    var pending: [String: Int64] = [:]
                    var checkedSinceFlush = 0
                    var totalChecked = cachedCount
                    var lastFlush = ProcessInfo.processInfo.systemUptime
                    await withTaskGroup(of: (String, Int64?).self) { group in
                        var iterator = missing.makeIterator()
                        for _ in 0..<min(2, missing.count) {
                            if let app = iterator.next() {
                                group.addTask {
                                    (app.id, tools.bundleSize(at: app.url, shouldCancel: { sizingCancel.isCancelled }))
                                }
                            }
                        }
                        for await (id, bytes) in group {
                            if sizingCancel.isCancelled { break }
                            if let bytes { pending[id] = bytes }
                            checkedSinceFlush += 1
                            let now = ProcessInfo.processInfo.systemUptime
                            if now - lastFlush >= 0.35 && (!pending.isEmpty || checkedSinceFlush >= 8) {
                                let batch = pending
                                totalChecked = min(loaded.count, totalChecked + checkedSinceFlush)
                                let nextCount = totalChecked
                                pending.removeAll(keepingCapacity: true)
                                checkedSinceFlush = 0
                                lastFlush = now
                                await MainActor.run {
                                    guard !sizingCancel.isCancelled, panelState.scanToken == token else { return }
                                    for (key, value) in batch {
                                        panelState.appSizes[key] = value
                                        coordinator.cachedAppSizes[key] = value
                                    }
                                    panelState.appSizedCount = nextCount
                                }
                            }
                            if !sizingCancel.isCancelled, let nextApp = iterator.next() {
                                group.addTask {
                                    (nextApp.id, tools.bundleSize(at: nextApp.url, shouldCancel: { sizingCancel.isCancelled }))
                                }
                            }
                        }
                    }
                    let finalBatch = pending
                    let finalCount = min(loaded.count, totalChecked + checkedSinceFlush)
                    await MainActor.run {
                        guard !sizingCancel.isCancelled, panelState.scanToken == token else { return }
                        withAnimation(MotionFeedback.snappy) {
                            for (key, value) in finalBatch {
                                panelState.appSizes[key] = value
                                coordinator.cachedAppSizes[key] = value
                            }
                            panelState.appSizedCount = finalCount
                            panelState.appSizing = false
                        }
                    }
                }.value
            }
        }
    }

    private func pickApplication() {
        coordinator.beginModalInteraction()
        let picker = NSOpenPanel()
        picker.allowedContentTypes = [.applicationBundle]
        picker.treatsFilePackagesAsDirectories = false
        picker.canChooseFiles = true
        picker.canChooseDirectories = false
        picker.message = "选择要卸载的应用程序"
        NSApplication.shared.activate(ignoringOtherApps: true)
        let response = picker.runModal()
        coordinator.endModalInteraction(reopenIfClosed: true)
        guard response == .OK, let url = picker.url else { return }
        guard let app = tools.application(at: url) else {
            state.appListError = "这个路径无法作为可卸载的应用处理。"
            return
        }
        state.appListError = nil
        state.appInaccessible = []
        scanUninstall(app)
    }

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        guard !state.working, !hasOverlay,
              state.screen == .overview || state.screen == .applications,
              providers.contains(where: { $0.canLoadObject(ofClass: NSURL.self) }) else {
            return false
        }
        let tools = self.tools
        _ = providers.first(where: { $0.canLoadObject(ofClass: NSURL.self) })?.loadObject(ofClass: NSURL.self) { object, _ in
            let url = (object as? NSURL) as URL?
            Task { @MainActor in
                guard let url, let app = tools.application(at: url) else {
                    showInvalidDropMessage()
                    return
                }
                state.dropSuccessTrigger += 1
                MotionFeedback.haptic(.alignment)
                scanUninstall(app)
            }
        }
        return true
    }

    private func showInvalidDropMessage() {
        if state.screen == .applications {
            state.appListError = "该文件不是可卸载的应用程序。"
        } else {
            state.toastTask?.cancel()
            withAnimation(MotionFeedback.quick) {
                state.overviewToast = "该文件不是可卸载的应用程序。"
            }
            state.toastTask = Task { @MainActor in
                do { try await Task.sleep(for: .seconds(3)) }
                catch { return }
                withAnimation(MotionFeedback.quick) {
                    state.overviewToast = nil
                }
            }
        }
    }

    private func syncRunningBundleIDs() {
        var paths = Set<String>()
        var idsWithoutPath = Set<String>()
        for app in NSWorkspace.shared.runningApplications where !app.isTerminated && app.processIdentifier > 0 {
            if let path = app.bundleURL?.standardizedFileURL.path {
                paths.insert(FileTools.normalizedMatchPath(path))
            } else if let id = app.bundleIdentifier {
                idsWithoutPath.insert(id)
            }
        }
        state.runningBundlePaths = paths
        state.runningBundleIDsWithoutPath = idsWithoutPath
    }

    private func updateRunning() {
        guard !hasOverlay else { return }
        syncRunningBundleIDs()
        let token = UUID()
        state.runningRefreshToken = token
        let currentPID = getpid()
        let candidates = NSWorkspace.shared.runningApplications.compactMap { app -> (app: NSRunningApplication, name: String, pid: pid_t, bundleURL: URL?)? in
            guard SystemMetrics.isQuittableUserApp(
                pid: app.processIdentifier,
                currentPID: currentPID,
                isTerminated: app.isTerminated,
                isProhibited: app.activationPolicy == .prohibited,
                bundleURL: app.bundleURL
            ), let name = app.localizedName else { return nil }
            return (app, name, app.processIdentifier, app.bundleURL)
        }
        let roots = candidates.map { (pid: $0.pid, bundleURL: $0.bundleURL) }
        Task {
            let footprints = await Task.detached(priority: .userInitiated) {
                SystemMetrics.appFootprints(for: roots)
            }.value
            guard state.runningRefreshToken == token, state.screen == .memory, !hasOverlay else { return }
            state.running = candidates.compactMap { entry in
                guard !entry.app.isTerminated else { return nil }
                return RunningEntry(app: entry.app, name: entry.name, bytes: footprints[entry.pid])
            }.sorted {
                if $0.bytes != $1.bytes { return ($0.bytes ?? -1) > ($1.bytes ?? -1) }
                return $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
        }
    }

    private func handleAppTerminated(_ notification: Notification) {
        syncRunningBundleIDs()
        if let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication {
            if state.quitTarget?.id == app.processIdentifier {
                dismissOverlay()
            }
            if state.terminatingPIDs.contains(app.processIdentifier) {
                state.terminatingPIDs.remove(app.processIdentifier)
                let fromMemory = state.memoryQuitPIDs.remove(app.processIdentifier) != nil
                if fromMemory {
                    state.memoryStatusTone = .normal
                    state.memoryStatus = "\(app.localizedName ?? "应用") 已退出。"
                }
                if state.screen == .memory {
                    updateRunning()
                } else if case let .uninstall(target) = state.screen, !isAppRunning(target) {
                    state.uninstallQuitStatus = nil
                }
                return
            }
        }
        if case let .uninstall(target) = state.screen, !isAppRunning(target) {
            state.uninstallQuitStatus = nil
        }
        if state.screen == .memory {
            updateRunning()
        }
    }

    private func quitSelectedApp() {
        guard let target = state.quitTarget else { return }
        dismissOverlay()
        if target.app.terminate() {
            state.terminatingPIDs.insert(target.id)
            state.memoryQuitPIDs.insert(target.id)
            state.memoryStatusTone = .unknown
            state.memoryStatus = "已请求退出 \(target.name)。如有保存提示，请先处理。"
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(4))
                guard state.terminatingPIDs.contains(target.id) else { return }
                state.terminatingPIDs.remove(target.id)
                state.memoryQuitPIDs.remove(target.id)
                if target.app.isTerminated {
                    if state.screen == .memory {
                        updateRunning()
                        state.memoryStatusTone = .normal
                        state.memoryStatus = "\(target.name) 已退出。"
                    }
                } else if state.screen == .memory {
                    state.memoryStatusTone = .warning
                    state.memoryStatus = "\(target.name) 尚未退出，请确认是否有保存提示或手动退出。"
                }
            }
        } else {
            state.memoryStatusTone = .warning
            state.memoryStatus = "无法请求 \(target.name) 退出。"
        }
    }

    private func terminateRunningApp(_ app: InstalledApp) {
        let targets = matchingRunningApps(for: app)
        guard !targets.isEmpty else {
            syncRunningBundleIDs()
            state.uninstallQuitStatus = nil
            return
        }
        var requestedPIDs: [pid_t] = []
        for running in targets {
            if running.terminate() {
                state.terminatingPIDs.insert(running.processIdentifier)
                requestedPIDs.append(running.processIdentifier)
            }
        }
        if requestedPIDs.isEmpty {
            state.uninstallQuitStatus = "无法请求 \(app.name) 退出，请手动退出。"
            return
        }
        state.uninstallQuitStatus = "已请求退出 \(app.name)，如有保存提示请先处理。"
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(4))
            var stillPending = false
            for pid in requestedPIDs where state.terminatingPIDs.contains(pid) {
                state.terminatingPIDs.remove(pid)
                stillPending = true
            }
            syncRunningBundleIDs()
            guard stillPending, case let .uninstall(current) = state.screen, current.id == app.id else { return }
            if isAppRunning(app) {
                state.uninstallQuitStatus = "\(app.name) 尚未退出，请先保存或手动退出。"
            } else {
                state.uninstallQuitStatus = nil
            }
        }
    }

    private func scanJunk() {
        guard state.workKind != .moving && !state.reclaiming && !hasOverlay else { return }
        state.showJunkSearch = false
        state.junkSearch = ""
        state.uninstallQuitStatus = nil
        let tools = tools
        load(.junk) { cancelFlag, onProgress in
            tools.scanJunk(
                includeInstallers: true,
                shouldCancel: { cancelFlag.isCancelled },
                onProgress: onProgress
            )
        }
    }

    private func scanUninstall(_ app: InstalledApp) {
        guard state.workKind != .moving && !state.reclaiming && !hasOverlay else { return }
        state.showJunkSearch = false
        state.junkSearch = ""
        state.uninstallQuitStatus = nil
        let tools = tools
        load(.uninstall(app)) { cancelFlag, onProgress in
            tools.uninstall(
                app,
                shouldCancel: { cancelFlag.isCancelled },
                onProgress: onProgress
            )
        }
    }

    private func load(
        _ destination: Screen,
        scan: @escaping @Sendable (ScanCancellation, @escaping @Sendable (ScanProgress) -> Void) -> ScanResult<FileCandidate>
    ) {
        cancelActiveScan()
        show(destination, direction: 1)
        state.items = []
        state.selected = []
        state.inaccessible = []
        state.expanded = []
        state.exitingIDs = []
        state.moveResult = nil
        state.scanProgress = nil
        state.workKind = .scanning
        let token = UUID()
        let cancelFlag = ScanCancellation()
        state.scanToken = token
        state.scanCancelFlag = cancelFlag
        syncRunningBundleIDs()
        state.scanTask = Task {
            let result = await Task.detached(priority: .userInitiated) {
                scan(cancelFlag) { progress in
                    Task { @MainActor in
                        guard state.scanToken == token, state.workKind == .scanning else { return }
                        state.scanProgress = progress
                    }
                }
            }.value
            guard !Task.isCancelled, !cancelFlag.isCancelled, state.scanToken == token else { return }
            state.scanCancelFlag = nil
            state.scanProgress = nil
            state.items = result.values
            state.selected = Set(state.items.filter { $0.selectedByDefault && $0.blockedReason == nil }.map(\.id))
            state.inaccessible = result.inaccessible
            if case .uninstall = destination {
                state.expanded = Set(state.items.map(\.category))
            }
            state.workKind = .idle
            state.scanCompleteTrigger += 1
            MotionFeedback.haptic(.alignment)
        }
    }

    private func moveSelection() {
        guard !state.working && !state.reclaiming else { return }
        let uninstalling: InstalledApp?
        if case let .uninstall(app) = state.screen {
            uninstalling = app
            guard !state.items.contains(where: { $0.id == app.id }) || state.selected.contains(app.id) else {
                state.moveResult = MoveResult(failures: ["请先选中应用程序。"])
                return
            }
            if !matchingRunningApps(for: app).isEmpty {
                state.moveResult = MoveResult(failures: ["\(app.name) 正在运行。退出应用后再卸载。"])
                return
            }
        } else {
            uninstalling = nil
        }

        let picked = state.items.filter { state.selected.contains($0.id) }
        let needsAdmin = picked.contains(where: \.requiresAdministrator)
        let permanentDelete = activeDirectDelete
        let tools = tools
        state.workKind = .moving
        if needsAdmin { coordinator.beginModalInteraction() }

        Task {
            let result = await Task.detached(priority: .userInitiated) {
                tools.move(picked, uninstalling: uninstalling, permanentDelete: permanentDelete)
            }.value
            if needsAdmin { coordinator.endModalInteraction(reopenIfClosed: true) }

            let removed = Set((result.moved + result.deleted + result.deletedSimulators + result.archived).map(\.id))
            if !removed.isEmpty && !MotionFeedback.reduceMotion {
                withAnimation(.easeOut(duration: 0.22)) {
                    state.exitingIDs = removed
                }
                try? await Task.sleep(for: .milliseconds(230))
            }

            withAnimation(MotionFeedback.snappy) {
                state.items.removeAll { removed.contains($0.id) }
                state.selected.subtract(removed)
                state.exitingIDs.removeAll()
                if uninstalling != nil {
                    for id in removed {
                        state.appSizes.removeValue(forKey: id)
                        coordinator.cachedAppSizes.removeValue(forKey: id)
                    }
                }
            }
            state.moveResult = result
            state.workKind = .idle
            monitor.refreshDisk()

            if !result.moved.isEmpty || !result.archived.isEmpty {
                state.poofTrigger += 1
                state.bannerShimmerTrigger += 1
                MotionFeedback.haptic(.generic)
            }
            if !result.deleted.isEmpty || !result.deletedSimulators.isEmpty {
                state.disintegrateTrigger += 1
                state.bannerShimmerTrigger += 1
                MotionFeedback.haptic(.levelChange)
            }
        }
    }
}

// MARK: - Subviews

private struct LiveMetrics<Content: View>: View {
    @ObservedObject var monitor: Monitoring
    @ViewBuilder let content: (Monitoring) -> Content

    var body: some View { content(monitor) }
}

private struct RunningEntry: Identifiable {
    let app: NSRunningApplication
    let name: String
    let bytes: Int64?
    var id: pid_t { app.processIdentifier }
}

private struct IconActionButton: View {
    let icon: String
    let label: String
    var active: Bool = false
    var tint: Color? = nil
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        let accent = tint ?? Color.accentColor
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(active ? accent : Color.sereinSecondary)
                .frame(width: 27, height: 27)
                .background(
                    active ? accent.opacity(0.14) : .clear,
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(QuietPressStyle(hovered: isHovered))
        .onHover { hovering in
            withAnimation(MotionFeedback.quick) { isHovered = hovering }
        }
        .help(label)
        .accessibilityLabel(label)
    }
}

private struct ActionRowView: View {
    let title: String
    let detail: String
    let icon: String
    let ink: Color
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 11) {
                Image(systemName: icon)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(ink)
                    .frame(width: 34, height: 34)
                    .background(ink.opacity(isHovered ? 0.14 : 0.09), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .scaleEffect(isHovered && !MotionFeedback.reduceMotion ? 1.06 : 1)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.system(size: 14, weight: .semibold))
                    Text(detail).font(.system(size: 11)).foregroundStyle(Color.sereinSecondary).lineLimit(1)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color.sereinSecondary)
                    .offset(x: isHovered && !MotionFeedback.reduceMotion ? 2.5 : 0)
            }
            .padding(.horizontal, 7)
            .frame(height: 54)
            .contentShape(Rectangle())
        }
        .buttonStyle(QuietPressStyle(hovered: isHovered))
        .onHover { hovering in
            withAnimation(MotionFeedback.quick) { isHovered = hovering }
        }
    }
}

private struct AppRowView: View {
    let app: InstalledApp
    let icon: NSImage
    let size: Int64?
    let maxBytes: Int64
    let isSizing: Bool
    let isRunning: Bool
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        let ratio = size.map { min(1.0, max(0.08, Double($0) / Double(max(1, maxBytes)))) } ?? 0

        Button(action: action) {
            HStack(spacing: 10) {
                Image(nsImage: icon)
                    .resizable()
                    .frame(width: 28, height: 28)
                    .scaleEffect(isHovered && !MotionFeedback.reduceMotion ? 1.05 : 1)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(app.name).font(.system(size: 13, weight: .medium)).lineLimit(1)
                        if isRunning {
                            Text("运行中")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(MeterTone.toneColor(.normal))
                                .padding(.horizontal, 5).padding(.vertical, 1)
                                .background(MeterTone.toneColor(.normal).opacity(0.12), in: Capsule())
                                .fixedSize()
                        }
                    }
                    Text(app.url.path)
                        .font(.system(size: 11))
                        .foregroundStyle(Color.sereinSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 6)
                VStack(alignment: .trailing, spacing: 3.5) {
                    if let size {
                        Text(formatBytes(size))
                            .font(.system(size: 11.5, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(Color.sereinSecondary)
                            .lineLimit(1)
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.primary.opacity(0.08))
                            Capsule()
                                .fill(MeterTone.toneColor(.storage).opacity(0.62))
                                .frame(width: 44 * ratio)
                        }
                        .frame(width: 44, height: 2.6)
                        .accessibilityHidden(true)
                    } else if isSizing {
                        Capsule()
                            .fill(Color.primary.opacity(0.08))
                            .frame(width: 38, height: 9)
                            .accessibilityHidden(true)
                    } else {
                        Text("—")
                            .font(.system(size: 11))
                            .foregroundStyle(Color.sereinSecondary)
                    }
                }
                .fixedSize()
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Color.sereinSecondary)
                    .offset(x: isHovered && !MotionFeedback.reduceMotion ? 2.5 : 0)
            }
            .padding(.horizontal, 8)
            .frame(height: 46)
            .contentShape(Rectangle())
        }
        .buttonStyle(QuietPressStyle(hovered: isHovered))
        .onHover { hovering in
            withAnimation(MotionFeedback.quick) { isHovered = hovering }
        }
        .contextMenu {
            Button("分析关联文件", action: action)
            Button("在访达中显示") {
                NSWorkspace.shared.activateFileViewerSelecting([app.url])
            }
            Button("拷贝路径") {
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.setString(app.url.path, forType: .string)
            }
        }
    }
}

private struct RunningAppRowView: View {
    let entry: RunningEntry
    let icon: NSImage?
    let maxBytes: Int64
    let isTerminating: Bool
    let onRequestQuit: () -> Void

    @State private var isHovered = false

    var body: some View {
        let ratio = entry.bytes.map { min(1.0, max(0.08, Double($0) / Double(max(1, maxBytes)))) } ?? 0
        HStack(spacing: 9) {
            Group {
                if let icon { Image(nsImage: icon).resizable() }
                else { Image(systemName: "app") }
            }
            .frame(width: 25, height: 25)
            .accessibilityHidden(true)
            Text(entry.name).font(.system(size: 13, weight: .medium)).lineLimit(1)
            Spacer()
            VStack(alignment: .trailing, spacing: 3) {
                Text(entry.bytes.map(formatMemoryBytes) ?? "—")
                    .font(.system(size: 12))
                    .monospacedDigit()
                    .foregroundStyle(Color.sereinSecondary)
                    .help(entry.bytes == nil ? "系统权限限制，无法读取此进程内存" : "")
                if entry.bytes != nil {
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.primary.opacity(0.10))
                        Capsule()
                            .fill(MeterTone.toneColor(.storage).opacity(0.62))
                            .frame(width: 46 * ratio)
                    }
                    .frame(width: 46, height: 2.8)
                    .accessibilityHidden(true)
                }
            }
            Button(action: onRequestQuit) {
                HStack(spacing: 4) {
                    if isTerminating {
                        ProgressView().controlSize(.mini)
                        Text("退出中…")
                    } else {
                        Text("退出")
                    }
                }
            }
            .buttonStyle(SubtlePillButtonStyle(compact: true))
            .disabled(isTerminating)
            .accessibilityLabel("退出 \(entry.name)")
        }
        .padding(.horizontal, 8)
        .frame(height: 41)
        .background(Color.primary.opacity(isHovered ? 0.055 : 0),
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .onHover { hovering in
            withAnimation(MotionFeedback.quick) { isHovered = hovering }
        }
    }
}

private struct CategoryHeaderView: View {
    let category: String
    let icon: String
    let badgeColor: Color
    let checkState: CheckState
    let tint: Color
    let fillColor: Color
    let canToggle: Bool
    let isRecommended: Bool
    let expanded: Bool
    let selectedCount: Int
    let totalCount: Int
    let selectedBytes: Int64
    let totalBytes: Int64
    let onToggleSelect: () -> Void
    let onToggleExpand: () -> Void

    @State private var isHovered = false

    var body: some View {
        let sizeText = (selectedBytes > 0 && selectedBytes < totalBytes)
            ? "\(formatBytes(selectedBytes)) / \(formatBytes(totalBytes))"
            : formatBytes(totalBytes)

        HStack(spacing: 7) {
            TriStateCheckbox(
                state: checkState,
                tint: tint,
                fillColor: fillColor,
                disabled: !canToggle,
                label: "选择\(category)",
                action: onToggleSelect
            )
            Button(action: onToggleExpand) {
                HStack(spacing: 7) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold)).frame(width: 10)
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                        .foregroundStyle(Color.sereinSecondary)
                    Image(systemName: icon)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(badgeColor)
                        .frame(width: 22, height: 22)
                        .background(badgeColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .accessibilityHidden(true)
                    Text(category)
                        .font(.system(size: 13, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if isRecommended {
                        Text("推荐")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(MeterTone.toneColor(.normal))
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(MeterTone.toneColor(.normal).opacity(0.12), in: Capsule())
                            .fixedSize()
                    }
                    Text(selectedCount > 0 ? "\(selectedCount)/\(totalCount)" : "\(totalCount)")
                        .font(.system(size: 10.5, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(selectedCount > 0 ? tint : Color.sereinSecondary)
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background((selectedCount > 0 ? tint : Color.primary).opacity(0.08), in: Capsule())
                        .fixedSize()
                    Spacer(minLength: 4)
                    Text(sizeText)
                        .font(.system(size: 11.5, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(selectedBytes > 0 ? Color.primary : Color.sereinSecondary)
                        .lineLimit(1)
                        .fixedSize()
                }
                .frame(height: 36)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(expanded ? "收起项目" : "展开项目")
        }
        .padding(.horizontal, 8)
        .frame(height: 38)
        .background(Color.primary.opacity(isHovered ? 0.06 : 0),
                    in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .onHover { hovering in
            withAnimation(MotionFeedback.quick) { isHovered = hovering }
        }
    }
}

private struct CandidateRowView: View {
    let item: FileCandidate
    let maxCategoryBytes: Int64
    let isSelected: Bool
    let isExiting: Bool
    let isDisabled: Bool
    let tint: Color
    let fillColor: Color
    let iconColor: Color
    let onToggle: () -> Void

    @State private var isHovered = false

    var body: some View {
        let ratio = min(1.0, max(0.08, Double(item.bytes) / Double(max(1, maxCategoryBytes))))
        let rowShape = RoundedRectangle(cornerRadius: 8, style: .continuous)

        HStack(alignment: .top, spacing: 8) {
            TriStateCheckbox(
                state: isSelected ? .on : .off,
                tint: tint,
                fillColor: fillColor,
                disabled: isDisabled || item.blockedReason != nil,
                label: item.displayName,
                action: onToggle
            )
            .padding(.top, 1)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Image(systemName: CategoryVisual.itemIcon(for: item))
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(iconColor)
                        .accessibilityHidden(true)
                    Text(item.displayName)
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1)
                    if item.simulatorID != nil {
                        tag("永久删除", tone: .critical)
                    } else if item.requiresAdministrator {
                        tag("需管理员", tone: .warning)
                    }
                }
                Text(item.url.path)
                    .font(.system(size: 11))
                    .foregroundStyle(Color.sereinSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let note = item.note {
                    Text(note)
                        .font(.caption2)
                        .foregroundStyle(Color.sereinSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let blocked = item.blockedReason {
                    Text(blocked)
                        .font(.caption2)
                        .foregroundStyle(MeterTone.toneColor(.warning))
                }
            }
            Spacer(minLength: 6)
            VStack(alignment: .trailing, spacing: 4) {
                HStack(spacing: 5) {
                    if isHovered {
                        Button {
                            NSWorkspace.shared.activateFileViewerSelecting([item.url])
                        } label: {
                            Image(systemName: "folder")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(Color.sereinSecondary)
                                .frame(width: 20, height: 18)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("在访达中显示")
                        .accessibilityLabel("在访达中显示 \(item.displayName)")
                        .transition(.opacity)
                    }
                    Text(formatBytes(item.bytes))
                        .font(.system(size: 11.5, weight: isSelected ? .medium : .regular))
                        .monospacedDigit()
                        .foregroundStyle(isSelected ? Color.primary : Color.sereinSecondary)
                }
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.08))
                    Capsule()
                        .fill(tint.opacity(isSelected ? 0.72 : 0.36))
                        .frame(width: 42 * ratio)
                }
                .frame(width: 42, height: 2.5)
                .accessibilityHidden(true)
            }
        }
        .padding(.leading, 26)
        .padding(.trailing, 8)
        .padding(.vertical, 6.5)
        .background {
            if isSelected {
                rowShape.fill(tint.opacity(isHovered ? 0.13 : 0.085))
            } else {
                rowShape.fill(Color.primary.opacity(isHovered ? 0.045 : 0))
            }
        }
        .overlay(alignment: .leading) {
            if isSelected {
                Capsule()
                    .fill(tint)
                    .frame(width: 2.5)
                    .padding(.vertical, 6)
                    .padding(.leading, 3.5)
                    .transition(.scale(scale: 0.4, anchor: .leading).combined(with: .opacity))
            }
        }
        .animation(MotionFeedback.quick, value: isSelected)
        .contentShape(rowShape)
        .onTapGesture { onToggle() }
        .accessibilityAction(named: Text(isSelected ? "取消选择" : "选择")) {
            guard !isDisabled, item.blockedReason == nil else { return }
            onToggle()
        }
        .onHover { hovering in
            withAnimation(MotionFeedback.quick) { isHovered = hovering }
        }
        .contextMenu {
            Button("在访达中显示") {
                NSWorkspace.shared.activateFileViewerSelecting([item.url])
            }
            Button("拷贝路径") {
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.setString(item.url.path, forType: .string)
            }
        }
        .scaleEffect(isExiting ? 0.94 : 1)
        .offset(x: isExiting ? 22 : 0)
        .opacity(isExiting ? 0 : 1)
        .help(item.url.path)
        .transition(.opacity)
    }

    private func tag(_ text: String, tone: MeterTone) -> some View {
        let color = MeterTone.toneColor(tone)
        return Text(text)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 5).padding(.vertical, 1)
            .background(color.opacity(0.12), in: Capsule())
    }
}

private struct MenuBarHideRowView: View {
    let item: MenuBarHideCandidate
    let icon: NSImage?
    let isSelected: Bool
    let needsRelaunch: Bool
    let tint: Color
    let fillColor: Color
    let onToggleSelect: () -> Void
    let onQuickRestore: () -> Void
    let onRelaunch: () -> Void

    @State private var isHovered = false

    var body: some View {
        let rowShape = RoundedRectangle(cornerRadius: 8, style: .continuous)

        HStack(spacing: 8) {
            TriStateCheckbox(
                state: isSelected ? .on : .off,
                tint: tint,
                fillColor: fillColor,
                disabled: false,
                label: item.name,
                action: onToggleSelect
            )

            Group {
                if let icon {
                    Image(nsImage: icon).resizable()
                } else {
                    Image(systemName: "app")
                }
            }
            .frame(width: 24, height: 24)
            .clipShape(RoundedRectangle(cornerRadius: 5.5, style: .continuous))
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(item.name)
                        .font(.system(size: 12.5, weight: .medium))
                        .lineLimit(1)
                    if item.isSystemHidden && needsRelaunch && item.isRunning {
                        badge("待重启生效", color: MeterTone.toneColor(.warning))
                    } else if item.isSystemHidden {
                        badge("已原生隐藏", color: MeterTone.toneColor(.normal))
                    } else if item.hasLivePosition && item.isInOverflow {
                        badge("折叠区", color: tint)
                    } else if item.hasLivePosition {
                        badge("常驻栏", color: tint)
                    } else if item.isRunning {
                        badge("运行中", color: Color.sereinSecondary)
                    }
                }
                if let note = item.note {
                    Text(note)
                        .font(.system(size: 10.5))
                        .foregroundStyle(Color.sereinSecondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 6)

            if needsRelaunch && item.isRunning {
                Button("重启生效", action: onRelaunch)
                    .buttonStyle(SubtlePillButtonStyle(tint: tint, active: true, compact: true))
            } else if item.isSystemHidden {
                Button("恢复", action: onQuickRestore)
                    .buttonStyle(SubtlePillButtonStyle(compact: true))
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6.5)
        .background {
            if isSelected {
                rowShape.fill(tint.opacity(isHovered ? 0.13 : 0.085))
            } else {
                rowShape.fill(Color.primary.opacity(isHovered ? 0.045 : 0))
            }
        }
        .contentShape(rowShape)
        .onTapGesture { onToggleSelect() }
        .accessibilityAction(named: Text(isSelected ? "取消选择" : "选择"), onToggleSelect)
        .onHover { hovering in
            withAnimation(MotionFeedback.quick) { isHovered = hovering }
        }
        .contextMenu {
            if let path = item.appPath {
                Button("在访达中显示") {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                }
            }
            Button("拷贝 Bundle ID") {
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.setString(item.bundleIdentifier, forType: .string)
            }
        }
        .help(item.bundleIdentifier)
    }

    private func badge(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(color.opacity(0.12), in: Capsule())
    }
}

private struct MetricCard: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 14).padding(.vertical, 12)
            .frame(maxWidth: .infinity, minHeight: 132, maxHeight: 132, alignment: .topLeading)
    }
}

private struct CardHoverButtonStyle: ButtonStyle {
    @State private var isHovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                Rectangle()
                    .fill(Color.primary.opacity(configuration.isPressed ? 0.08 : isHovered ? 0.045 : 0))
            )
            .animation(MotionFeedback.quick, value: configuration.isPressed)
            .animation(MotionFeedback.quick, value: isHovered)
            .onHover { isHovered = $0 }
    }
}

private struct QuietPressStyle: ButtonStyle {
    let hovered: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(Color.primary.opacity(configuration.isPressed ? 0.13 : hovered ? 0.06 : 0),
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .animation(MotionFeedback.quick, value: configuration.isPressed)
    }
}

private struct PermissionListHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct CappedScrollHeightLayout: Layout {
    var maxHeight: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard subviews.count == 2 else { return .zero }
        let width = proposal.width ?? subviews[1].sizeThatFits(.unspecified).width
        let natural = subviews[1].sizeThatFits(ProposedViewSize(width: width, height: nil))
        return CGSize(width: width, height: min(natural.height, maxHeight))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        subviews[0].place(
            at: bounds.origin,
            anchor: .topLeading,
            proposal: ProposedViewSize(width: bounds.width, height: bounds.height)
        )
        subviews[1].place(
            at: bounds.origin,
            anchor: .topLeading,
            proposal: ProposedViewSize(width: bounds.width, height: nil)
        )
    }
}
