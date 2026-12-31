import AppKit
import ApplicationServices
import Foundation

struct MenuBarHideCandidate: Identifiable, Equatable, Sendable {
    let id: String
    let bundleIdentifier: String
    let name: String
    let appPath: String?
    let pid: pid_t
    let isRunning: Bool
    let isInOverflow: Bool
    let hasLivePosition: Bool
    let isSystemHidden: Bool
    let isSandboxed: Bool
    let statusItemKeys: [String]
    let note: String?

    var canNativeHide: Bool {
        !isSandboxed
    }
}

struct MenuBarHideActionResult: Equatable, Sendable {
    let appliedNames: [String]
    let appliedIDs: [String]
    let failed: [(name: String, reason: String)]
    let wasRestoring: Bool

    static func == (lhs: MenuBarHideActionResult, rhs: MenuBarHideActionResult) -> Bool {
        lhs.appliedNames == rhs.appliedNames
            && lhs.appliedIDs == rhs.appliedIDs
            && lhs.wasRestoring == rhs.wasRestoring
            && lhs.failed.count == rhs.failed.count
    }
}

enum MenuBarHiderTools {
    private static let selfBundleID = Bundle.main.bundleIdentifier ?? "local.xtt.serein"
    private static let managedHiddenDefaultsKey = "serein.menuBar.managedHiddenKeys"

    static var hasAccessibilityPermission: Bool {
        AXIsProcessTrusted()
    }

    // MARK: - Persistent Managed-Hidden Registry & Termination Guard

    /// 读取由 Serein 托管的「应保持原生隐藏」应用及其 VisibleCC 键集合
    static func managedHiddenMap(defaults: UserDefaults = .standard) -> [String: [String]] {
        guard let raw = defaults.dictionary(forKey: managedHiddenDefaultsKey) as? [String: [String]] else {
            return [:]
        }
        return raw
    }

    static func recordManagedHidden(
        bundleIdentifier: String,
        keys: [String],
        hidden: Bool,
        defaults: UserDefaults = .standard
    ) {
        var map = managedHiddenMap(defaults: defaults)
        if hidden {
            let normalized = keys.isEmpty ? ["NSStatusItem VisibleCC Item-0"] : Array(Set(keys)).sorted()
            map[bundleIdentifier] = normalized
        } else {
            map.removeValue(forKey: bundleIdentifier)
        }
        defaults.set(map, forKey: managedHiddenDefaultsKey)
    }

    /// 监听已托管隐藏应用的退出事件（通过 `NSWorkspace.runningApplications` KVO 同时覆盖普通应用与 `LSUIElement` 后台应用）：
    /// Electron / Qt / Chromium 等应用在 `applicationShouldTerminate:` 阶段调用 `removeStatusItem:`，
    /// 会触发 AppKit `-[NSStatusItem _clearAutosavedState]` 清空 `NSStatusItem VisibleCC`。
    /// 在进程真正退出后重新补写 `VisibleCC = false`，即可确保下次启动依旧保持原生隐藏。
    @MainActor
    static func startTerminationGuard() -> NSKeyValueObservation {
        reapplyManagedHiddenForStoppedApps()
        let state = RunningBundlesTracker(initial: Set(
            NSWorkspace.shared.runningApplications
                .filter { !$0.isTerminated }
                .compactMap(\.bundleIdentifier)
        ))
        return NSWorkspace.shared.observe(\.runningApplications, options: [.new]) { workspace, _ in
            let current = Set(
                workspace.runningApplications
                    .filter { !$0.isTerminated }
                    .compactMap(\.bundleIdentifier)
            )
            let terminated = state.updateAndReturnRemoved(current)
            guard !terminated.isEmpty else { return }

            Task { @MainActor in
                let map = managedHiddenMap()
                let matched = terminated.filter { map[$0]?.isEmpty == false }
                guard !matched.isEmpty else { return }

                try? await Task.sleep(for: .milliseconds(250))
                let latestMap = managedHiddenMap()
                let runningNow = Set(
                    NSWorkspace.shared.runningApplications
                        .filter { !$0.isTerminated }
                        .compactMap(\.bundleIdentifier)
                )
                let toWrite: [(String, [String])] = matched.compactMap { bid in
                    guard !runningNow.contains(bid),
                          let keys = latestMap[bid], !keys.isEmpty else { return nil }
                    return (bid, keys)
                }
                guard !toWrite.isEmpty else { return }
                await Task.detached(priority: .utility) {
                    for (bundleID, keys) in toWrite {
                        for key in keys {
                            _ = runDefaultsWrite(domain: bundleID, key: key, value: false)
                        }
                    }
                }.value
            }
        }
    }

    private final class RunningBundlesTracker: @unchecked Sendable {
        private let lock = NSLock()
        private var previous: Set<String>

        init(initial: Set<String>) {
            self.previous = initial
        }

        func updateAndReturnRemoved(_ current: Set<String>) -> Set<String> {
            lock.lock()
            defer { lock.unlock() }
            let removed = previous.subtracting(current)
            previous = current
            return removed
        }
    }

    /// Serein 启动时，为已托管隐藏且当前未运行的应用补齐可能被上次退出清空的 VisibleCC 键
    @MainActor
    static func reapplyManagedHiddenForStoppedApps(defaults: UserDefaults = .standard) {
        let map = managedHiddenMap(defaults: defaults)
        guard !map.isEmpty else { return }
        let runningBundles = Set(
            NSWorkspace.shared.runningApplications
                .filter { !$0.isTerminated }
                .compactMap(\.bundleIdentifier)
        )
        let pending: [(String, [String])] = map.compactMap { bundleID, keys in
            guard !runningBundles.contains(bundleID),
                  !isMarkedSystemHidden(bundleIdentifier: bundleID) else {
                return nil
            }
            return (bundleID, keys)
        }
        guard !pending.isEmpty else { return }
        Task.detached(priority: .utility) {
            for (bundleID, keys) in pending {
                for key in keys {
                    _ = runDefaultsWrite(domain: bundleID, key: key, value: false)
                }
            }
        }
    }

    static func openMenuBarSystemSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.ControlCenter-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    static func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    /// 扫描可原生隐藏的第三方菜单栏图标（无需辅助功能即可读取偏好中的非沙盒应用；已授辅助功能时额外扫描全部实时常驻/折叠区图标）
    @MainActor
    static func scanCandidates(includeOverflowScan: Bool = true) async -> [MenuBarHideCandidate] {
        let runningApps = NSWorkspace.shared.runningApplications
        var runningByBundle: [String: NSRunningApplication] = [:]
        for app in runningApps {
            if let bid = app.bundleIdentifier, !bid.isEmpty, runningByBundle[bid] == nil {
                runningByBundle[bid] = app
            }
        }

        // 1. 若有辅助功能权限，实时读取全部挂载状态栏项（含短暂展开原生 >> 后立即收起）
        var liveAXByBundle: [String: (name: String, pid: pid_t, path: String?, isOverflow: Bool, desc: String)] = [:]
        if AXIsProcessTrusted() {
            var didExpand = false
            if includeOverflowScan {
                let ov = findOverflowButton()
                if let btn = ov.element, !ov.isExpanded {
                    AXUIElementPerformAction(btn, kAXPressAction as CFString)
                    didExpand = true
                    try? await Task.sleep(for: .milliseconds(220))
                }
            }

            liveAXByBundle = collectMountedAXItems(runningApps: runningApps)

            if didExpand {
                await ensureOverflowCollapsed()
            }
        }

        // 2. 扫描 ~/Library/Preferences/*.plist 中带有 NSStatusItem 键的已安装第三方应用（零权限可用，且能找回已隐藏应用）
        let prefDiscovered = scanStatusItemPreferences()
        let managedHidden = managedHiddenMap()

        // 合并所有候选 Bundle ID
        var allBundleIDs = Set<String>()
        allBundleIDs.formUnion(liveAXByBundle.keys)
        allBundleIDs.formUnion(prefDiscovered.keys)
        allBundleIDs.formUnion(managedHidden.keys)

        var candidates: [MenuBarHideCandidate] = []
        for bid in allBundleIDs {
            guard isEligibleThirdPartyBundleID(bid) else { continue }

            let running = runningByBundle[bid]
            let live = liveAXByBundle[bid]
            let appURL = running?.bundleURL ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: bid)
            // 仅保留当前正在运行、或本机仍已安装的应用（跳过早已卸载残留的 plist）
            guard running != nil || appURL != nil else { continue }

            let sandboxed = isSandboxedApp(bundleIdentifier: bid)
            let combinedKeys = (prefDiscovered[bid] ?? []) + (managedHidden[bid] ?? [])
            let keys = statusItemVisibleCCKeys(for: bid, prefKeys: combinedKeys.isEmpty ? nil : combinedKeys)
            let hidden = isMarkedSystemHidden(bundleIdentifier: bid)
            let displayName = live?.name
                ?? running?.localizedName
                ?? appURL?.deletingPathExtension().lastPathComponent
                ?? bid

            let isOverflow = live?.isOverflow ?? false
            let note: String? = {
                if sandboxed {
                    return L10n.tr("menubar.note.sandboxed")
                }
                if hidden {
                    return running != nil && live != nil ? L10n.tr("menubar.note.hidden_pending") : L10n.tr("menubar.note.hidden")
                }
                if let desc = live?.desc, !desc.isEmpty, desc != displayName {
                    return desc
                }
                if live != nil {
                    return isOverflow ? L10n.tr("menubar.note.overflow") : L10n.tr("menubar.note.pinned")
                }
                return running != nil ? L10n.tr("menubar.note.running") : L10n.tr("menubar.note.stopped")
            }()

            candidates.append(MenuBarHideCandidate(
                id: bid,
                bundleIdentifier: bid,
                name: displayName,
                appPath: appURL?.path,
                pid: running?.processIdentifier ?? 0,
                isRunning: running != nil,
                isInOverflow: isOverflow,
                hasLivePosition: live != nil,
                isSystemHidden: hidden,
                isSandboxed: sandboxed,
                statusItemKeys: keys,
                note: note
            ))
        }

        return candidates.sorted { lhs, rhs in
            if lhs.canNativeHide != rhs.canNativeHide {
                return lhs.canNativeHide && !rhs.canNativeHide
            }
            if lhs.isSystemHidden != rhs.isSystemHidden {
                return !lhs.isSystemHidden && rhs.isSystemHidden
            }
            if lhs.isRunning != rhs.isRunning {
                return lhs.isRunning && !rhs.isRunning
            }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    /// 对指定应用写入 macOS 原生 `NSStatusItem VisibleCC` 隐藏或恢复开关
    static func setNativeHidden(_ hidden: Bool, for candidates: [MenuBarHideCandidate]) -> MenuBarHideActionResult {
        var appliedNames: [String] = []
        var appliedIDs: [String] = []
        var failed: [(name: String, reason: String)] = []

        for item in candidates {
            guard item.canNativeHide else {
                failed.append((item.name, L10n.tr("menubar.fail.sandboxed")))
                continue
            }
            let targetKeys = item.statusItemKeys.isEmpty ? ["NSStatusItem VisibleCC Item-0"] : item.statusItemKeys
            var allOK = true
            for key in targetKeys {
                if !runDefaultsWrite(domain: item.bundleIdentifier, key: key, value: !hidden) {
                    allOK = false
                    break
                }
            }
            if allOK {
                recordManagedHidden(bundleIdentifier: item.bundleIdentifier, keys: targetKeys, hidden: hidden)
                appliedNames.append(item.name)
                appliedIDs.append(item.id)
            } else {
                failed.append((item.name, L10n.tr("menubar.fail.write")))
            }
        }

        return MenuBarHideActionResult(
            appliedNames: appliedNames,
            appliedIDs: appliedIDs,
            failed: failed,
            wasRestoring: !hidden
        )
    }

    /// 在用户明确点击后重启指定应用，使 `NSStatusItem VisibleCC` 立即生效：
    /// 必须先等待进程完全退出、再补写目标 `VisibleCC` 键值、最后重新拉起，
    /// 避免 Electron / Qt / Chromium 退出阶段调用 `removeStatusItem:` 把刚写入的 `VisibleCC` 清空。
    /// 返回实际完成退出并重新拉起的应用 Bundle ID 集合。
    @MainActor
    @discardableResult
    static func relaunchApplications(_ candidates: [MenuBarHideCandidate]) async -> Set<String> {
        struct PendingRelaunch: Sendable {
            let bundleID: String
            let appURL: URL
            let keys: [String]
            let shouldHide: Bool
            let pids: [pid_t]
        }

        let managed = managedHiddenMap()
        var pending: [PendingRelaunch] = []

        for item in candidates {
            guard item.isRunning else { continue }
            let appURL: URL? = {
                if let path = item.appPath { return URL(fileURLWithPath: path) }
                return NSWorkspace.shared.urlForApplication(withBundleIdentifier: item.bundleIdentifier)
            }()
            guard let appURL else { continue }

            let matches = NSWorkspace.shared.runningApplications.filter {
                !$0.isTerminated && $0.bundleIdentifier == item.bundleIdentifier
            }
            guard !matches.isEmpty else { continue }

            let shouldHide = managed[item.bundleIdentifier] != nil || item.isSystemHidden
            let keys = managed[item.bundleIdentifier]
                ?? (item.statusItemKeys.isEmpty ? ["NSStatusItem VisibleCC Item-0"] : item.statusItemKeys)
            let pids = matches.map(\.processIdentifier)

            for running in matches {
                running.terminate()
            }
            pending.append(PendingRelaunch(
                bundleID: item.bundleIdentifier,
                appURL: appURL,
                keys: keys,
                shouldHide: shouldHide,
                pids: pids
            ))
        }

        guard !pending.isEmpty else { return [] }

        var relaunchedIDs = Set<String>()
        await withTaskGroup(of: String?.self) { group in
            for entry in pending {
                group.addTask {
                    // 最多等待 6 秒让目标应用干净退出（绝不强杀，避免丢失未保存内容）
                    let deadline = Date().addingTimeInterval(6.0)
                    while Date() < deadline {
                        let exited = await MainActor.run {
                            let allOldDead = entry.pids.allSatisfy { pid in
                                NSRunningApplication(processIdentifier: pid)?.isTerminated != false
                            }
                            let noneRunning = !NSWorkspace.shared.runningApplications.contains {
                                !$0.isTerminated && $0.bundleIdentifier == entry.bundleID
                            }
                            return allOldDead && noneRunning
                        }
                        if exited { break }
                        try? await Task.sleep(for: .milliseconds(100))
                    }

                    let fullyExited = await MainActor.run {
                        let allOldDead = entry.pids.allSatisfy { pid in
                            NSRunningApplication(processIdentifier: pid)?.isTerminated != false
                        }
                        let noneRunning = !NSWorkspace.shared.runningApplications.contains {
                            !$0.isTerminated && $0.bundleIdentifier == entry.bundleID
                        }
                        return allOldDead && noneRunning
                    }
                    guard fullyExited else { return nil }

                    // 等退出阶段 cfprefsd 清理落盘后，再补写最终 VisibleCC 开关
                    try? await Task.sleep(for: .milliseconds(180))
                    for key in entry.keys {
                        _ = runDefaultsWrite(domain: entry.bundleID, key: key, value: !entry.shouldHide)
                    }
                    try? await Task.sleep(for: .milliseconds(80))

                    let launched = await withCheckedContinuation { continuation in
                        Task { @MainActor in
                            let config = NSWorkspace.OpenConfiguration()
                            config.activates = false
                            NSWorkspace.shared.openApplication(at: entry.appURL, configuration: config) { _, error in
                                continuation.resume(returning: error == nil)
                            }
                        }
                    }
                    return launched ? entry.bundleID : nil
                }
            }
            for await id in group {
                if let id {
                    relaunchedIDs.insert(id)
                }
            }
        }
        return relaunchedIDs
    }

    // MARK: - Internal Helpers (Testable)

    static func isEligibleThirdPartyBundleID(_ bundleID: String) -> Bool {
        guard !bundleID.isEmpty else { return false }
        if bundleID == selfBundleID { return false }
        if bundleID.hasPrefix("com.apple.") { return false }
        if bundleID.hasPrefix("local.quotanest.statusprobe") || bundleID == "status-hit-probe" { return false }
        if bundleID.hasPrefix("serein_probe") { return false }
        return true
    }

    static func derivedVisibleCCKeys(from preferenceKeys: [String]) -> [String] {
        var result = Set<String>()
        for key in preferenceKeys {
            if key.hasPrefix("NSStatusItem Preferred Position ") {
                let suffix = String(key.dropFirst("NSStatusItem Preferred Position ".count))
                if !suffix.isEmpty {
                    result.insert("NSStatusItem VisibleCC \(suffix)")
                }
            } else if key.hasPrefix("NSStatusItem VisibleCC ") {
                result.insert(key)
            }
        }
        if result.isEmpty {
            result.insert("NSStatusItem VisibleCC Item-0")
        }
        return result.sorted()
    }

    static func isSandboxedApp(bundleIdentifier: String) -> Bool {
        let home = NSHomeDirectory()
        let containerPath = home + "/Library/Containers/\(bundleIdentifier)"
        let regularPrefs = home + "/Library/Preferences/\(bundleIdentifier).plist"
        return FileManager.default.fileExists(atPath: containerPath)
            && !FileManager.default.fileExists(atPath: regularPrefs)
    }

    static func isMarkedSystemHidden(bundleIdentifier: String) -> Bool {
        guard let dict = UserDefaults(suiteName: bundleIdentifier)?.dictionaryRepresentation() else { return false }
        for (key, value) in dict where key.hasPrefix("NSStatusItem VisibleCC ") {
            if let boolVal = value as? Bool, !boolVal { return true }
            if let numVal = value as? NSNumber, !numVal.boolValue { return true }
        }
        return false
    }

    // MARK: - Private Discovery & AX

    private static func statusItemVisibleCCKeys(for bundleID: String, prefKeys: [String]?) -> [String] {
        var keys = prefKeys ?? []
        if keys.isEmpty, let dict = UserDefaults(suiteName: bundleID)?.dictionaryRepresentation() {
            keys = Array(dict.keys)
        }
        return derivedVisibleCCKeys(from: keys)
    }

    private static func scanStatusItemPreferences() -> [String: [String]] {
        let prefsDir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Preferences")
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: prefsDir,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return [:]
        }

        var found: [String: [String]] = [:]
        for url in entries where url.pathExtension == "plist" {
            let bundleID = url.deletingPathExtension().lastPathComponent
            guard isEligibleThirdPartyBundleID(bundleID) else { continue }
            guard let data = try? Data(contentsOf: url),
                  let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
                continue
            }
            let statusKeys = dict.keys.filter {
                $0.hasPrefix("NSStatusItem Preferred Position ") || $0.hasPrefix("NSStatusItem VisibleCC ")
            }
            if !statusKeys.isEmpty {
                found[bundleID] = Array(statusKeys)
            }
        }
        return found
    }

    @MainActor
    private static func collectMountedAXItems(
        runningApps: [NSRunningApplication]
    ) -> [String: (name: String, pid: pid_t, path: String?, isOverflow: Bool, desc: String)] {
        let overflow = findOverflowButton()
        let notchBoundary: CGFloat = {
            if let ox = overflow.frame?.minX { return ox }
            if let auxRight = NSScreen.screens.first?.auxiliaryTopRightArea { return auxRight.minX }
            return (NSScreen.screens.first?.frame.width ?? 1440) * 0.45
        }()

        var results: [String: (name: String, pid: pid_t, path: String?, isOverflow: Bool, desc: String)] = [:]
        for app in runningApps {
            guard let bid = app.bundleIdentifier, isEligibleThirdPartyBundleID(bid) else { continue }
            let axApp = AXUIElementCreateApplication(app.processIdentifier)
            var extrasObj: AnyObject?
            guard AXUIElementCopyAttributeValue(axApp, kAXExtrasMenuBarAttribute as CFString, &extrasObj) == .success,
                  let extrasBar = extrasObj else { continue }

            var childrenObj: AnyObject?
            guard AXUIElementCopyAttributeValue(extrasBar as! AXUIElement, kAXChildrenAttribute as CFString, &childrenObj) == .success,
                  let children = childrenObj as? [AXUIElement], !children.isEmpty else { continue }

            let first = children[0]
            let frame = copyFrame(first)
            guard frame.width > 1 && frame.height > 1 else { continue }
            let desc = copyStringAttribute(first, kAXDescriptionAttribute as CFString)
                ?? copyStringAttribute(first, kAXTitleAttribute as CFString)
                ?? ""
            results[bid] = (
                name: app.localizedName ?? bid,
                pid: app.processIdentifier,
                path: app.bundleURL?.path,
                isOverflow: frame.maxX <= notchBoundary + 2,
                desc: desc
            )
        }
        return results
    }

    @MainActor
    private static func findOverflowButton() -> (element: AXUIElement?, frame: CGRect?, isExpanded: Bool) {
        guard let agent = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.MenuBarAgent").first else {
            return (nil, nil, false)
        }
        let axApp = AXUIElementCreateApplication(agent.processIdentifier)
        var extrasObj: AnyObject?
        guard AXUIElementCopyAttributeValue(axApp, kAXExtrasMenuBarAttribute as CFString, &extrasObj) == .success,
              let extrasBar = extrasObj else {
            return (nil, nil, false)
        }
        var childrenObj: AnyObject?
        guard AXUIElementCopyAttributeValue(extrasBar as! AXUIElement, kAXChildrenAttribute as CFString, &childrenObj) == .success,
              let children = childrenObj as? [AXUIElement] else {
            return (nil, nil, false)
        }
        for child in children {
            let identifier = copyStringAttribute(child, kAXIdentifierAttribute as CFString)
            if identifier == "menu-bar-overflow-indicator" || identifier == "menu-bar-overflow-indicator-expanded" {
                let desc = copyStringAttribute(child, kAXDescriptionAttribute as CFString) ?? ""
                let expanded = (identifier == "menu-bar-overflow-indicator-expanded")
                    || desc.hasPrefix("隐藏")
                    || desc.lowercased().hasPrefix("hide")
                return (child, copyFrame(child), expanded)
            }
        }
        return (nil, nil, false)
    }

    @MainActor
    private static func ensureOverflowCollapsed() async {
        for _ in 0..<3 {
            let state = findOverflowButton()
            guard state.isExpanded, let btn = state.element else { return }
            AXUIElementPerformAction(btn, kAXPressAction as CFString)
            try? await Task.sleep(for: .milliseconds(160))
            if !findOverflowButton().isExpanded {
                return
            }
        }
    }

    private static func copyStringAttribute(_ element: AXUIElement, _ attr: CFString) -> String? {
        var value: AnyObject?
        guard AXUIElementCopyAttributeValue(element, attr, &value) == .success else { return nil }
        return value as? String
    }

    private static func copyFrame(_ element: AXUIElement) -> CGRect {
        var posObj: AnyObject?
        var sizeObj: AnyObject?
        var point = CGPoint.zero
        var size = CGSize.zero
        if AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &posObj) == .success, let posObj {
            AXValueGetValue(posObj as! AXValue, .cgPoint, &point)
        }
        if AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeObj) == .success, let sizeObj {
            AXValueGetValue(sizeObj as! AXValue, .cgSize, &size)
        }
        return CGRect(origin: point, size: size)
    }

    private static func runDefaultsWrite(domain: String, key: String, value: Bool) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/defaults")
        process.arguments = ["write", domain, key, "-bool", value ? "true" : "false"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus == 0
        } catch {
            return false
        }
    }
}
