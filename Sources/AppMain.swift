import AppKit
import Darwin
import QuartzCore
import SwiftUI

enum PanelRoute: Equatable, Sendable {
    case overview
    case memory
    case applications
    case junk
    case menuBar
}

@MainActor
final class Monitoring: ObservableObject {
    private(set) var disk: DiskSpace?
    private(set) var memory: MemoryUsage?
    private(set) var pressure: MemoryPressure?
    private(set) var memoryHistory: [Double] = []

    private var timer: Timer?
    private var source: DispatchSourceMemoryPressure?
    private var ticks = 0
    private var publishesToPanel = false
    var didSample: (() -> Void)?

    func setPublishesToPanel(_ enabled: Bool) {
        guard publishesToPanel != enabled else { return }
        publishesToPanel = enabled
        if enabled {
            objectWillChange.send()
        }
    }

    func start() {
        let listener = DispatchSource.makeMemoryPressureSource(eventMask: .all, queue: .main)
        listener.setEventHandler { [weak self] in
            guard let self, let level = self.source?.data.rawValue,
                  let state = MemoryPressure(level: level) else { return }
            self.sample(pressureFallback: state)
        }
        source = listener
        listener.activate()
        sample()
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sample() }
        }
        timer.tolerance = 0.35
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func refreshDisk() {
        if updateDisk() && publishesToPanel {
            objectWillChange.send()
        }
        didSample?()
    }

    func refreshMemory() {
        sample()
    }

    @discardableResult
    private func updateDisk() -> Bool {
        let current = SystemMetrics.disk()
        guard current != disk else { return false }
        disk = current
        return true
    }

    private func sample(pressureFallback: MemoryPressure? = nil) {
        var changed = false
        if ticks.isMultiple(of: 3) {
            if updateDisk() { changed = true }
        }
        ticks += 1
        if let current = SystemMetrics.pressure() ?? pressureFallback, current != pressure {
            pressure = current
            changed = true
        }
        let current = SystemMetrics.memory()
        if current != memory {
            memory = current
            changed = true
        }
        if let fraction = current?.fraction {
            memoryHistory.append(fraction)
            if memoryHistory.count > 30 {
                memoryHistory.removeFirst(memoryHistory.count - 30)
            }
            changed = true
        }
        if changed && publishesToPanel {
            objectWillChange.send()
        }
        didSample?()
    }
}

@MainActor
final class PopoverCoordinator: ObservableObject {
    weak var delegate: AppDelegate?
    @Published var pendingRoute: PanelRoute?
    @Published private(set) var isPopoverVisible = false
    var cachedAppSizes: [String: Int64] = [:]
    var canReleaseAfterClosing = true
    var isOperating = false
    private var modalDepth = 0

    var isInModalInteraction: Bool { modalDepth > 0 }

    func setPopoverVisible(_ visible: Bool) {
        guard isPopoverVisible != visible else { return }
        isPopoverVisible = visible
    }

    func beginModalInteraction() {
        modalDepth += 1
    }

    func endModalInteraction(reopenIfClosed: Bool = true) {
        modalDepth = max(0, modalDepth - 1)
        if reopenIfClosed {
            delegate?.ensurePanelVisible()
        }
    }

    func setPreferredHeight(_ height: CGFloat, animated: Bool = true) {
        delegate?.updatePanelHeight(height, animated: animated)
    }

    func setBusy(_ busy: Bool) {
        delegate?.setBusyIndicator(busy)
    }
}

private final class PopoverHostingController<Content: View>: NSHostingController<Content> {
    var onCancel: (() -> Void)?

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    let monitor = Monitoring()
    let coordinator = PopoverCoordinator()
    let status = NSStatusBar.system.statusItem(withLength: StatusGlyph.itemWidth)
    let popover = NSPopover()
    private var displayedGlyph: StatusGlyph?
    private var targetGlyph: StatusGlyph?
    private var glyphAnimation: Task<Void, Never>?
    private var isBusy = false
    private var busyTask: Task<Void, Never>?
    private var busyPhase: Double?
    private var appearanceObservation: NSKeyValueObservation?
    private var menuBarTerminationGuard: NSKeyValueObservation?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var globalClickMonitor: Any?
    private var localClickMonitor: Any?
    private var resignActiveObserver: NSObjectProtocol?
    private var deferredDismissTask: Task<Void, Never>?
    private var memoryReliefTask: Task<Void, Never>?
    private var lastMenuBarClickUptime: TimeInterval = 0
    private var lastPreferredHeight: CGFloat = MenuPanel.size.height

    func applicationDidFinishLaunching(_ notification: Notification) {
        coordinator.delegate = self
        popover.behavior = .applicationDefined
        if #available(macOS 14.0, *) {
            popover.hasFullSizeContent = true
        }
        popover.contentSize = popoverContentSize(forBodyHeight: MenuPanel.size.height)
        popover.delegate = self
        if let button = status.button {
            button.target = self
            button.action = #selector(handleStatusClick)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            appearanceObservation = button.observe(\.effectiveAppearance, options: [.new]) { [weak self] _, _ in
                Task { @MainActor [weak self] in self?.redrawCurrentGlyph() }
            }
        }
        let observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                    self.busyTask?.cancel()
                    self.busyTask = nil
                    self.busyPhase = nil
                }
                self.redrawCurrentGlyph()
            }
        }
        workspaceObservers.append(observer)
        menuBarTerminationGuard = MenuBarHiderTools.startTerminationGuard()
        monitor.didSample = { [weak self] in self?.drawStatus() }
        monitor.start()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !popover.isShown { togglePanel() }
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        stopDismissMonitors()
        memoryReliefTask?.cancel()
        memoryReliefTask = nil
    }

    func popoverWillClose(_ notification: Notification) {
        coordinator.setPopoverVisible(false)
        monitor.setPublishesToPanel(false)
    }

    func popoverDidClose(_ notification: Notification) {
        stopDismissMonitors()
        coordinator.setPopoverVisible(false)
        monitor.setPublishesToPanel(false)
        if !coordinator.isInModalInteraction && coordinator.canReleaseAfterClosing {
            popover.contentViewController = nil
            lastPreferredHeight = MenuPanel.size.height
            scheduleMemoryRelief()
        }
    }

    private func scheduleMemoryRelief() {
        memoryReliefTask?.cancel()
        malloc_zone_pressure_relief(nil, 0)
        memoryReliefTask = Task { @MainActor [weak self] in
            for delay in [1, 4] {
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled, let self,
                      !self.popover.isShown, self.popover.contentViewController == nil else { return }
                malloc_zone_pressure_relief(nil, 0)
            }
        }
    }

    @objc private func handleStatusClick() {
        cancelDeferredDismiss()
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            showStatusMenu()
        } else {
            togglePanel()
        }
    }

    private func showStatusMenu() {
        guard let button = status.button else { return }
        if popover.isShown {
            closePanel()
        }
        let menu = NSMenu()
        let openItem = NSMenuItem(title: L10n.tr("menu.open_serein"), action: #selector(openOverview), keyEquivalent: "")
        openItem.target = self
        menu.addItem(openItem)
        menu.addItem(.separator())
        let memoryItem = NSMenuItem(title: L10n.tr("menu.memory"), action: #selector(openMemory), keyEquivalent: "")
        memoryItem.target = self
        menu.addItem(memoryItem)
        let appsItem = NSMenuItem(title: L10n.tr("menu.uninstall"), action: #selector(openApplications), keyEquivalent: "")
        appsItem.target = self
        menu.addItem(appsItem)
        let junkItem = NSMenuItem(title: L10n.tr("menu.junk"), action: #selector(openJunk), keyEquivalent: "")
        junkItem.target = self
        menu.addItem(junkItem)
        let menuBarItem = NSMenuItem(title: L10n.tr("menu.menubar"), action: #selector(openMenuBar), keyEquivalent: "")
        menuBarItem.target = self
        menu.addItem(menuBarItem)
        menu.addItem(.separator())
        let quitItem = NSMenuItem(title: L10n.tr("menu.quit_serein"), action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        quitItem.isEnabled = !coordinator.isOperating
        menu.addItem(quitItem)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.maxY + 4), in: button)
    }

    @objc private func openOverview() { navigateFromMenu(.overview) }
    @objc private func openMemory() { navigateFromMenu(.memory) }
    @objc private func openApplications() { navigateFromMenu(.applications) }
    @objc private func openJunk() { navigateFromMenu(.junk) }
    @objc private func openMenuBar() { navigateFromMenu(.menuBar) }
    @objc private func quitApp() { NSApplication.shared.terminate(nil) }

    private func navigateFromMenu(_ route: PanelRoute) {
        coordinator.pendingRoute = route
        ensurePanelVisible()
    }

    func ensurePanelVisible() {
        guard let button = status.button else { return }
        memoryReliefTask?.cancel()
        memoryReliefTask = nil
        if popover.contentViewController == nil {
            let controller = PopoverHostingController(rootView: MenuPanel(monitor: monitor, coordinator: coordinator))
            controller.sizingOptions = []
            controller.onCancel = { [weak self] in
                guard let self, !self.coordinator.isInModalInteraction else { return }
                self.closePanel()
            }
            controller.view.wantsLayer = true
            controller.view.layer?.backgroundColor = NSColor.clear.cgColor
            let initialSize = popoverContentSize(forBodyHeight: lastPreferredHeight)
            controller.preferredContentSize = initialSize
            popover.contentSize = initialSize
            popover.contentViewController = controller
        }
        coordinator.setPopoverVisible(true)
        monitor.setPublishesToPanel(true)
        if !popover.isShown {
            monitor.refreshDisk()
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .maxY)
            popover.contentViewController?.view.layoutSubtreeIfNeeded()
            updatePanelHeight(lastPreferredHeight, animated: false)
            startDismissMonitors()
        }
        NSApplication.shared.activate(ignoringOtherApps: true)
        popover.contentViewController?.view.window?.makeKey()
    }

    private func popoverContentSize(forBodyHeight height: CGFloat) -> NSSize {
        if #available(macOS 14.0, *), popover.hasFullSizeContent {
            let insets = popover.contentViewController?.view.safeAreaInsets ?? NSEdgeInsets()
            let horizontal = insets.left + insets.right
            let vertical = insets.top + insets.bottom
            let padX = (horizontal > 0 || vertical > 0) ? horizontal : 26
            let padY = (horizontal > 0 || vertical > 0) ? vertical : 26
            return NSSize(width: MenuPanel.width + padX, height: height + padY)
        }
        return NSSize(width: MenuPanel.width, height: height)
    }

    func updatePanelHeight(_ height: CGFloat, animated: Bool) {
        let screenHeight = status.button?.window?.screen?.visibleFrame.height
            ?? NSScreen.main?.visibleFrame.height
            ?? 800
        let maxAllowed = max(360, screenHeight - 64)
        let clamped = min(max(360, height), maxAllowed)
        lastPreferredHeight = clamped
        let nextSize = popoverContentSize(forBodyHeight: clamped)
        popover.contentViewController?.preferredContentSize = nextSize
        guard abs(popover.contentSize.height - nextSize.height) >= 1
            || abs(popover.contentSize.width - nextSize.width) >= 1 else { return }
        if animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.22
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                popover.contentSize = nextSize
            }
        } else {
            popover.contentSize = nextSize
        }
    }

    private func closePanel() {
        stopDismissMonitors()
        guard popover.isShown else { return }
        popover.performClose(status.button)
    }

    @objc private func togglePanel() {
        if popover.isShown {
            closePanel()
        } else {
            ensurePanelVisible()
        }
    }

    private func startDismissMonitors() {
        stopDismissMonitors()
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] event in
            let clickPoint = event.locationInWindow
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    self?.handleGlobalMouseDown(at: clickPoint)
                }
            } else {
                Task { @MainActor [weak self] in
                    self?.handleGlobalMouseDown(at: clickPoint)
                }
            }
        }
        localClickMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]
        ) { [weak self] event in
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if let buttonWindow = self.status.button?.window, event.window === buttonWindow {
                        self.cancelDeferredDismiss()
                    }
                }
            }
            return event
        }
        resignActiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: NSApp,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.popover.isShown, !self.coordinator.isInModalInteraction else { return }
                let now = ProcessInfo.processInfo.systemUptime
                let mouse = NSEvent.mouseLocation
                if now - self.lastMenuBarClickUptime < 0.30
                    || self.isPointInsideStatusItem(mouse)
                    || self.isPointInAnyMenuBar(mouse) {
                    self.scheduleDeferredDismiss(after: 220)
                    return
                }
                self.closePanel()
            }
        }
    }

    private func stopDismissMonitors() {
        cancelDeferredDismiss()
        if let globalClickMonitor {
            NSEvent.removeMonitor(globalClickMonitor)
            self.globalClickMonitor = nil
        }
        if let localClickMonitor {
            NSEvent.removeMonitor(localClickMonitor)
            self.localClickMonitor = nil
        }
        if let resignActiveObserver {
            NotificationCenter.default.removeObserver(resignActiveObserver)
            self.resignActiveObserver = nil
        }
    }

    private func handleGlobalMouseDown(at clickPoint: NSPoint) {
        guard popover.isShown, !coordinator.isInModalInteraction else { return }
        if isPointInsidePopover(clickPoint) { return }
        if isPointInsideStatusItem(clickPoint) || isPointInOtherScreenMenuBar(clickPoint) {
            lastMenuBarClickUptime = ProcessInfo.processInfo.systemUptime
            scheduleDeferredDismiss(after: 220)
            return
        }
        closePanel()
    }

    private func scheduleDeferredDismiss(after milliseconds: Int) {
        deferredDismissTask?.cancel()
        deferredDismissTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(milliseconds)) }
            catch { return }
            guard let self, self.popover.isShown, !self.coordinator.isInModalInteraction else { return }
            self.closePanel()
        }
    }

    private func cancelDeferredDismiss() {
        deferredDismissTask?.cancel()
        deferredDismissTask = nil
    }

    private func isPointInsidePopover(_ screenPoint: NSPoint) -> Bool {
        popover.contentViewController?.view.window?.frame.contains(screenPoint) == true
    }

    private func isPointInsideStatusItem(_ screenPoint: NSPoint) -> Bool {
        guard let buttonWindow = status.button?.window else { return false }
        return buttonWindow.frame.insetBy(dx: -4, dy: -4).contains(screenPoint)
    }

    private func isPointInMenuBar(_ screenPoint: NSPoint, screen: NSScreen) -> Bool {
        // 副屏或自动隐藏菜单栏的 visibleFrame.maxY 可能等于 frame.maxY，因此保底取 36 pt 高度。
        let barHeight = max(screen.frame.maxY - screen.visibleFrame.maxY, 36)
        let barRect = NSRect(
            x: screen.frame.minX,
            y: screen.frame.maxY - barHeight,
            width: screen.frame.width,
            height: barHeight
        )
        return barRect.contains(screenPoint)
    }

    private func isPointInAnyMenuBar(_ screenPoint: NSPoint) -> Bool {
        NSScreen.screens.contains { isPointInMenuBar(screenPoint, screen: $0) }
    }

    private func isPointInOtherScreenMenuBar(_ screenPoint: NSPoint) -> Bool {
        let currentScreen = status.button?.window?.screen
        return NSScreen.screens.contains { $0 != currentScreen && isPointInMenuBar(screenPoint, screen: $0) }
    }

    func setBusyIndicator(_ busy: Bool) {
        guard isBusy != busy else { return }
        isBusy = busy
        busyTask?.cancel()
        busyTask = nil
        guard busy, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            busyPhase = nil
            redrawCurrentGlyph()
            return
        }
        busyTask = Task { @MainActor [weak self] in
            let start = ProcessInfo.processInfo.systemUptime
            while !Task.isCancelled {
                guard let self else { return }
                if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                    self.busyPhase = nil
                    self.redrawCurrentGlyph()
                    return
                }
                let elapsed = ProcessInfo.processInfo.systemUptime - start
                self.busyPhase = (elapsed / 1.15).truncatingRemainder(dividingBy: 1.0)
                self.redrawCurrentGlyph()
                do { try await Task.sleep(for: .milliseconds(50)) }
                catch { return }
            }
        }
    }

    private func redrawCurrentGlyph() {
        let fallback = displayedGlyph ?? StatusGlyph(used: monitor.disk?.usedFraction, memory: monitor.memory?.fraction)
        showGlyph(fallback)
    }

    /// 更新菜单栏的两个实时图形和对应的辅助功能读数。
    private func drawStatus() {
        guard let button = status.button else { return }
        let disk = monitor.disk.map { disk in
            if let used = disk.usedFraction {
                return L10n.tr("status.disk.free_used", formatBytes(disk.available), Int((used * 100).rounded()))
            }
            return L10n.tr("status.disk.free_only", formatBytes(disk.available))
        } ?? L10n.tr("status.disk.unknown")
        let pressure = monitor.pressure.map { L10n.tr("status.pressure.value", $0.localizedTitle) } ?? L10n.tr("status.pressure.waiting")
        let memory = monitor.memory?.percent.map { L10n.tr("status.memory.percent", $0) } ?? L10n.tr("status.memory.unknown")
        let label = "\(disk) · \(memory) · \(pressure)"
        if button.toolTip != label {
            button.toolTip = label
            button.setAccessibilityLabel(label)
        }
        let next = StatusGlyph(used: monitor.disk?.usedFraction, memory: monitor.memory?.fraction)
        if let targetGlyph, next.hasSameReading(as: targetGlyph) {
            if let displayedGlyph { showGlyph(displayedGlyph) }
            return
        }
        glyphAnimation?.cancel()
        targetGlyph = next
        guard let previous = displayedGlyph, previous.needsTransition(to: next),
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            showGlyph(next)
            return
        }
        glyphAnimation = Task { [weak self] in
            let start = ProcessInfo.processInfo.systemUptime
            while !Task.isCancelled {
                let elapsed = ProcessInfo.processInfo.systemUptime - start
                if elapsed >= 0.15 || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                    self?.showGlyph(next)
                    return
                }
                self?.showGlyph(previous.interpolated(to: next, fraction: elapsed / 0.15))
                do { try await Task.sleep(for: .milliseconds(22)) }
                catch { return }
            }
        }
    }

    private func showGlyph(_ glyph: StatusGlyph) {
        guard let button = status.button else { return }
        let dark = button.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let highContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        guard glyph != displayedGlyph || dark != drewDark || highContrast != drewHighContrast || busyPhase != drewBusyPhase else {
            return
        }
        displayedGlyph = glyph
        drewDark = dark
        drewHighContrast = highContrast
        drewBusyPhase = busyPhase
        button.image = glyph.image(dark: dark, highContrast: highContrast, busyPhase: busyPhase)
    }

    private var drewDark: Bool?
    private var drewHighContrast: Bool?
    private var drewBusyPhase: Double?
}

@main
struct SereinMain {
    @MainActor static func main() {
        if CommandLine.arguments.contains("--scan-json") {
            let result = FileTools().scanJunk(includeInstallers: true)
            let categories = Dictionary(grouping: result.values, by: \.category)
                .mapValues { items in items.reduce(Int64(0)) { $0 + $1.bytes } }
            let total = result.values.reduce(Int64(0)) { $0 + $1.bytes }
            let selected = result.values.filter { $0.selectedByDefault && $0.blockedReason == nil }.reduce(Int64(0)) { $0 + $1.bytes }
            let payload: [String: Any] = ["detectedBytes": total, "defaultSelectedBytes": selected,
                                          "categories": categories, "itemCount": result.values.count,
                                          "unreadableCount": result.inaccessible.count]
            if let json = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]) {
                print(String(decoding: json, as: UTF8.self))
            }
            return
        }
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.setActivationPolicy(.accessory)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
