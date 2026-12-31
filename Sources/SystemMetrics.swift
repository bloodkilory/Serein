import Darwin
import Dispatch
import Foundation

enum MemoryPressure: String, Sendable {
    case normal = "正常"
    case warning = "偏高"
    case critical = "严重"

    init?(level: UInt) {
        let flags = DispatchSource.MemoryPressureEvent(rawValue: level)
        if flags.contains(.critical) { self = .critical }
        else if flags.contains(.warning) { self = .warning }
        else if flags.contains(.normal) { self = .normal }
        else { return nil }
    }

    var localizedTitle: String {
        switch self {
        case .normal: L10n.tr("pressure.normal")
        case .warning: L10n.tr("pressure.warning")
        case .critical: L10n.tr("pressure.critical")
        }
    }
}

struct DiskSpace: Equatable, Sendable {
    let total: Int64
    let available: Int64

    var usedFraction: Double? {
        guard total > 0 else { return nil }
        return max(0, min(1, 1 - Double(available) / Double(total)))
    }
}

struct MemoryUsage: Equatable, Sendable {
    let total: UInt64
    let used: UInt64

    init(total: UInt64, used: UInt64) {
        self.total = total
        self.used = used
    }

    var fraction: Double? {
        guard total > 0 else { return nil }
        return min(1, Double(used) / Double(total))
    }

    var percent: Int? { fraction.map { Int(($0 * 100).rounded()) } }
}

struct ReclaimResult: Equatable, Sendable {
    let succeeded: Bool
    let cancelled: Bool
    let message: String
    let freedBytes: Int64?
}

enum SystemMetrics {
    /// 判断 NSRunningApplication 快照是否属于可在「清理内存」中展示并退出的顶层独立应用。
    /// 排除已终止进程、pid <= 0 占位记录、自身进程、prohibited 进程、
    /// 无 `.app` 包的 XPC/WebKit 渲染进程、系统目录组件、输入法，以及嵌套在其他 `.app` 内的 Helper/LoginItem。
    static func isQuittableUserApp(
        pid: pid_t,
        currentPID: pid_t,
        isTerminated: Bool,
        isProhibited: Bool,
        bundleURL: URL?
    ) -> Bool {
        guard !isTerminated, pid > 0, pid != currentPID, !isProhibited,
              let rawURL = bundleURL else { return false }
        let url = rawURL.standardizedFileURL
        guard url.pathExtension.lowercased() == "app" else { return false }
        let path = url.path
        if path.hasPrefix("/System/")
            || path.hasPrefix("/Library/Apple/")
            || path.contains("/Library/Input Methods/") {
            return false
        }
        let hasEnclosingApp = url.deletingLastPathComponent().pathComponents.contains {
            ($0 as NSString).pathExtension.lowercased() == "app"
        }
        return !hasEnclosingApp
    }

    /// 读取指定应用主进程的实际内存占用，权限不足时返回未知。
    static func footprint(pid: pid_t) -> Int64? {
        var info = rusage_info_v4()
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { usage in
                proc_pid_rusage(pid, RUSAGE_INFO_V4, usage)
            }
        }
        return status == 0 ? Int64(info.ri_phys_footprint) : nil
    }

    /// 单次遍历系统进程表，按应用包路径与父子关系汇总各应用的真实物理内存占用（按 PID 去重，避免重复计数与主线程重复遍历）。
    static func appFootprints(for roots: [(pid: pid_t, bundleURL: URL?)]) -> [pid_t: Int64] {
        guard !roots.isEmpty else { return [:] }
        struct ProcNode {
            let pid: pid_t
            let ppid: pid_t
            let path: String?
        }
        let myUID = getuid()
        var pids = [pid_t](repeating: 0, count: max(64, Int(proc_listallpids(nil, 0)) + 128))
        let count = pids.withUnsafeMutableBytes { proc_listallpids($0.baseAddress, Int32($0.count)) }
        var nodes: [pid_t: ProcNode] = [:]
        nodes.reserveCapacity(max(64, Int(max(0, count))))
        var childrenMap: [pid_t: [pid_t]] = [:]
        var pathBuf = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))

        for pid in pids.prefix(Int(max(0, count))) where pid > 1 {
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size,
                  info.pbi_uid == myUID else { continue }
            let path: String?
            if proc_pidpath(pid, &pathBuf, UInt32(pathBuf.count)) > 0 {
                path = String(cString: pathBuf)
            } else {
                path = nil
            }
            let ppid = pid_t(info.pbi_ppid)
            nodes[pid] = ProcNode(pid: pid, ppid: ppid, path: path)
            childrenMap[ppid, default: []].append(pid)
        }

        let rootPIDs = Set(roots.map(\.pid))
        var ownerByPID: [pid_t: pid_t] = [:]
        for pid in rootPIDs {
            ownerByPID[pid] = pid
        }

        // 1. 按父子进程树归属（排除另一个独立顶层应用），覆盖多开同包实例和包外辅助服务。
        for root in roots {
            var queue: [pid_t] = [root.pid]
            var idx = 0
            while idx < queue.count {
                let current = queue[idx]
                idx += 1
                for child in childrenMap[current] ?? [] {
                    guard ownerByPID[child] == nil, !rootPIDs.contains(child) else { continue }
                    ownerByPID[child] = root.pid
                    queue.append(child)
                }
            }
        }

        // 2. 兜底匹配被重新托管（ppid=1）但可执行文件位于某唯一应用包内的辅助进程。
        var rootsByPrefix: [String: [pid_t]] = [:]
        for root in roots {
            if let url = root.bundleURL {
                let prefix = FileTools.normalizedMatchPath(url.standardizedFileURL.path) + "/"
                rootsByPrefix[prefix, default: []].append(root.pid)
            }
        }
        for (pid, node) in nodes where ownerByPID[pid] == nil {
            guard let path = node.path else { continue }
            let normPath = FileTools.normalizedMatchPath(path)
            for (prefix, matchingRoots) in rootsByPrefix where matchingRoots.count == 1 && normPath.hasPrefix(prefix) {
                ownerByPID[pid] = matchingRoots[0]
                break
            }
        }

        var totals: [pid_t: Int64] = [:]
        var hasReadable = Set<pid_t>()
        for (pid, owner) in ownerByPID {
            if let bytes = footprint(pid: pid) {
                totals[owner, default: 0] += bytes
                hasReadable.insert(owner)
            }
        }
        return totals.filter { hasReadable.contains($0.key) }
    }

    /// 便捷单应用查询入口（复用 appFootprints 快照逻辑）。
    static func appFootprint(pid rootPID: pid_t, bundleURL: URL?) -> Int64? {
        appFootprints(for: [(pid: rootPID, bundleURL: bundleURL)])[rootPID]
    }

    /// 查询启动盘的数据卷，返回当前可用字节。
    static func disk() -> DiskSpace? {
        let data = URL(fileURLWithPath: "/System/Volumes/Data", isDirectory: true)
        guard let values = try? data.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityKey]),
              let total = values.volumeTotalCapacity, let available = values.volumeAvailableCapacity, total > 0 else {
            return nil
        }
        return DiskSpace(total: Int64(total), available: Int64(available))
    }

    /// 查询当前压力，失败时由后续系统事件提供状态。
    static func pressure() -> MemoryPressure? {
        var value: UInt32 = 0
        var size = MemoryLayout<UInt32>.size
        guard sysctlbyname("kern.memorystatus_vm_pressure_level", &value, &size, nil, 0) == 0 else { return nil }
        return MemoryPressure(level: UInt(value))
    }

    /// 读取已用物理内存。
    static func memory() -> MemoryUsage? {
        guard let stats = memoryStatistics() else { return nil }
        let total = ProcessInfo.processInfo.physicalMemory
        let internalPages = max(0, Int64(stats.internal_page_count) - Int64(stats.purgeable_count))
        let pages = max(0, internalPages + Int64(stats.wire_count) + Int64(stats.compressor_page_count))
        let pageSize = UInt64(getpagesize())
        return MemoryUsage(total: total, used: min(total, UInt64(pages) * pageSize))
    }

    private static func memoryStatistics() -> vm_statistics64? {
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.stride / MemoryLayout<integer_t>.stride)
        let status = withUnsafeMutablePointer(to: &stats) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { words in
                host_statistics64(host, HOST_VM_INFO64, words, &count)
            }
        }
        guard status == KERN_SUCCESS else { return nil }
        return stats
    }

    /// 读取当前文件页（File-backed pages）占用字节数，供清理前后进程内采样。
    static func fileBackedBytes() -> UInt64? {
        guard let stats = memoryStatistics() else { return nil }
        return UInt64(stats.external_page_count) * UInt64(getpagesize())
    }

    /// 生成清理内存结果文案，避免暴露底层实现术语。
    static func reclaimOutcome(exitStatus: Int32, details: String, before: UInt64?, after: UInt64?) -> ReclaimResult {
        guard exitStatus == 0 else {
            if details.contains("(-128)") {
                return ReclaimResult(succeeded: false, cancelled: true, message: L10n.tr("reclaim.cancelled"), freedBytes: nil)
            }
            let message = details.isEmpty ? L10n.tr("reclaim.failed") : L10n.tr("reclaim.failed_details", details)
            return ReclaimResult(succeeded: false, cancelled: false, message: message, freedBytes: nil)
        }
        if let before, let after, after < before, before - after >= 1_048_576 {
            let freed = Int64(before - after)
            return ReclaimResult(succeeded: true, cancelled: false, message: L10n.tr("reclaim.done_freed", formatMemoryBytes(freed)), freedBytes: freed)
        }
        return ReclaimResult(succeeded: true, cancelled: false, message: L10n.tr("reclaim.done"), freedBytes: nil)
    }

    /// 系统代为询问管理员授权，仅以低优先级运行 macOS 自带的 purge，清理前后改在进程内用 Mach 统计采样，减少额外子进程缺页。
    static func reclaim() -> ReclaimResult {
        let before = fileBackedBytes()
        let command = "/usr/bin/nice -n 20 /usr/sbin/purge"
        let process = Process()
        let output = Pipe()
        let errors = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", "on run argv", "-e", "do shell script (item 1 of argv) with administrator privileges",
                             "-e", "end run", command]
        process.standardOutput = output
        process.standardError = errors
        do {
            try process.run()
        } catch {
            return ReclaimResult(succeeded: false, cancelled: false,
                                 message: L10n.tr("reclaim.launch_failed", error.localizedDescription), freedBytes: nil)
        }
        var stderrData = Data()
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            stderrData = errors.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        _ = output.fileHandleForReading.readDataToEndOfFile()
        group.wait()
        process.waitUntilExit()
        let after = fileBackedBytes()
        let details = String(decoding: stderrData, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return reclaimOutcome(exitStatus: process.terminationStatus, details: details,
                              before: before, after: after)
    }
}

func formatBytes(_ value: Int64) -> String {
    guard value > 0 else { return "0 B" }
    let d = Double(value)
    if d >= 1_000_000_000_000 { return String(format: "%.2f TB", d / 1_000_000_000_000) }
    if d >= 1_000_000_000 { return String(format: "%.2f GB", d / 1_000_000_000) }
    if d >= 1_000_000 { return String(format: "%.2f MB", d / 1_000_000) }
    if d >= 1_000 { return String(format: "%.1f KB", d / 1_000) }
    return "\(value) B"
}

/// 内存显示采用 1024 进制，与 macOS 活动监视器保持一致。
func formatMemoryBytes(_ value: Int64) -> String {
    guard value > 0 else { return "0 B" }
    let d = Double(value)
    let kib = 1024.0
    let mib = kib * 1024.0
    let gib = mib * 1024.0
    let tib = gib * 1024.0
    if d >= tib { return String(format: "%.2f TB", d / tib) }
    if d >= gib { return String(format: "%.2f GB", d / gib) }
    if d >= mib { return String(format: "%.2f MB", d / mib) }
    if d >= kib { return String(format: "%.1f KB", d / kib) }
    return "\(value) B"
}

/// 紧凑的「已用 / 总量」内存比值格式，避免在窄概览卡片中与英文压力徽章并排时截断。
func formatCompactMemoryPair(used: UInt64, total: UInt64) -> String {
    let gib = 1024.0 * 1024.0 * 1024.0
    let tib = gib * 1024.0
    let u = Double(used)
    let t = Double(total)
    func compactUnit(_ value: Double, unit: String) -> String {
        let rounded = value.rounded()
        if abs(value - rounded) < 0.005 {
            return String(format: "%.0f %@", rounded, unit)
        }
        return String(format: "%.2f %@", value, unit)
    }
    if t >= tib && u >= tib {
        return String(format: "%.2f / %@", u / tib, compactUnit(t / tib, unit: "TB"))
    }
    if t >= gib && u >= gib {
        let usedFmt = (u / gib) >= 100 ? "%.1f" : "%.2f"
        return String(format: "\(usedFmt) / %@", u / gib, compactUnit(t / gib, unit: "GB"))
    }
    return "\(formatMemoryBytes(Int64(used))) / \(formatMemoryBytes(Int64(total)))"
}
