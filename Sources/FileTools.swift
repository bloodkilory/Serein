import Darwin
import Foundation
import Security

struct ScanResult<Value: Sendable>: Sendable {
    var values: [Value] = []
    var inaccessible: Set<String> = []
}

struct ScanProgress: Sendable, Equatable {
    let stage: String
    let stageIndex: Int
    let totalStages: Int
    let completedStages: [String]
    let categoryBytes: [String: Int64]
    let totalBytes: Int64
    let itemCount: Int
    let latestLabel: String?
}

/// 跨线程安全取消标记，供同步磁盘枚举提前终止。
final class ScanCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    var isCancelled: Bool {
        lock.lock()
        let current = cancelled
        lock.unlock()
        return current
    }
}

private final class ScanProgressTracker {
    private let stages: [String]
    private let onProgress: (@Sendable (ScanProgress) -> Void)?
    private var stageIndex: Int
    private var completedStages: [String] = []
    private var categoryBytes: [String: Int64] = [:]
    private var totalBytes: Int64 = 0
    private var itemCount: Int = 0
    private var latestLabel: String?
    private var lastEmitUptime: TimeInterval = 0

    init(stages: [String], onProgress: (@Sendable (ScanProgress) -> Void)?) {
        self.stages = stages
        self.onProgress = onProgress
        self.stageIndex = 1
        emit(force: true)
    }

    func beginStage(_ oneBasedIndex: Int, label: String? = nil) {
        let clamped = max(1, min(stages.count, oneBasedIndex))
        for idx in 0..<(clamped - 1) {
            let name = stages[idx]
            if !completedStages.contains(name) {
                completedStages.append(name)
            }
        }
        stageIndex = clamped
        latestLabel = label
        emit(force: true)
    }

    func inspecting(_ label: String) {
        guard onProgress != nil else { return }
        latestLabel = label
        emit(force: false)
    }

    func record(_ candidate: FileCandidate) {
        categoryBytes[candidate.category, default: 0] += candidate.bytes
        totalBytes += candidate.bytes
        itemCount += 1
        latestLabel = candidate.displayName
        emit(force: false)
    }

    func finish() {
        for name in stages where !completedStages.contains(name) {
            completedStages.append(name)
        }
        stageIndex = max(1, stages.count)
        emit(force: true)
    }

    private func emit(force: Bool) {
        guard let onProgress else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if !force && now - lastEmitUptime < 0.065 { return }
        lastEmitUptime = now
        let currentStage = stages.indices.contains(stageIndex - 1) ? stages[stageIndex - 1] : (stages.last ?? "")
        onProgress(ScanProgress(
            stage: currentStage,
            stageIndex: stageIndex,
            totalStages: max(1, stages.count),
            completedStages: completedStages,
            categoryBytes: categoryBytes,
            totalBytes: totalBytes,
            itemCount: itemCount,
            latestLabel: latestLabel
        ))
    }
}

struct InstalledApp: Identifiable, Sendable {
    let url: URL
    let identifier: String
    let name: String

    var id: String { url.path }
}

struct FileCandidate: Identifiable, Sendable {
    let url: URL
    let displayName: String
    let categoryID: ScanCategory
    let category: String
    let selectedByDefault: Bool
    let bytes: Int64
    let note: String?
    let simulatorID: UUID?
    let blockedReason: String?
    let requiresAdministrator: Bool
    fileprivate let stamp: FileStamp
    fileprivate let original: URL?
    fileprivate let newest: Date?

    var id: String { url.path }
}

struct MoveResult: Sendable {
    var moved: [FileCandidate] = []
    var deleted: [FileCandidate] = []
    var deletedSimulators: [FileCandidate] = []
    var archived: [FileCandidate] = []
    var recoveryLocation: String?
    var failures: [String] = []

    var hasSuccess: Bool {
        !moved.isEmpty || !deleted.isEmpty || !deletedSimulators.isEmpty || !archived.isEmpty
    }
}

fileprivate struct FileStamp: Equatable, Sendable {
    let device: Int32
    let inode: UInt64
    let modified: Date
    let size: Int64
    let allocatedSize: Int64
    let mode: mode_t
    let owner: uid_t

    static func == (lhs: FileStamp, rhs: FileStamp) -> Bool {
        lhs.device == rhs.device && lhs.inode == rhs.inode && lhs.modified == rhs.modified
            && lhs.size == rhs.size && lhs.mode == rhs.mode && lhs.owner == rhs.owner
    }

    static func diskBytes(info: stat) -> Int64 {
        min(max(Int64(0), info.st_size), max(Int64(0), Int64(info.st_blocks) * 512))
    }

    static func inspect(_ url: URL) -> (stamp: FileStamp?, error: Int32) {
        let path = url.path
        var info = stat()
        errno = 0
        guard lstat(path, &info) == 0 else { return (nil, errno) }
        let mode = info.st_mode & mode_t(S_IFMT)
        guard mode == mode_t(S_IFDIR) || mode == mode_t(S_IFREG) else { return (nil, 0) }
        return (FileStamp(info: info, mode: mode), 0)
    }

    init?(_ url: URL) {
        guard let stamp = Self.inspect(url).stamp else { return nil }
        self = stamp
    }

    private init(info: stat, mode: mode_t) {
        self.mode = mode
        device = info.st_dev
        inode = info.st_ino
        modified = Date(timeIntervalSince1970: Double(info.st_mtimespec.tv_sec)
                        + Double(info.st_mtimespec.tv_nsec) / 1_000_000_000)
        size = info.st_size
        allocatedSize = Self.diskBytes(info: info)
        owner = info.st_uid
    }

    var isDirectory: Bool { mode == mode_t(S_IFDIR) }
}

/// 在明确的目录中识别候选文件。扫描不会改动磁盘。
struct FileTools: Sendable {
    let home: URL
    let systemApplications: URL
    let systemLibrary: URL
    private var fm: FileManager { .default }
    private let lemonPackets = ["Tencent Lemon_packet.dat", "LemonMonitor_packet.dat", "LemonUpdate_packet.dat"]

    init(home: URL = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true),
         systemApplications: URL = URL(fileURLWithPath: "/Applications", isDirectory: true),
         systemLibrary: URL = URL(fileURLWithPath: "/Library", isDirectory: true)) {
        self.home = home.resolvingSymlinksInPath()
        self.systemApplications = systemApplications.resolvingSymlinksInPath()
        self.systemLibrary = systemLibrary.resolvingSymlinksInPath()
    }

    func installedApps() -> ScanResult<InstalledApp> {
        var result = ScanResult<InstalledApp>()
        let roots = Set([systemApplications.path, home.appendingPathComponent("Applications").path])
        for path in roots {
            let root = URL(fileURLWithPath: path, isDirectory: true)
            for url in children(of: root, inaccessible: &result.inaccessible)
            where !url.lastPathComponent.hasPrefix(".") {
                if let app = application(at: url) {
                    result.values.append(app)
                } else if url.pathExtension.isEmpty, FileStamp(url)?.isDirectory == true {
                    result.values += children(of: url, inaccessible: &result.inaccessible).compactMap(application(at:))
                }
            }
        }
        result.values.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return result
    }

    private static func readPropertyList(at url: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url),
              let object = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any]
        else { return nil }
        return object
    }

    func application(at input: URL) -> InstalledApp? {
        autoreleasepool {
            let url = input.standardizedFileURL
            guard url.pathExtension.lowercased() == "app", isCanonical(url),
                  !url.path.hasPrefix("/System/"), !url.path.contains("/.Trash/"),
                  !url.deletingLastPathComponent().pathComponents.contains(where: {
                      ($0 as NSString).pathExtension.lowercased() == "app"
                  }) else { return nil }

            let contentsDir = url.appendingPathComponent("Contents", isDirectory: true)
            let contentsInfo = contentsDir.appendingPathComponent("Info.plist")
            let isNested = fm.fileExists(atPath: contentsInfo.path)
            let infoURL = isNested ? contentsInfo : url.appendingPathComponent("Info.plist")
            guard let info = Self.readPropertyList(at: infoURL) else { return nil }

            let id = info["CFBundleIdentifier"] as? String ?? ""
            guard id != "local.xtt.serein" else { return nil }

            let pkgType = info["CFBundlePackageType"] as? String
            let execName = info["CFBundleExecutable"] as? String
            let execDir = isNested ? contentsDir.appendingPathComponent("MacOS", isDirectory: true) : url
            let hasExec = execName.map { !$0.isEmpty && fm.fileExists(atPath: execDir.appendingPathComponent($0).path) } ?? false
            guard pkgType == "APPL" || hasExec else { return nil }

            let resDir = isNested ? contentsDir.appendingPathComponent("Resources", isDirectory: true) : url
            var locDict: [String: Any]?
            if let loctable = Self.readPropertyList(at: resDir.appendingPathComponent("InfoPlist.loctable")) {
                let languages = Array(loctable.keys)
                for pref in Bundle.preferredLocalizations(from: languages, forPreferences: Locale.preferredLanguages) {
                    if let dict = loctable[pref] as? [String: Any] {
                        locDict = dict
                        break
                    }
                }
            }
            if locDict == nil, let entries = try? fm.contentsOfDirectory(atPath: resDir.path) {
                let lprojs = entries.compactMap { $0.hasSuffix(".lproj") ? String($0.dropLast(6)) : nil }
                for pref in Bundle.preferredLocalizations(from: lprojs, forPreferences: Locale.preferredLanguages) {
                    if let dict = Self.readPropertyList(at: resDir.appendingPathComponent("\(pref).lproj/InfoPlist.strings")) {
                        locDict = dict
                        break
                    }
                }
            }
            if locDict == nil {
                locDict = Self.readPropertyList(at: resDir.appendingPathComponent("InfoPlist.strings"))
            }

            let name = (locDict?["CFBundleDisplayName"] as? String)
                ?? (info["CFBundleDisplayName"] as? String)
                ?? (locDict?["CFBundleName"] as? String)
                ?? (info["CFBundleName"] as? String)
                ?? url.deletingPathExtension().lastPathComponent
            return InstalledApp(url: url, identifier: id, name: name)
        }
    }

    /// 按主应用和已核验的内嵌组件关联文件，应用数据由用户逐项选择。
    func uninstall(_ app: InstalledApp,
                   shouldCancel: (@Sendable () -> Bool)? = nil,
                   onProgress: (@Sendable (ScanProgress) -> Void)? = nil) -> ScanResult<FileCandidate> {
        var result = ScanResult<FileCandidate>()
        let tracker = ScanProgressTracker(stages: [
            L10n.tr("stage.uninstall.application"),
            L10n.tr("stage.uninstall.caches_logs"),
            L10n.tr("stage.uninstall.data_containers"),
            L10n.tr("stage.uninstall.launch_items")
        ],
                                          onProgress: onProgress)
        guard application(at: app.url)?.identifier == app.identifier else {
            result.inaccessible.insert(app.url.path)
            return result
        }
        tracker.inspecting(app.name)
        let id = app.identifier
        var addedPaths = Set<String>()
        func addUnique(_ url: URL, _ category: ScanCategory, selected: Bool = true,
                       displayName: String? = nil, note: String? = nil,
                       blocked: String? = nil, includeEmpty: Bool = false, administrator: Bool = false) {
            let key = Self.normalizedMatchPath(url.standardizedFileURL.path).lowercased()
            guard addedPaths.insert(key).inserted else { return }
            add(url, category, selected: selected, displayName: displayName, note: note,
                blocked: blocked, includeEmpty: includeEmpty, administrator: administrator,
                to: &result, tracker: tracker)
        }
        addUnique(app.url, .application, displayName: app.name, includeEmpty: true)
        guard result.values.contains(where: { $0.id == app.id }) else {
            result.inaccessible.insert(app.url.path)
            tracker.finish()
            return result
        }
        if shouldCancel?() == true { return result }
        let allAppsResult = installedApps()
        result.inaccessible.formUnion(allAppsResult.inaccessible)
        let allApps = allAppsResult.values
        let idLower = id.lowercased()
        guard id.range(of: #"^[A-Za-z0-9_-]+(?:\.[A-Za-z0-9_-]+)+$"#, options: .regularExpression) != nil,
              !allApps.contains(where: { $0.id != app.id && $0.identifier.lowercased() == idLower }) else {
            tracker.finish()
            return result
        }
        tracker.beginStage(2)
        let libraries = home.appendingPathComponent("Library")
        let otherApps = allApps.filter { $0.id != app.id }
        let otherIDs = Set(otherApps.map(\.identifier))
        let otherIDsLower = Set(otherIDs.map { $0.lowercased() })
        var signingCache: [String: [String: Any]?] = [:]
        func cachedSigning(_ url: URL, strict: Bool = true) -> [String: Any]? {
            let key = "\(strict ? "S" : "B"):\(Self.normalizedMatchPath(url.standardizedFileURL.path))"
            if let existing = signingCache[key] { return existing }
            let value = signingInformation(at: url, strict: strict)
            signingCache.updateValue(value, forKey: key)
            return value
        }
        let helpers = signedHelpers(for: app, cachedSigning: cachedSigning)
        let identifiers = Set([id] + helpers.compactMap(\.bundleIdentifier))
            .filter { !otherIDsLower.contains($0.lowercased()) }
            .sorted()
        var otherDeclaredGroups = Set<String>()
        for other in otherApps {
            if let info = cachedSigning(other.url, strict: false),
               let entitlements = info[kSecCodeInfoEntitlementsDict as String] as? [String: Any],
               let declared = entitlements["com.apple.security.application-groups"] as? [String] {
                otherDeclaredGroups.formUnion(declared.map { $0.lowercased() })
            }
            for otherHelperURL in embeddedBundleURLs(in: other.url) {
                if let hInfo = cachedSigning(otherHelperURL, strict: false),
                   let hEnt = hInfo[kSecCodeInfoEntitlementsDict as String] as? [String: Any],
                   let hDeclared = hEnt["com.apple.security.application-groups"] as? [String] {
                    otherDeclaredGroups.formUnion(hDeclared.map { $0.lowercased() })
                }
            }
        }
        let groupIDs = verifiedAppGroups(for: app, helpers: helpers, otherIDsLower: otherIDsLower,
                                         otherDeclaredGroupsLower: otherDeclaredGroups, cachedSigning: cachedSigning)

        let cacheLogRules: [(String, ScanCategory, Bool)] = [
            ("Caches/%@", .appCache, true),
            ("Logs/%@", .appLogs, true),
            ("Saved Application State/%@.savedState", .windowState, true)
        ]
        for identifier in identifiers {
            if shouldCancel?() == true { return result }
            for (pattern, category, selected) in cacheLogRules {
                let path = String(format: pattern, identifier)
                addUnique(libraries.appendingPathComponent(path), category, selected: selected, includeEmpty: true)
            }
            if home.path == NSHomeDirectory() {
                for key in [_CS_DARWIN_USER_CACHE_DIR, _CS_DARWIN_USER_TEMP_DIR] {
                    var location = [CChar](repeating: 0, count: Int(PATH_MAX))
                    if confstr(key, &location, location.count) > 0 {
                        let root = URL(fileURLWithPath: String(cString: location)).resolvingSymlinksInPath()
                        addUnique(root.appendingPathComponent(identifier), .appCache, includeEmpty: true)
                    }
                }
            }
        }
        // Vendor/Product 缓存目录（如 Google/Chrome）
        if let vp = vendorProduct(for: id),
           !otherApps.contains(where: { Self.isSameOrChildBundle($0.identifier, of: vp.fullID) }) {
            for candidate in matchingVendorProduct(vendor: vp.vendor, product: vp.product,
                                                   in: libraries.appendingPathComponent("Caches"),
                                                   inaccessible: &result.inaccessible) {
                addUnique(candidate, .appCache, selected: true)
            }
        }
        if shouldCancel?() == true { return result }

        tracker.beginStage(3)
        let dataRules: [(String, ScanCategory, Bool)] = [
            ("Preferences/%@.plist", .preferences, false),
            ("Application Support/%@", .appData, false),
            ("HTTPStorages/%@", .appWebData, false),
            ("HTTPStorages/%@.binarycookies", .appWebData, false),
            ("Cookies/%@.binarycookies", .appWebData, false),
            ("WebKit/%@", .appWebData, false),
            ("Containers/%@", .appContainers, false),
            ("Application Scripts/%@", .appContainers, false)
        ]
        let byHostDir = libraries.appendingPathComponent("Preferences/ByHost")
        let byHostEntries = children(of: byHostDir, inaccessible: &result.inaccessible)
        let existingPaths = { (path: String) -> [URL] in
            self.children(of: libraries.appendingPathComponent(path), inaccessible: &result.inaccessible)
        }
        let appSupportEntries = existingPaths("Application Support")
        let prefEntries = existingPaths("Preferences")
        let cacheEntries = existingPaths("Caches")
        let logEntries = existingPaths("Logs")
        let httpEntries = existingPaths("HTTPStorages")
        let webkitEntries = existingPaths("WebKit")
        let containerEntries = existingPaths("Containers")
        let groupEntries = existingPaths("Group Containers")
        let scriptEntries = existingPaths("Application Scripts")

        for identifier in identifiers {
            if shouldCancel?() == true { return result }
            for (pattern, category, selected) in dataRules {
                let path = String(format: pattern, identifier)
                addUnique(libraries.appendingPathComponent(path), category, selected: selected, includeEmpty: true)
            }
            let escapedID = NSRegularExpression.escapedPattern(for: identifier)
            let byHostPattern = "^\(escapedID)\\.(?:[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}|[0-9A-Fa-f]{12})\\.plist$"
            for url in byHostEntries where url.lastPathComponent.range(of: byHostPattern, options: .regularExpression) != nil {
                if shouldCancel?() == true { return result }
                addUnique(url, .preferences, selected: false)
            }
        }
        // 同 Bundle ID 的精确点分下级组件（如 com.tencent.meeting.UpdateServer），排除其他已安装应用。
        if id.split(separator: ".").count >= 3 {
            let dotPrefixLower = idLower + "."
            let isClaimedByOther: (String) -> Bool = { stem in
                otherIDs.contains { Self.isSameOrChildBundle(stem, of: $0) }
            }
            let subChecks: [([URL], ScanCategory, [String], Bool)] = [
                (appSupportEntries, .appData, [], false),
                (cacheEntries, .appCache, [], false),
                (logEntries, .appLogs, [], false),
                (httpEntries, .appWebData, [".binarycookies"], false),
                (webkitEntries, .appWebData, [], false),
                (containerEntries, .appContainers, [], false),
                (scriptEntries, .appContainers, [], false),
                (prefEntries, .preferences, [".plist"], true)
            ]
            for (entries, category, stripSuffixes, requireSuffix) in subChecks {
                for url in entries {
                    var stem = url.lastPathComponent
                    if let suffix = stripSuffixes.first(where: { stem.lowercased().hasSuffix($0.lowercased()) }) {
                        stem = String(stem.dropLast(suffix.count))
                    } else if requireSuffix {
                        continue
                    }
                    guard stem.lowercased().hasPrefix(dotPrefixLower), !isClaimedByOther(stem) else { continue }
                    addUnique(url, category, selected: false, includeEmpty: category == .appContainers)
                }
            }
        }
        // 应用自身声明的 App Group 容器、脚本与偏好文件。
        for groupID in groupIDs {
            if shouldCancel?() == true { return result }
            addUnique(libraries.appendingPathComponent("Group Containers/\(groupID)"), .appContainers, selected: false, includeEmpty: true)
            addUnique(libraries.appendingPathComponent("Application Scripts/\(groupID)"), .appContainers, selected: false, includeEmpty: true)
            addUnique(libraries.appendingPathComponent("Preferences/\(groupID).plist"), .preferences, selected: false)
        }
        // 按精确 group.<id> 或 <10位TeamID>.<id> 兜底（覆盖重签名或不同 Team ID 签名的 App Group，如 Paste / 腾讯会议）。
        let escapedMainID = NSRegularExpression.escapedPattern(for: id)
        let exactGroupPattern = "^(?:group\\.\(escapedMainID)|[A-Z0-9]{10}\\.\(escapedMainID))$"
        for (entries, category, isPlist) in [
            (groupEntries, ScanCategory.appContainers, false),
            (scriptEntries, ScanCategory.appContainers, false),
            (prefEntries, ScanCategory.preferences, true)
        ] {
            for url in entries {
                let raw = url.lastPathComponent
                let stem = isPlist ? (raw.lowercased().hasSuffix(".plist") ? String(raw.dropLast(6)) : "") : raw
                let stemLower = stem.lowercased()
                guard !stem.isEmpty, stem.range(of: exactGroupPattern, options: [.regularExpression, .caseInsensitive]) != nil,
                      !otherIDsLower.contains(stemLower), !otherDeclaredGroups.contains(stemLower) else { continue }
                addUnique(url, category, selected: false, includeEmpty: !isPlist)
            }
        }
        // Vendor/Product 数据目录（如 Application Support/Google/Chrome），始终默认不选中。
        if let vp = vendorProduct(for: id),
           !otherApps.contains(where: { Self.isSameOrChildBundle($0.identifier, of: vp.fullID) }) {
            for candidate in matchingVendorProduct(vendor: vp.vendor, product: vp.product,
                                                   in: libraries.appendingPathComponent("Application Support"),
                                                   inaccessible: &result.inaccessible) {
                addUnique(candidate, .appData, selected: false)
            }
        }
        // 精确应用名数据/缓存目录（如 Application Support/Paste、Caches/Codex），含 CFBundleAlternateNames，仅当名称具辨识度且唯一时纳入。
        var otherNames = Set<String>()
        for other in otherApps {
            otherNames.insert(other.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
            otherNames.insert(other.url.deletingPathExtension().lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
            let otherInfo = Self.bundleMetadata(at: other.url)?.info
            if let display = otherInfo?["CFBundleDisplayName"] as? String {
                otherNames.insert(display.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
            }
            if let bn = otherInfo?["CFBundleName"] as? String {
                otherNames.insert(bn.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
            }
            for alt in (otherInfo?["CFBundleAlternateNames"] as? [String]) ?? [] {
                otherNames.insert(alt.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
            }
        }
        let mainMeta = Self.bundleMetadata(at: app.url)
        let mainInfo = mainMeta?.info
        let rawDisplayName = mainInfo?["CFBundleDisplayName"] as? String
        let rawBundleName = mainInfo?["CFBundleName"] as? String
        let bundleStem = app.url.deletingPathExtension().lastPathComponent
        let altNames = (mainInfo?["CFBundleAlternateNames"] as? [String]) ?? []
        let candidateNames = Set(([app.name, rawDisplayName, rawBundleName, bundleStem].compactMap { $0 } + altNames)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) })
            .filter { Self.isSpecificAppFolderName($0) && !otherNames.contains($0.lowercased()) }
        let skippedCacheVendors: Set<String> = [
            "google", "firefox", "mozilla", "codex", "com.google.antigravity",
            "com.google.googleupdater", "pip", "org.swift.swiftpm", "homebrew",
            "com.apple.safari", "espressif", "geoservices", "wetype",
            "cloudkit", "familycircled", "gamekit"
        ]
        let skippedAppSupportVendors: Set<String> = [
            "crashreporter", "addressbook", "mobilesync", "clouddocs",
            "callhistorydb", "callhistorytransactions", "differentialprivacy",
            "facetime", "fileprovider", "knowledge", "microsoft edge",
            "google", "apple", "microsoft", "adobe", "mozilla", "firefox",
            "claude", "antigravity", "codex", "微信开发者工具"
        ]
        let skippedTopLevelCaches: Set<String> = [
            "cloudkit", "familycircled", "gamekit", "geoservices", "homebrew",
            "pip", "espressif", "wetype", "org.swift.swiftpm", "com.google.googleupdater",
            "google", "mozilla"
        ]
        let skippedTopLevelAppSupport: Set<String> = [
            "crashreporter", "addressbook", "mobilesync", "clouddocs",
            "callhistorydb", "callhistorytransactions", "differentialprivacy",
            "facetime", "fileprovider", "knowledge"
        ]
        var ignoredVendorInaccessible = Set<String>()
        for folderName in candidateNames {
            let folderLower = folderName.lowercased()
            if !folderLower.hasPrefix("com.apple."),
               !Self.isSharedUpdaterBundleID(folderName),
               !skippedTopLevelAppSupport.contains(folderLower) {
                for url in appSupportEntries where url.lastPathComponent.caseInsensitiveCompare(folderName) == .orderedSame {
                    addUnique(url, .appData, selected: false)
                }
            }
            if !folderLower.hasPrefix("com.apple."),
               !Self.isSharedUpdaterBundleID(folderName),
               !folderLower.hasSuffix(".shipit"),
               !skippedTopLevelCaches.contains(folderLower) {
                for url in cacheEntries where url.lastPathComponent.caseInsensitiveCompare(folderName) == .orderedSame {
                    addUnique(url, .appCache, selected: true)
                }
            }
            if folderName.count >= 8 || folderName.contains(" ") {
                for vendorDir in cacheEntries {
                    let vName = vendorDir.lastPathComponent
                    let vLower = vName.lowercased()
                    guard vLower != idLower,
                          !otherIDs.contains(where: { Self.isSameOrChildBundle(vName, of: $0) }),
                          !vName.hasPrefix("."), !vLower.hasPrefix("com.apple."),
                          !skippedCacheVendors.contains(vLower),
                          !Self.isSharedUpdaterBundleID(vName),
                          !vLower.hasSuffix(".shipit"),
                          !otherNames.contains(vLower),
                          isCanonical(vendorDir), FileStamp(vendorDir)?.isDirectory == true else { continue }
                    for child in children(of: vendorDir, inaccessible: &ignoredVendorInaccessible)
                    where child.lastPathComponent.caseInsensitiveCompare(folderName) == .orderedSame {
                        addUnique(child, .appCache, selected: true)
                    }
                }
                for vendorDir in appSupportEntries {
                    let vName = vendorDir.lastPathComponent
                    let vLower = vName.lowercased()
                    guard vLower != idLower,
                          !otherIDs.contains(where: { Self.isSameOrChildBundle(vName, of: $0) }),
                          !vName.hasPrefix("."), !vLower.hasPrefix("com.apple."),
                          !skippedAppSupportVendors.contains(vLower),
                          !Self.isSharedUpdaterBundleID(vName),
                          !otherNames.contains(vLower),
                          isCanonical(vendorDir), FileStamp(vendorDir)?.isDirectory == true else { continue }
                    for child in children(of: vendorDir, inaccessible: &ignoredVendorInaccessible)
                    where child.lastPathComponent.caseInsensitiveCompare(folderName) == .orderedSame {
                        addUnique(child, .appData, selected: false)
                    }
                }
            }
        }
        // 崩溃报告历史记录（精确匹配主程序可执行文件名 + _<UUID>.plist，避免通用 Helper 误撞）
        let mainExec = mainMeta?.executableURL?.lastPathComponent
        let crashExecNames = Set(([mainExec].compactMap { $0 } + helpers.compactMap { $0.executableURL?.lastPathComponent })
            .filter { Self.isSpecificExecutableName($0) })
        if !crashExecNames.isEmpty {
            let crashDir = libraries.appendingPathComponent("Application Support/CrashReporter")
            for url in children(of: crashDir, inaccessible: &result.inaccessible) {
                let fileName = url.lastPathComponent
                for exec in crashExecNames {
                    let escaped = NSRegularExpression.escapedPattern(for: exec)
                    let pattern = "^\(escaped)_[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}\\.plist$"
                    if fileName.range(of: pattern, options: .regularExpression) != nil {
                        let isMain = (exec == mainExec)
                        addUnique(url, .appLogs, selected: isMain)
                        break
                    }
                }
            }
        }
        if shouldCancel?() == true { return result }

        tracker.beginStage(4)
        for agent in uninstallLaunchAgents(for: app, helpers: helpers, otherIDs: otherIDs, inaccessible: &result.inaccessible) {
            if shouldCancel?() == true { return result }
            addUnique(agent.url, .appLaunchItems)
        }
        // 仅提示系统级启动项（只读阻塞，避免误删系统组件或误导用户以为已全部清除）
        for sysAgent in systemLaunchItems(for: app, helpers: helpers, otherIDs: otherIDs, inaccessible: &result.inaccessible) {
            if shouldCancel?() == true { return result }
            addUnique(sysAgent, .appLaunchItems, selected: false,
                      note: L10n.tr("uninstall.note.system_launch"),
                      blocked: L10n.tr("uninstall.blocked.system_launch"), includeEmpty: true)
        }
        if id == "com.tencent.Lemon",
           (cachedSigning(app.url, strict: true)?[kSecCodeInfoTeamIdentifier as String] as? String) == "88L2Q4487U" {
            for name in ["Tencent Lemon"] + helpers.compactMap({ $0.executableURL?.lastPathComponent }) {
                addUnique(libraries.appendingPathComponent("Logs/\(name).log"), .appLogs)
            }
            for name in lemonPackets {
                addUnique(libraries.appendingPathComponent("Preferences/\(name)"), .preferences,
                          selected: false, includeEmpty: true)
            }
        }
        if shouldCancel?() == true { return result }
        tracker.finish()
        return result
    }

    private func signingInformation(at url: URL, strict: Bool = true) -> [String: Any]? {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code else { return nil }
        let flags: SecCSFlags = strict
            ? SecCSFlags(rawValue: UInt32(kSecCSStrictValidate))
            : SecCSFlags(rawValue: UInt32(kSecCSBasicValidateOnly | kSecCSDoNotValidateResources))
        guard SecStaticCodeCheckValidity(code, flags, nil) == errSecSuccess else { return nil }
        var information: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: UInt32(kSecCSSigningInformation)),
                                            &information) == errSecSuccess else { return nil }
        return information as? [String: Any]
    }

    private func verifiedAppGroups(for app: InstalledApp, helpers: [SignedHelper], otherIDsLower: Set<String>,
                                   otherDeclaredGroupsLower: Set<String>,
                                   cachedSigning: ((URL, Bool) -> [String: Any]?)? = nil) -> [String] {
        let lookup = cachedSigning ?? { self.signingInformation(at: $0, strict: $1) }
        let mainInfo = lookup(app.url, true)
        guard let mainInfo,
              (mainInfo[kSecCodeInfoTeamIdentifier as String] as? String) != nil else { return [] }
        var groups = Set<String>()
        let bundleInfos: [[String: Any]?] = [mainInfo] + helpers.map { lookup($0.bundleURL, true) }
        for info in bundleInfos {
            guard let info,
                  let entitlements = info[kSecCodeInfoEntitlementsDict as String] as? [String: Any],
                  let declared = entitlements["com.apple.security.application-groups"] as? [String] else { continue }
            for group in declared {
                let lower = group.lowercased()
                guard group.range(of: #"^[A-Za-z0-9_.-]+$"#, options: .regularExpression) != nil,
                      !otherIDsLower.contains(lower),
                      !otherDeclaredGroupsLower.contains(lower),
                      !Self.isGenericVendorGroup(group, for: app.identifier) else { continue }
                groups.insert(group)
            }
        }
        return groups.sorted()
    }

    /// 排除厂商级共享组（如 FN2V63AD2J.com.tencent 对 com.tencent.qq），避免误删多应用共享数据。
    static func isGenericVendorGroup(_ group: String, for bundleID: String) -> Bool {
        let stripped: String
        if let range = group.range(of: #"^(?:[A-Z0-9]{10}|group)\."#, options: [.regularExpression, .caseInsensitive]) {
            stripped = String(group[range.upperBound...])
        } else {
            stripped = group
        }
        let s = stripped.lowercased()
        let b = bundleID.lowercased()
        return b != s && b.hasPrefix(s + ".")
    }

    private static func isSameOrChildBundle(_ candidate: String, of target: String) -> Bool {
        let c = candidate.lowercased()
        let t = target.lowercased()
        return c == t || c.hasPrefix(t + ".")
    }

    private static func isSharedUpdaterBundleID(_ id: String) -> Bool {
        let low = id.lowercased()
        return low == "com.google.googleupdater"
            || low.hasPrefix("com.google.googleupdater.")
            || low == "com.google.keystone"
            || low.hasPrefix("com.google.keystone.")
            || low.hasPrefix("com.microsoft.autoupdate")
            || low.hasPrefix("org.sparkle-project.")
    }

    private func vendorProduct(for bundleID: String) -> (fullID: String, vendor: String, product: String)? {
        let parts = bundleID.split(separator: ".").map(String.init)
        guard parts.count == 3, ["com", "org", "net", "io", "dev", "app"].contains(parts[0].lowercased()),
              parts[1].count >= 3, parts[2].count >= 3,
              !["apple", "local", "example"].contains(parts[1].lowercased()) else { return nil }
        return (bundleID, parts[1], parts[2])
    }

    private func matchingVendorProduct(vendor: String, product: String, in root: URL,
                                       inaccessible: inout Set<String>) -> [URL] {
        let vendorDirs = children(of: root, inaccessible: &inaccessible)
            .filter { $0.lastPathComponent.caseInsensitiveCompare(vendor) == .orderedSame }
        return vendorDirs.flatMap { dir in
            children(of: dir, inaccessible: &inaccessible)
                .filter { $0.lastPathComponent.caseInsensitiveCompare(product) == .orderedSame }
        }
    }

    private static func isSpecificAppFolderName(_ name: String) -> Bool {
        guard name.count >= 4, !name.contains("/"), !name.contains(".."), !name.hasPrefix(".") else { return false }
        let generic: Set<String> = [
            "app", "apps", "client", "desktop", "helper", "launcher", "music", "notes", "mail", "photos",
            "files", "sync", "cloud", "reader", "video", "player", "browser", "store", "tools", "utility",
            "agent", "google", "microsoft", "apple", "adobe", "tencent", "baidu", "alibaba",
            "electron", "code", "server", "update", "updater", "system", "shared", "common", "main",
            "start", "service", "daemon", "runtime", "studio", "online", "editor", "viewer", "manager", "worker"
        ]
        return !generic.contains(name.lowercased())
    }

    private static func isSpecificExecutableName(_ name: String) -> Bool {
        guard name.count >= 4, !name.contains("/") else { return false }
        let generic: Set<String> = [
            "helper", "electron", "node", "python", "python3", "java", "main", "agent", "server",
            "daemon", "updater", "chrome_crashpad_handler", "crashpad_handler", "renderer", "launcher"
        ]
        return !generic.contains(name.lowercased())
    }

    private struct SignedHelper {
        let bundleURL: URL
        let bundleIdentifier: String
        let executableURL: URL?
    }

    private static func bundleMetadata(at url: URL) -> (info: [String: Any], bundleIdentifier: String?, executableURL: URL?)? {
        let contentsDir = url.appendingPathComponent("Contents", isDirectory: true)
        let contentsInfo = contentsDir.appendingPathComponent("Info.plist")
        let fm = FileManager.default
        let isNested = fm.fileExists(atPath: contentsInfo.path)
        let infoURL = isNested ? contentsInfo : url.appendingPathComponent("Info.plist")
        guard let info = readPropertyList(at: infoURL) else { return nil }
        let bundleID = info["CFBundleIdentifier"] as? String
        let execName = info["CFBundleExecutable"] as? String
        let execDir = isNested ? contentsDir.appendingPathComponent("MacOS", isDirectory: true) : url
        let execURL = execName.flatMap { !$0.isEmpty ? execDir.appendingPathComponent($0).standardizedFileURL : nil }
        return (info, bundleID, execURL)
    }

    private func embeddedBundleURLs(in root: URL) -> [URL] {
        let exts: Set<String> = ["app", "appex", "xpc"]
        var visited = Set<String>()
        var urls: [URL] = []
        func handleFramework(_ url: URL, depth: Int) {
            let versionsDir = url.appendingPathComponent("Versions")
            let versions = (try? fm.contentsOfDirectory(at: versionsDir, includingPropertiesForKeys: nil)) ?? [url]
            for version in versions where version.lastPathComponent != "Current" && isCanonical(version) {
                for direct in (try? fm.contentsOfDirectory(at: version, includingPropertiesForKeys: nil)) ?? [] {
                    let directExt = direct.pathExtension.lowercased()
                    if exts.contains(directExt) && isCanonical(direct),
                       visited.insert(direct.standardizedFileURL.path).inserted {
                        urls.append(direct)
                        if directExt == "app" { scan(bundleRoot: direct, depth: depth + 1) }
                    }
                }
                for sub in ["Frameworks", "Helpers", "PlugIns", "XPCServices", "Resources"] {
                    let subDir = version.appendingPathComponent(sub)
                    for nested in (try? fm.contentsOfDirectory(at: subDir, includingPropertiesForKeys: nil)) ?? [] {
                        let nestedExt = nested.pathExtension.lowercased()
                        if exts.contains(nestedExt) && isCanonical(nested),
                           visited.insert(nested.standardizedFileURL.path).inserted {
                            urls.append(nested)
                            if nestedExt == "app" { scan(bundleRoot: nested, depth: depth + 1) }
                        }
                    }
                }
            }
        }
        func scanResources(_ dir: URL, resourceDepth: Int, bundleDepth: Int) {
            guard resourceDepth <= 2, isCanonical(dir) else { return }
            for entry in (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [] {
                let ext = entry.pathExtension.lowercased()
                let name = entry.lastPathComponent
                if exts.contains(ext) && isCanonical(entry) {
                    if visited.insert(entry.standardizedFileURL.path).inserted {
                        urls.append(entry)
                        if ext == "app" { scan(bundleRoot: entry, depth: bundleDepth + 1) }
                    }
                } else if ext == "framework" && isCanonical(entry) {
                    handleFramework(entry, depth: bundleDepth)
                } else if ext != "lproj", name != "node_modules", isCanonical(entry),
                          FileStamp(entry)?.isDirectory == true {
                    scanResources(entry, resourceDepth: resourceDepth + 1, bundleDepth: bundleDepth)
                }
            }
        }
        func scan(bundleRoot: URL, depth: Int) {
            guard depth <= 3 else { return }
            let subRoots = [
                "Contents/Library/LoginItems",
                "Contents/Frameworks",
                "Contents/Helpers",
                "Contents/PlugIns",
                "Contents/XPCServices",
                "Contents/MacOS",
                "Contents/SharedSupport"
            ]
            for path in subRoots {
                let dir = bundleRoot.appendingPathComponent(path)
                for url in (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [] {
                    let ext = url.pathExtension.lowercased()
                    if exts.contains(ext) && isCanonical(url) {
                        if visited.insert(url.standardizedFileURL.path).inserted {
                            urls.append(url)
                            if ext == "app" { scan(bundleRoot: url, depth: depth + 1) }
                        }
                    } else if ext == "framework" && isCanonical(url) {
                        handleFramework(url, depth: depth)
                    }
                }
            }
            scanResources(bundleRoot.appendingPathComponent("Contents/Resources"), resourceDepth: 0, bundleDepth: depth)
        }
        scan(bundleRoot: root, depth: 0)
        return urls
    }

    private func signedHelpers(for app: InstalledApp,
                               cachedSigning: ((URL, Bool) -> [String: Any]?)? = nil) -> [SignedHelper] {
        let lookup = cachedSigning ?? { self.signingInformation(at: $0, strict: $1) }
        let urls = embeddedBundleURLs(in: app.url)
        guard !urls.isEmpty else { return [] }
        let strictTeam = lookup(app.url, true)?[kSecCodeInfoTeamIdentifier as String] as? String
        // 若主应用严格校验失败但基础签章含 Team ID（如资源被改动），仍强制按该 Team ID 核验子组件；纯未签名/临时签名应用允许继续扫描。
        let team = strictTeam ?? (lookup(app.url, false)?[kSecCodeInfoTeamIdentifier as String] as? String)
        return urls.compactMap { url in
            guard let meta = Self.bundleMetadata(at: url), let identifier = meta.bundleIdentifier,
                  identifier.range(of: #"^[A-Za-z0-9_-]+(?:\.[A-Za-z0-9_-]+)+$"#, options: .regularExpression) != nil,
                  !Self.isSharedUpdaterBundleID(identifier),
                  let executable = meta.executableURL, isCanonical(executable),
                  Self.normalizedMatchPath(executable.path).hasPrefix(Self.normalizedMatchPath(url.path) + "/") else { return nil }
            if let team {
                guard (lookup(url, true)?[kSecCodeInfoTeamIdentifier as String] as? String) == team else { return nil }
            }
            return SignedHelper(bundleURL: url, bundleIdentifier: identifier, executableURL: executable)
        }
    }

    private struct UninstallLaunchAgent {
        let url: URL
        let label: String
        let program: String
    }

    private func uninstallLaunchAgents(for app: InstalledApp, helpers: [SignedHelper],
                                       otherIDs: Set<String>,
                                       inaccessible: inout Set<String>) -> [UninstallLaunchAgent] {
        let executables = Set(uninstallExecutables(for: app, helpers: helpers))
        let appPath = Self.normalizedMatchPath(app.url.standardizedFileURL.path)
        let appPrefix = appPath + "/"
        return children(of: home.appendingPathComponent("Library/LaunchAgents"), inaccessible: &inaccessible)
            .compactMap { url in
                guard let stamp = FileStamp(url), !stamp.isDirectory, stamp.size <= 1_048_576,
                      isCanonical(url),
                      url.pathExtension.lowercased() == "plist" || url.lastPathComponent.lowercased().hasSuffix(".plist.disabled"),
                      let data = try? Data(contentsOf: url),
                      let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                      let label = plist["Label"] as? String,
                      label.range(of: #"^[A-Za-z0-9_.-]+$"#, options: .regularExpression) != nil,
                      !Self.isSharedUpdaterBundleID(label) else { return nil }
                let args = plist["ProgramArguments"] as? [String] ?? []
                let explicitProgram = plist["Program"] as? String
                let rawProgram = explicitProgram ?? args.first
                let normProgram = rawProgram.map { Self.normalizedProgramPath($0) }
                let matchedOpenTarget = Self.extractOpenTarget(program: explicitProgram, args: args)
                let associated = Self.associatedBundleIdentifiers(in: plist)
                let associatedLower = associated.map { $0.lowercased() }
                let sharedAssociated = associatedLower.contains { assoc in
                    Self.isSharedUpdaterBundleID(assoc)
                        || otherIDs.contains { Self.isSameOrChildBundle(assoc, of: $0) }
                }
                guard !sharedAssociated else { return nil }
                if let rawProgram, let normProgram, executables.contains(normProgram) {
                    return UninstallLaunchAgent(url: url, label: label, program: rawProgram)
                }
                if let target = matchedOpenTarget,
                   target == appPath || target.hasPrefix(appPrefix) || executables.contains(target) {
                    let resolvedProgram = (rawProgram == "open") ? "/usr/bin/open" : (rawProgram ?? target)
                    return UninstallLaunchAgent(url: url, label: label, program: resolvedProgram)
                }
                if associatedLower.contains(app.identifier.lowercased()),
                   let rawProgram {
                    let resolvedProgram = (rawProgram == "open") ? "/usr/bin/open" : rawProgram
                    return UninstallLaunchAgent(url: url, label: label, program: resolvedProgram)
                }
                return nil
            }
    }

    private func systemLaunchItems(for app: InstalledApp, helpers: [SignedHelper],
                                   otherIDs: Set<String>,
                                   inaccessible: inout Set<String>) -> [URL] {
        let executables = Set(uninstallExecutables(for: app, helpers: helpers))
        let appPath = Self.normalizedMatchPath(app.url.standardizedFileURL.path)
        let appPrefix = appPath + "/"
        var found: [URL] = []
        for sub in ["LaunchAgents", "LaunchDaemons"] {
            for url in children(of: systemLibrary.appendingPathComponent(sub), inaccessible: &inaccessible) {
                guard let stamp = FileStamp(url), !stamp.isDirectory, stamp.size <= 1_048_576,
                      isCanonical(url), url.pathExtension.lowercased() == "plist",
                      let data = try? Data(contentsOf: url),
                      let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { continue }
                let args = plist["ProgramArguments"] as? [String] ?? []
                let explicitProgram = plist["Program"] as? String
                let rawProgram = Self.normalizedProgramPath(explicitProgram ?? args.first ?? "")
                let openTarget = Self.extractOpenTarget(program: explicitProgram, args: args) ?? ""
                let associated = Self.associatedBundleIdentifiers(in: plist)
                let associatedLower = associated.map { $0.lowercased() }
                let label = (plist["Label"] as? String) ?? ""
                guard !Self.isSharedUpdaterBundleID(label),
                      !associatedLower.contains(where: { Self.isSharedUpdaterBundleID($0) }) else { continue }
                let claimedByOther = associatedLower.contains { assoc in
                    otherIDs.contains { Self.isSameOrChildBundle(assoc, of: $0) }
                } || otherIDs.contains(where: { Self.isSameOrChildBundle(label, of: $0) })
                guard !claimedByOther else { continue }
                let matchesExec = executables.contains(rawProgram) || openTarget == appPath || openTarget.hasPrefix(appPrefix)
                let matchesID = associatedLower.contains(app.identifier.lowercased()) || Self.isSameOrChildBundle(label, of: app.identifier)
                if matchesExec || matchesID {
                    found.append(url)
                }
            }
        }
        return found
    }

    private static func associatedBundleIdentifiers(in plist: [String: Any]) -> [String] {
        if let single = plist["AssociatedBundleIdentifiers"] as? String { return [single] }
        return (plist["AssociatedBundleIdentifiers"] as? [String]) ?? []
    }

    private static func normalizedProgramPath(_ raw: String) -> String {
        guard !raw.isEmpty else { return "" }
        let path = raw.hasPrefix("/") ? URL(fileURLWithPath: raw).standardizedFileURL.path : raw
        return normalizedMatchPath(path)
    }

    private static func extractOpenTarget(program: String?, args: [String]) -> String? {
        guard let effective = program ?? args.first,
              effective == "/usr/bin/open" || effective == "open" else { return nil }
        let openArgs = Array(args.dropFirst().prefix { $0 != "--args" })
        guard let idx = openArgs.firstIndex(of: "-a"), openArgs.indices.contains(idx + 1),
              openArgs[idx + 1].hasPrefix("/") else { return nil }
        return normalizedMatchPath(URL(fileURLWithPath: openArgs[idx + 1]).standardizedFileURL.path)
    }

    private func uninstallExecutables(for app: InstalledApp, helpers: [SignedHelper]) -> [String] {
        let appPrefix = Self.normalizedMatchPath(app.url.standardizedFileURL.path) + "/"
        return (helpers.compactMap(\.executableURL) + [Self.bundleMetadata(at: app.url)?.executableURL].compactMap { $0 })
            .filter { isCanonical($0) && Self.normalizedMatchPath($0.path).hasPrefix(appPrefix) }
            .map { Self.normalizedMatchPath($0.path) }
    }

    /// 扫描可重建的缓存、编译文件、日志和经内容验证的副本。
    func scanJunk(includeInstallers: Bool = false,
                  shouldCancel: (@Sendable () -> Bool)? = nil,
                  onProgress: (@Sendable (ScanProgress) -> Void)? = nil) -> ScanResult<FileCandidate> {
        var result = ScanResult<FileCandidate>()
        var stages: [String] = [
            ScanCategory.webCache.title,
            ScanCategory.appCache.title,
            ScanCategory.devDownloadCache.title,
            ScanCategory.gradleCache.title,
            ScanCategory.gradleDist.title,
            ScanCategory.steamCache.title,
            ScanCategory.oldDiagnostics.title,
            ScanCategory.rotatedLogs.title,
            ScanCategory.xcodeIntermediates.title,
            ScanCategory.xcodeDeviceSupport.title,
            ScanCategory.simulators.title
        ]
        if includeInstallers {
            stages.append(ScanCategory.downloadedInstallers.title)
        }
        let tracker = ScanProgressTracker(stages: stages, onProgress: onProgress)
        let library = home.appendingPathComponent("Library")
        let now = Date()
        let day: TimeInterval = 86_400
        let cacheRoot = library.appendingPathComponent("Caches")
        let browserCaches = [
            "Google/Chrome/*/Cache", "Google/Chrome/*/Code Cache",
            "Google/Chrome-headless",
            "Firefox/Profiles/*/cache2", "Firefox/Profiles/*/startupCache", "Firefox/Profiles/*/safebrowsing",
            "Codex/*/Cache", "Codex/*/Code Cache",
            "Codex/*/Partitions/*/Cache", "Codex/*/Partitions/*/Code Cache",
            "com.google.antigravity/*/Cache", "com.google.antigravity/*/Code Cache",
            "com.apple.Safari/WebKitCache"
        ]
        for pattern in browserCaches {
            if shouldCancel?() == true { return result }
            for url in matching(pattern, in: cacheRoot, inaccessible: &result.inaccessible) {
                if shouldCancel?() == true { return result }
                let label = browserCacheDisplayName(for: url, cacheRoot: cacheRoot)
                tracker.inspecting(label)
                add(url, .webCache, selected: true, displayName: label, to: &result, tracker: tracker)
            }
        }
        let appSupportRoot = library.appendingPathComponent("Application Support")
        let dawnCache = L10n.tr("junk.suffix.dawn")
        let shaderCache = L10n.tr("junk.suffix.shader")
        let gpuCache = L10n.tr("junk.suffix.gpu")
        let webGPUCache = L10n.tr("junk.suffix.webgpu")
        let dawnShaderCache = L10n.tr("junk.suffix.dawn_shader")
        let swCache = L10n.tr("junk.suffix.sw")
        let swNote = L10n.tr("junk.note.service_worker")
        let wechatName = L10n.tr("junk.app.wechat_devtools")
        let embeddedWebCaches: [(String, String, Bool, String?)] = [
            ("Google/Chrome/GraphiteDawnCache", "Chrome · \(dawnCache)", true, nil),
            ("Google/Chrome/GrShaderCache", "Chrome · \(shaderCache)", true, nil),
            ("Google/Chrome/*/GPUCache", "Chrome · \(gpuCache)", true, nil),
            ("Google/Chrome/*/DawnWebGPUCache", "Chrome · \(webGPUCache)", true, nil),
            ("Google/Chrome/*/DawnGraphiteCache", "Chrome · \(dawnShaderCache)", true, nil),
            ("Google/Chrome/*/Service Worker/CacheStorage", "Chrome · \(swCache)", false, swNote),
            ("Claude/Cache.noindex", "Claude · Cache", true, nil),
            ("Claude/Code Cache", "Claude · Code Cache", true, nil),
            ("Claude/GraphiteDawnCache", "Claude · \(dawnCache)", true, nil),
            ("Claude/DawnGraphiteCache", "Claude · \(dawnShaderCache)", true, nil),
            ("Claude/DawnWebGPUCache", "Claude · \(webGPUCache)", true, nil),
            ("Claude/GPUCache", "Claude · \(gpuCache)", true, nil),
            ("Claude-3p/GraphiteDawnCache", "Claude-3p · \(dawnCache)", true, nil),
            ("Claude-3p/Code Cache", "Claude-3p · Code Cache", true, nil),
            ("Claude-3p/GPUCache", "Claude-3p · \(gpuCache)", true, nil),
            ("Claude/Partitions/*/Cache.noindex", L10n.tr("junk.label.partition", "Claude", "Cache"), true, nil),
            ("Claude/Partitions/*/Code Cache.noindex", L10n.tr("junk.label.partition", "Claude", "Code Cache"), true, nil),
            ("Claude/Partitions/*/GPUCache", L10n.tr("junk.label.partition", "Claude", gpuCache), true, nil),
            ("Claude/Partitions/*/DawnGraphiteCache", L10n.tr("junk.label.partition", "Claude", dawnShaderCache), true, nil),
            ("Claude/Partitions/*/DawnWebGPUCache", L10n.tr("junk.label.partition", "Claude", webGPUCache), true, nil),
            ("Claude/Partitions/*/Service Worker/CacheStorage", L10n.tr("junk.label.partition", "Claude", swCache), false, swNote),
            ("Antigravity/Cache", "Antigravity · Cache", true, nil),
            ("Antigravity/Code Cache", "Antigravity · Code Cache", true, nil),
            ("Antigravity/GraphiteDawnCache", "Antigravity · \(dawnCache)", true, nil),
            ("Antigravity/DawnGraphiteCache", "Antigravity · \(dawnShaderCache)", true, nil),
            ("Antigravity/DawnWebGPUCache", "Antigravity · \(webGPUCache)", true, nil),
            ("Antigravity/GPUCache", "Antigravity · \(gpuCache)", true, nil),
            ("Antigravity/Partitions/*/Cache", L10n.tr("junk.label.partition", "Antigravity", "Cache"), true, nil),
            ("Antigravity/Partitions/*/Code Cache", L10n.tr("junk.label.partition", "Antigravity", "Code Cache"), true, nil),
            ("Antigravity/Partitions/*/GPUCache", L10n.tr("junk.label.partition", "Antigravity", gpuCache), true, nil),
            ("Antigravity/Partitions/*/DawnGraphiteCache", L10n.tr("junk.label.partition", "Antigravity", dawnShaderCache), true, nil),
            ("Antigravity/Partitions/*/DawnWebGPUCache", L10n.tr("junk.label.partition", "Antigravity", webGPUCache), true, nil),
            ("Antigravity/Partitions/*/Service Worker/CacheStorage", L10n.tr("junk.label.partition", "Antigravity", swCache), false, swNote),
            ("Codex/GraphiteDawnCache", "Codex · \(dawnCache)", true, nil),
            ("Codex/Default/GPUCache", "Codex · \(gpuCache)", true, nil),
            ("Codex/Default/DawnGraphiteCache", "Codex · \(dawnShaderCache)", true, nil),
            ("Codex/Default/DawnWebGPUCache", "Codex · \(webGPUCache)", true, nil),
            ("Codex/Default/Partitions/*/GPUCache", L10n.tr("junk.label.partition", "Codex", gpuCache), true, nil),
            ("Codex/Default/Partitions/*/DawnGraphiteCache", L10n.tr("junk.label.partition", "Codex", dawnShaderCache), true, nil),
            ("Codex/Default/Partitions/*/DawnWebGPUCache", L10n.tr("junk.label.partition", "Codex", webGPUCache), true, nil),
            ("Codex/Default/Partitions/*/Service Worker/CacheStorage", L10n.tr("junk.label.partition", "Codex", swCache), false, swNote),
            ("Codex/codex-browser-app/GPUCache", L10n.tr("junk.label.browser_cache", "Codex", gpuCache), true, nil),
            ("Codex/codex-browser-app/DawnGraphiteCache", L10n.tr("junk.label.browser_cache", "Codex", dawnShaderCache), true, nil),
            ("Codex/codex-browser-app/DawnWebGPUCache", L10n.tr("junk.label.browser_cache", "Codex", webGPUCache), true, nil),
            ("微信开发者工具/Cache", "\(wechatName) · Cache", true, nil),
            ("微信开发者工具/Code Cache", "\(wechatName) · Code Cache", true, nil),
            ("微信开发者工具/GPUCache", "\(wechatName) · \(gpuCache)", true, nil),
            ("微信开发者工具/DawnGraphiteCache", "\(wechatName) · \(dawnShaderCache)", true, nil),
            ("微信开发者工具/DawnWebGPUCache", "\(wechatName) · \(webGPUCache)", true, nil),
            ("微信开发者工具/Partitions/*/Cache", L10n.tr("junk.label.partition", wechatName, "Cache"), true, nil),
            ("微信开发者工具/Partitions/*/Code Cache", L10n.tr("junk.label.partition", wechatName, "Code Cache"), true, nil),
            ("微信开发者工具/Partitions/*/GPUCache", L10n.tr("junk.label.partition", wechatName, gpuCache), true, nil),
            ("微信开发者工具/Partitions/*/DawnGraphiteCache", L10n.tr("junk.label.partition", wechatName, dawnShaderCache), true, nil),
            ("微信开发者工具/Partitions/*/DawnWebGPUCache", L10n.tr("junk.label.partition", wechatName, webGPUCache), true, nil)
        ]
        for (pattern, label, selected, note) in embeddedWebCaches {
            if shouldCancel?() == true { return result }
            for url in matching(pattern, in: appSupportRoot, inaccessible: &result.inaccessible) {
                if shouldCancel?() == true { return result }
                let displayLabel = embeddedPartitionLabel(for: url, under: appSupportRoot, fallback: label)
                tracker.inspecting(displayLabel)
                add(url, .webCache, selected: selected, displayName: displayLabel, note: note, to: &result, tracker: tracker)
            }
        }
        if shouldCancel?() == true { return result }

        tracker.beginStage(2)
        let protectedCacheRoots: Set<String> = ["google", "firefox", "mozilla", "codex", "com.google.antigravity",
                                                "com.google.googleupdater", "pip", "org.swift.swiftpm",
                                                "homebrew", "com.apple.safari", "espressif",
                                                "geoservices", "wetype", "cloudkit", "familycircled", "gamekit"]
        for url in children(of: cacheRoot, inaccessible: &result.inaccessible) {
            if shouldCancel?() == true { return result }
            let name = url.lastPathComponent
            let lower = name.lowercased()
            guard !protectedCacheRoots.contains(lower), !Self.isSharedUpdaterBundleID(name),
                  !lower.hasPrefix("com.apple."), !name.hasPrefix("."), !lower.hasSuffix(".shipit") else { continue }
            let inspected = FileStamp.inspect(url)
            guard let stamp = inspected.stamp else {
                if inspected.error == EACCES || inspected.error == EPERM { result.inaccessible.insert(url.path) }
                continue
            }
            guard stamp.isDirectory else { continue }
            if Self.containsRuntimeSocketOrPID(url) || Self.hasStagedSparkleUpdate(url) { continue }
            tracker.inspecting(name)
            add(url, .appCache, selected: true, to: &result, tracker: tracker)
        }
        // 沙盒应用容器内的可重建缓存（跳过系统 com.apple.* 与运行时 socket 目录）
        for container in children(of: library.appendingPathComponent("Containers"), inaccessible: &result.inaccessible) {
            if shouldCancel?() == true { return result }
            let name = container.lastPathComponent
            guard !name.lowercased().hasPrefix("com.apple."), !name.hasPrefix(".") else { continue }
            let cCache = container.appendingPathComponent("Data/Library/Caches")
            guard isCanonical(cCache) else { continue }
            let inspected = FileStamp.inspect(cCache)
            guard let stamp = inspected.stamp else {
                if inspected.error == EACCES || inspected.error == EPERM { result.inaccessible.insert(cCache.path) }
                continue
            }
            guard stamp.isDirectory,
                  !Self.containsRuntimeSocketOrPID(cCache),
                  !Self.hasStagedSparkleUpdate(cCache) else { continue }
            tracker.inspecting(name)
            add(cCache, .appCache, selected: true, displayName: L10n.tr("junk.container_cache", name), to: &result, tracker: tracker)
        }
        if shouldCancel?() == true { return result }

        tracker.beginStage(3)
        let pipRules = [("Caches/pip/http-v2", "pip · http-v2"), ("Caches/pip/http", "pip · http")]
        for (path, label) in pipRules {
            if shouldCancel?() == true { return result }
            tracker.inspecting(label)
            add(library.appendingPathComponent(path), .devDownloadCache, selected: true, displayName: label, to: &result, tracker: tracker)
        }
        let safeDevCaches: [(String, String)] = [
            (".npm/_cacache", "npm · _cacache"),
            (".cache/clang", L10n.tr("junk.dev.clang")),
            (".cache/fontconfig", L10n.tr("junk.dev.fontconfig")),
            (".cache/mesa_shader_cache", L10n.tr("junk.dev.mesa")),
            (".cache/node", L10n.tr("junk.dev.node"))
        ]
        for (rel, label) in safeDevCaches {
            if shouldCancel?() == true { return result }
            tracker.inspecting(label)
            add(home.appendingPathComponent(rel), .devDownloadCache, selected: true,
                displayName: label, to: &result, tracker: tracker)
        }
        let optionalDevCaches: [(String, String, String)] = [
            (".cache/uv", L10n.tr("junk.dev.uv"), L10n.tr("junk.dev.uv.note")),
            (".npm/_npx", L10n.tr("junk.dev.npx"), L10n.tr("junk.dev.npx.note")),
            ("Library/Caches/Homebrew/downloads", L10n.tr("junk.dev.brew_downloads"), L10n.tr("junk.dev.brew_downloads.note")),
            ("Library/Caches/Homebrew/api", L10n.tr("junk.dev.brew_api"), L10n.tr("junk.dev.brew_api.note")),
            ("Library/Caches/Homebrew/bootsnap", L10n.tr("junk.dev.brew_bootsnap"), L10n.tr("junk.dev.brew_bootsnap.note")),
            ("Library/Caches/org.swift.swiftpm", L10n.tr("junk.dev.swiftpm"), L10n.tr("junk.dev.swiftpm.note")),
            (".m2/repository", L10n.tr("junk.dev.maven"), L10n.tr("junk.dev.maven.note")),
            (".gradle/daemon", L10n.tr("junk.dev.gradle_daemon"), L10n.tr("junk.dev.gradle_daemon.note")),
            (".cargo/registry/cache", L10n.tr("junk.dev.cargo_cache"), L10n.tr("junk.dev.cargo_cache.note")),
            (".cargo/registry/src", L10n.tr("junk.dev.cargo_src"), L10n.tr("junk.dev.cargo_src.note")),
            (".pub-cache", L10n.tr("junk.dev.pub"), L10n.tr("junk.dev.pub.note")),
            ("Library/pnpm/store", L10n.tr("junk.dev.pnpm"), L10n.tr("junk.dev.pnpm.note")),
            (".cache/puppeteer", L10n.tr("junk.dev.puppeteer"), L10n.tr("junk.dev.puppeteer.note")),
            (".cache/huggingface", L10n.tr("junk.dev.huggingface"), L10n.tr("junk.dev.huggingface.note")),
            (".cache/hyperframes", L10n.tr("junk.dev.hyperframes"), L10n.tr("junk.dev.hyperframes.note")),
            (".cache/magpie", L10n.tr("junk.dev.magpie"), L10n.tr("junk.dev.magpie.note")),
            (".cache/menuclock", L10n.tr("junk.dev.menuclock"), L10n.tr("junk.dev.menuclock.note")),
            (".cache/hermes-pycache", L10n.tr("junk.dev.python_bytecode"), L10n.tr("junk.dev.python_bytecode.note"))
        ]
        for (rel, label, note) in optionalDevCaches {
            if shouldCancel?() == true { return result }
            tracker.inspecting(label)
            add(home.appendingPathComponent(rel), .devDownloadCache, selected: false,
                displayName: label, note: note, to: &result, tracker: tracker)
        }
        add(cacheRoot.appendingPathComponent("Espressif/ComponentManager"), .devDownloadCache,
            selected: true, displayName: "Espressif · ComponentManager", to: &result, tracker: tracker)
        if shouldCancel?() == true { return result }

        tracker.beginStage(4)
        let gradleCaches = home.appendingPathComponent(".gradle/caches")
        for url in children(of: gradleCaches, inaccessible: &result.inaccessible) {
            if shouldCancel?() == true { return result }
            let name = url.lastPathComponent
            let inspected = FileStamp.inspect(url)
            guard let stamp = inspected.stamp else {
                if inspected.error == EACCES || inspected.error == EPERM { result.inaccessible.insert(url.path) }
                continue
            }
            guard stamp.isDirectory,
                  name.range(of: #"^(?:[0-9]+\.[0-9][0-9.]*|build-cache-[0-9]+|modules-[0-9]+|jars-[0-9]+)$"#,
                             options: .regularExpression) != nil else { continue }
            tracker.inspecting(name)
            add(url, .gradleCache, selected: false,
                note: L10n.tr("junk.note.gradle_cache"), to: &result, tracker: tracker)
        }
        if shouldCancel?() == true { return result }

        tracker.beginStage(5)
        let gradleDistributions = home.appendingPathComponent(".gradle/wrapper/dists")
        for url in children(of: gradleDistributions, inaccessible: &result.inaccessible)
        where url.lastPathComponent.hasPrefix("gradle-") {
            if shouldCancel?() == true { return result }
            tracker.inspecting(url.lastPathComponent)
            add(url, .gradleDist, selected: false,
                note: L10n.tr("junk.note.gradle_dist"), to: &result, tracker: tracker)
        }
        if shouldCancel?() == true { return result }

        tracker.beginStage(6)
        for (rel, label) in [
            ("depotcache", "Steam · depotcache"),
            ("steamapps/shadercache", "Steam · shadercache"),
            ("appcache", "Steam · appcache"),
            ("logs", "Steam · logs")
        ] {
            if shouldCancel?() == true { return result }
            tracker.inspecting(label)
            add(library.appendingPathComponent("Application Support/Steam/\(rel)"), .steamCache,
                selected: false, displayName: label,
                note: L10n.tr("junk.note.steam"), to: &result, tracker: tracker)
        }
        if shouldCancel?() == true { return result }

        tracker.beginStage(7)
        let diagExts: Set<String> = ["ips", "spin", "crash", "diag", "hang", "core_analytics"]
        for (root, isUserRoot) in [(library.appendingPathComponent("Logs/DiagnosticReports"), true),
                                   (library.appendingPathComponent("Logs/DiagnosticReports/Retired"), true),
                                   (systemLibrary.appendingPathComponent("Logs/DiagnosticReports"), false),
                                   (systemLibrary.appendingPathComponent("Logs/DiagnosticReports/Retired"), false)] {
            for url in children(of: root, inaccessible: &result.inaccessible)
            where diagExts.contains(url.pathExtension.lowercased()) {
                if shouldCancel?() == true { return result }
                add(url, .oldDiagnostics, selected: isUserRoot, before: now.addingTimeInterval(-30 * day),
                    to: &result, tracker: tracker)
            }
        }
        if shouldCancel?() == true { return result }

        tracker.beginStage(8)
        let rotatedPattern = #"(?:\.log[.-][0-9]+(?:\.gz)?|\.log\.gz)$"#
        let numberedLogRegex = try? NSRegularExpression(pattern: #"^([A-Za-z]+)[0-9]{1,2}\.log$"#)
        let codexLogsPrefix = Self.normalizedMatchPath(library.appendingPathComponent("Logs/com.openai.codex").path) + "/"
        for (root, isUserRoot) in [(library.appendingPathComponent("Logs"), true),
                                   (systemLibrary.appendingPathComponent("Logs"), false)] {
            for url in nestedFiles(in: root, maxDepth: 5, inaccessible: &result.inaccessible) {
                if shouldCancel?() == true { return result }
                let relName = url.lastPathComponent
                let underCodexDateLog = isUserRoot && Self.normalizedMatchPath(url.path).hasPrefix(codexLogsPrefix) && url.pathExtension.lowercased() == "log"
                var isRotated = relName.range(of: rotatedPattern, options: .regularExpression) != nil
                if !isRotated, let regex = numberedLogRegex,
                   let match = regex.firstMatch(in: relName, range: NSRange(relName.startIndex..., in: relName)),
                   let stemRange = Range(match.range(at: 1), in: relName) {
                    let siblingBase = url.deletingLastPathComponent().appendingPathComponent("\(relName[stemRange]).log")
                    isRotated = FileStamp(siblingBase)?.isDirectory == false
                }
                guard isRotated || underCodexDateLog else { continue }
                add(url, .rotatedLogs, selected: isUserRoot, before: now.addingTimeInterval(-7 * day),
                    to: &result, tracker: tracker)
            }
        }
        if shouldCancel?() == true { return result }

        tracker.beginStage(9)
        let xcode = library.appendingPathComponent("Developer/Xcode")
        let derived = xcode.appendingPathComponent("DerivedData")
        for folder in ["*/Build/Intermediates.noindex", "*/Index.noindex", "SDKExplicitPrecompiledModules",
                       "ModuleCache.noindex", "SDKStatCaches.noindex", "CompilationCache.noindex", "SymbolCache.noindex"] {
            if shouldCancel?() == true { return result }
            for url in matching(folder, in: derived, inaccessible: &result.inaccessible) {
                if shouldCancel?() == true { return result }
                let label = xcodeDerivedDisplayName(for: url, derivedRoot: derived)
                tracker.inspecting(label)
                add(url, .xcodeIntermediates, selected: true, before: now.addingTimeInterval(-day),
                    displayName: label, to: &result, tracker: tracker)
            }
        }
        if shouldCancel?() == true { return result }

        tracker.beginStage(10)
        for supportName in ["iOS DeviceSupport", "tvOS DeviceSupport", "watchOS DeviceSupport", "visionOS DeviceSupport"] {
            let support = xcode.appendingPathComponent(supportName)
            for url in children(of: support, inaccessible: &result.inaccessible)
            where url.lastPathComponent.range(of: #"^(?:iPhone|iPad|iPod|AppleTV|Watch|RealityDevice)[0-9]+,[0-9]+ .* \([A-Za-z0-9]+\)$"#,
                                              options: .regularExpression) != nil {
                if shouldCancel?() == true { return result }
                let currentLayout = FileStamp(url.appendingPathComponent("arm64e"))?.isDirectory == true
                let oldLayout = FileStamp(url.appendingPathComponent("Symbols"))?.isDirectory == true
                    && fm.fileExists(atPath: url.appendingPathComponent(".finalized").path)
                guard currentLayout || oldLayout else { continue }
                tracker.inspecting(url.lastPathComponent)
                add(url, .xcodeDeviceSupport, selected: false,
                    note: L10n.tr("junk.note.device_support"), to: &result, tracker: tracker)
            }
        }
        if shouldCancel?() == true { return result }

        tracker.beginStage(11)
        let simulators = library.appendingPathComponent("Developer/CoreSimulator/Devices")
        for device in children(of: simulators, inaccessible: &result.inaccessible) {
            if shouldCancel?() == true { return result }
            guard UUID(uuidString: device.lastPathComponent) != nil,
                  let info = try? Data(contentsOf: device.appendingPathComponent("device.plist")),
                  let plist = try? PropertyListSerialization.propertyList(from: info, format: nil) as? [String: Any],
                  let state = plist["state"] as? Int, (1...4).contains(state) else { continue }
            guard let identifier = UUID(uuidString: device.lastPathComponent) else { continue }
            let name = plist["name"] as? String ?? device.lastPathComponent
            tracker.inspecting(name)
            add(device, .simulators, selected: false, displayName: name,
                note: L10n.tr("junk.note.simulator"),
                simulator: identifier, blocked: state == 1 ? nil : L10n.tr("junk.blocked.simulator_in_use"),
                to: &result, tracker: tracker)
        }
        if shouldCancel?() == true { return result }

        if includeInstallers {
            tracker.beginStage(12)
            addDuplicateInstallers(to: &result, shouldCancel: shouldCancel, tracker: tracker)
            if shouldCancel?() == true { return result }
            let unique = Set(result.values.map(\.id))
            for url in children(of: home.appendingPathComponent("Downloads"), inaccessible: &result.inaccessible)
            where ["dmg", "pkg", "ipsw"].contains(url.pathExtension.lowercased()) && !unique.contains(url.path) {
                if shouldCancel?() == true { return result }
                tracker.inspecting(url.lastPathComponent)
                add(url, .downloadedInstallers, selected: false, before: now.addingTimeInterval(-7 * day),
                    note: L10n.tr("junk.note.installer"), to: &result, tracker: tracker)
            }
        }
        if shouldCancel?() == true { return result }
        addLemonPackets(to: &result, tracker: tracker)
        if shouldCancel?() == true { return result }
        // 标注正被进程占用的缓存（仅真实主目录扫描时调用 lsof，避免单元测试受无关进程干扰）；若 lsof 失败则安全取消默认勾选。
        if home.path == NSHomeDirectory() {
            if let openFiles = openPaths() {
                result.values = result.values.map { item in
                    guard item.blockedReason == nil, Self.isJunkItemInUse(item.id, openFiles: openFiles) else { return item }
                    let note = item.note.map { L10n.tr("junk.note.in_use_prefix", $0) } ?? L10n.tr("junk.note.in_use")
                    return FileCandidate(
                        url: item.url, displayName: item.displayName, categoryID: item.categoryID, category: item.category,
                        selectedByDefault: false, bytes: item.bytes, note: note,
                        simulatorID: item.simulatorID, blockedReason: nil,
                        requiresAdministrator: item.requiresAdministrator,
                        stamp: item.stamp, original: item.original, newest: item.newest
                    )
                }
            } else {
                result.values = result.values.map { item in
                    guard item.selectedByDefault else { return item }
                    let note = item.note.map { L10n.tr("junk.note.unverified_prefix", $0) } ?? L10n.tr("junk.note.unverified")
                    return FileCandidate(
                        url: item.url, displayName: item.displayName, categoryID: item.categoryID, category: item.category,
                        selectedByDefault: false, bytes: item.bytes, note: note,
                        simulatorID: item.simulatorID, blockedReason: item.blockedReason,
                        requiresAdministrator: item.requiresAdministrator,
                        stamp: item.stamp, original: item.original, newest: item.newest
                    )
                }
            }
        }
        result.values.sort { ($0.category, -$0.bytes, $0.id) < ($1.category, -$1.bytes, $1.id) }
        tracker.finish()
        return result
    }

    /// 执行前重新核对标识、内容和路径，支持移到废纸篓或直接删除，并保留逐项结果。
    func move(_ items: [FileCandidate], uninstalling app: InstalledApp? = nil,
              permanentDelete: Bool = false,
              using moveItem: ((URL) throws -> Void)? = nil) -> MoveResult {
        var result = MoveResult()
        let openFiles: Set<String>
        if let app, let original = items.first(where: { $0.id == app.id }), moveItem == nil {
            guard isCanonical(app.url), FileStamp(app.url) == original.stamp,
                  application(at: app.url)?.identifier == app.identifier else {
                return MoveResult(failures: [L10n.tr("file.error.app_moved", app.name)])
            }
            guard openPaths() != nil else {
                return MoveResult(failures: [L10n.tr("file.error.open_paths_failed")])
            }
            if permanentDelete && !canRecursivelyRemove(at: app.url) {
                return MoveResult(failures: [L10n.tr("file.error.no_direct_permission", app.name)])
            }
            if let newest = original.newest {
                var inaccessible = Set<String>()
                let (_, currentNewest, hadError) = size(of: app.url, stamp: original.stamp, inaccessible: &inaccessible)
                guard !hadError, inaccessible.isEmpty, currentNewest <= newest else {
                    return MoveResult(failures: [L10n.tr("file.error.changed_since_scan", app.name)])
                }
            }
            if let error = stopUninstallHelpers(for: app) {
                return MoveResult(failures: [error])
            }
            guard let snapshot = openPaths() else {
                return MoveResult(failures: [L10n.tr("file.error.open_paths_failed")])
            }
            openFiles = snapshot
        } else if moveItem == nil {
            guard let snapshot = openPaths() else {
                return MoveResult(failures: [L10n.tr("file.error.open_paths_failed")])
            }
            openFiles = snapshot
        } else {
            openFiles = []
        }
        let orderedItems: [FileCandidate] = uninstallingOrAppItemsFirst(items, uninstalling: app)
        let lemonInstalled = orderedItems.contains { $0.categoryID == .lemonResidue } && !canCleanLemonPackets()
        for item in orderedItems {
            if let blocked = item.blockedReason {
                result.failures.append("\(item.displayName) · \(blocked)")
                continue
            }
            if item.categoryID == .lemonResidue, lemonInstalled {
                result.failures.append(L10n.tr("file.error.lemon_installed", item.displayName))
                continue
            }
            let inUse = (app == nil)
                ? Self.isJunkItemInUse(item.id, openFiles: openFiles)
                : Self.isPathInUse(item.id, openFiles: openFiles)
            guard isCanonical(item.url), FileStamp(item.url) == item.stamp, !inUse else {
                result.failures.append(L10n.tr("file.error.path_changed_or_in_use", item.displayName))
                if item.categoryID == .application { return result }
                continue
            }
            if let newest = item.newest {
                var inaccessible = Set<String>()
                let (_, currentNewest, hadError) = size(of: item.url, stamp: item.stamp, inaccessible: &inaccessible)
                guard !hadError, inaccessible.isEmpty, currentNewest <= newest else {
                    result.failures.append(L10n.tr("file.error.changed_since_scan", item.displayName))
                    if item.categoryID == .application { return result }
                    continue
                }
            }
            if let original = item.original {
                guard isCanonical(original), sameContent(item.url, original) else {
                    result.failures.append(L10n.tr("file.error.original_missing", item.displayName))
                    continue
                }
            }
            do {
                if let moveItem {
                    try moveItem(item.url)
                } else if item.requiresAdministrator {
                    result.recoveryLocation = try archiveLemonPacket(item)
                    result.archived.append(item)
                    continue
                } else if let identifier = item.simulatorID {
                    try deleteSimulator(identifier, at: item.url)
                    result.deletedSimulators.append(item)
                    continue
                } else if permanentDelete {
                    guard canRecursivelyRemove(at: item.url) else {
                        result.failures.append(L10n.tr("file.error.no_direct_permission", item.displayName))
                        if item.categoryID == .application { return result }
                        continue
                    }
                    try fm.removeItem(at: item.url)
                    result.deleted.append(item)
                    continue
                } else {
                    try fm.trashItem(at: item.url, resultingItemURL: nil)
                }
                result.moved.append(item)
            } catch {
                let message = Self.removalErrorMessage(error, permanentDelete: permanentDelete)
                result.failures.append("\(item.displayName) · \(message)")
                if item.categoryID == .application { return result }
            }
        }
        return result
    }

    private static func removalErrorMessage(_ error: Error, permanentDelete: Bool) -> String {
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain && nsError.code == NSFileWriteNoPermissionError {
            return permanentDelete ? L10n.tr("file.error.no_delete_permission") : L10n.tr("file.error.no_trash_permission")
        }
        if nsError.domain == NSPOSIXErrorDomain && (nsError.code == Int(EACCES) || nsError.code == Int(EPERM)) {
            return permanentDelete ? L10n.tr("file.error.no_delete_permission") : L10n.tr("file.error.no_trash_permission")
        }
        return error.localizedDescription
    }

    private func uninstallingOrAppItemsFirst(_ items: [FileCandidate], uninstalling app: InstalledApp?) -> [FileCandidate] {
        guard app != nil else { return items }
        return items.filter { $0.categoryID == .application } + items.filter { $0.categoryID != .application }
    }

    private func stopUninstallHelpers(for app: InstalledApp) -> String? {
        let helpers = signedHelpers(for: app)
        let otherIDs = Set(installedApps().values.filter { $0.id != app.id }.map(\.identifier))
        var inaccessible = Set<String>()
        let agents = uninstallLaunchAgents(for: app, helpers: helpers, otherIDs: otherIDs, inaccessible: &inaccessible)
        let domain = "gui/\(getuid())"
        for agent in agents where agent.url.pathExtension.lowercased() == "plist" {
            let service = "\(domain)/\(agent.label)"
            guard let job = launchctl(["print", service]), job.0 == 0 else { continue }
            guard Self.launchctlJobMatches(output: job.1, plistPath: agent.url.path, program: agent.program) else {
                return L10n.tr("file.error.launchd_mismatch", agent.label)
            }
            if launchctl(["bootout", service])?.0 != 0, launchctl(["print", service])?.0 == 0 {
                return L10n.tr("file.error.launchd_stop_failed", agent.label)
            }
        }
        let executables = Set(helpers.compactMap { $0.executableURL.map { Self.normalizedMatchPath($0.path) } })
        for (pid, executable) in runningHelpers(executables) {
            guard executablePath(pid).map({ Self.normalizedMatchPath($0) }) == executable else { continue }
            _ = kill(pid, SIGTERM)
        }
        for _ in 0..<20 {
            if runningHelpers(executables).isEmpty { return nil }
            Thread.sleep(forTimeInterval: 0.1)
        }
        for (pid, executable) in runningHelpers(executables) {
            guard executablePath(pid).map({ Self.normalizedMatchPath($0) }) == executable else { continue }
            _ = kill(pid, SIGKILL)
        }
        for _ in 0..<5 {
            if runningHelpers(executables).isEmpty { return nil }
            Thread.sleep(forTimeInterval: 0.1)
        }
        return L10n.tr("file.error.helper_running", app.name)
    }

    static func launchctlJobMatches(output: String, plistPath: String, program: String) -> Bool {
        let lines = output.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        let normPath = normalizedProgramPath(plistPath)
        let normProgram = normalizedProgramPath(program)
        let matchesPath = lines.contains {
            $0.hasPrefix("path = ") && normalizedProgramPath(String($0.dropFirst(7))) == normPath
        }
        let matchesProgram = lines.contains {
            $0.hasPrefix("program = ") && normalizedProgramPath(String($0.dropFirst(10))) == normProgram
        }
        return matchesPath && matchesProgram
    }

    private func runningHelpers(_ executables: Set<String>) -> [(pid_t, String)] {
        guard !executables.isEmpty else { return [] }
        var pids = [pid_t](repeating: 0, count: max(64, Int(max(0, proc_listallpids(nil, 0))) + 128))
        let count = pids.withUnsafeMutableBytes { proc_listallpids($0.baseAddress, Int32($0.count)) }
        return pids.prefix(Int(max(0, count))).compactMap { pid in
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            guard pid > 1, proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size,
                  info.pbi_uid == getuid(),
                  let executable = executablePath(pid).map({ Self.normalizedMatchPath($0) }),
                  executables.contains(executable)
            else { return nil }
            return (pid, executable)
        }
    }

    private func executablePath(_ pid: pid_t) -> String? {
        var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(pid, &path, UInt32(path.count)) > 0 else { return nil }
        return String(cString: path)
    }

    private func launchctl(_ arguments: [String]) -> (Int32, String)? {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = arguments
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    private func add(_ url: URL, _ category: ScanCategory, selected: Bool = true,
                     before cutoff: Date? = nil, displayName: String? = nil,
                     note: String? = nil, original: URL? = nil,
                     simulator: UUID? = nil, blocked: String? = nil,
                     includeEmpty: Bool = false, administrator: Bool = false,
                     to result: inout ScanResult<FileCandidate>,
                     tracker: ScanProgressTracker? = nil) {
        guard isCanonical(url) else { return }
        let inspected = FileStamp.inspect(url)
        guard let stamp = inspected.stamp else {
            if inspected.error == EACCES || inspected.error == EPERM { result.inaccessible.insert(url.path) }
            return
        }
        guard cutoff.map({ stamp.modified < $0 }) ?? true else { return }
        var unreadable = Set<String>()
        let (bytes, newest, hadError) = size(of: url, stamp: stamp, inaccessible: &unreadable)
        result.inaccessible.formUnion(unreadable)
        guard !hadError, unreadable.isEmpty, cutoff.map({ newest < $0 }) ?? true,
              bytes > 0 || includeEmpty else { return }
        let candidate = FileCandidate(url: url, displayName: displayName ?? url.lastPathComponent,
                                      categoryID: category, category: category.title, selectedByDefault: selected,
                                      bytes: bytes, note: note, simulatorID: simulator, blockedReason: blocked,
                                      requiresAdministrator: administrator,
                                      stamp: stamp, original: original,
                                      newest: stamp.isDirectory ? newest : nil)
        result.values.append(candidate)
        tracker?.record(candidate)
    }

    private func relativeComponents(of url: URL, under root: URL) -> [String] {
        let base = root.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        let target = url.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        guard target.count > base.count, Array(target.prefix(base.count)) == base else { return [] }
        return Array(target.dropFirst(base.count))
    }

    private func browserCacheDisplayName(for url: URL, cacheRoot: URL) -> String {
        let parts = relativeComponents(of: url, under: cacheRoot)
        if parts.count == 4, parts[0] == "Google", parts[1] == "Chrome" {
            return "Chrome · \(parts[2]) \(parts[3])"
        }
        if parts.count == 2, parts[0] == "Google", parts[1] == "Chrome-headless" {
            return L10n.tr("junk.chrome_headless")
        }
        if parts.count == 4, parts[0] == "Firefox", parts[1] == "Profiles" {
            return "Firefox · \(parts[2]) \(parts[3])"
        }
        if parts.count == 5, parts[0] == "Codex", parts[2] == "Partitions" {
            return "Codex · \(parts[1]) / \(parts[3]) \(parts[4])"
        }
        if parts.count == 3, parts[0] == "Codex" {
            return "Codex · \(parts[1]) \(parts[2])"
        }
        if parts.count == 3, parts[0] == "com.google.antigravity" {
            return "Antigravity · \(parts[1]) \(parts[2])"
        }
        if parts.count == 2, parts[0] == "com.apple.Safari", parts[1] == "WebKitCache" {
            return "Safari · WebKitCache"
        }
        return url.lastPathComponent
    }

    private func embeddedPartitionLabel(for url: URL, under root: URL, fallback: String) -> String {
        let parts = relativeComponents(of: url, under: root)
        if parts.count >= 4, parts[0] == "Google", parts[1] == "Chrome" {
            if parts.count >= 5, parts[3] == "Service Worker" {
                return "Chrome · \(parts[2]) \(L10n.tr("junk.suffix.sw"))"
            }
            if parts[3] == "GPUCache" { return "Chrome · \(parts[2]) \(L10n.tr("junk.suffix.gpu"))" }
            if parts[3] == "DawnWebGPUCache" { return "Chrome · \(parts[2]) \(L10n.tr("junk.suffix.webgpu"))" }
            if parts[3] == "DawnGraphiteCache" { return "Chrome · \(parts[2]) \(L10n.tr("junk.suffix.dawn_shader"))" }
        }
        let partIndex: Int
        if parts.count >= 4, parts[1] == "Partitions" {
            partIndex = 1
        } else if parts.count >= 5, parts[1] == "Default", parts[2] == "Partitions" {
            partIndex = 2
        } else {
            return fallback
        }
        let appName = parts[0] == "微信开发者工具" ? L10n.tr("junk.app.wechat_devtools") : parts[0]
        let partition = parts[partIndex + 1]
        let leafName = parts[partIndex + 2]
        let leaf: String
        if parts.count >= partIndex + 4, leafName == "Service Worker" {
            leaf = L10n.tr("junk.suffix.sw")
        } else if leafName == "GPUCache" {
            leaf = L10n.tr("junk.suffix.gpu")
        } else if leafName == "DawnGraphiteCache" {
            leaf = L10n.tr("junk.suffix.dawn_shader")
        } else if leafName == "DawnWebGPUCache" {
            leaf = L10n.tr("junk.suffix.webgpu")
        } else if leafName.hasPrefix("Code Cache") {
            leaf = "Code Cache"
        } else {
            leaf = "Cache"
        }
        return "\(appName) · \(partition) \(leaf)"
    }

    private func xcodeDerivedDisplayName(for url: URL, derivedRoot: URL) -> String {
        let parts = relativeComponents(of: url, under: derivedRoot)
        if parts.count == 3, parts[2] == "Intermediates.noindex" {
            let project = parts[0].replacingOccurrences(of: #"-[A-Za-z]{20,}$"#, with: "", options: .regularExpression)
            return "\(project) · Intermediates"
        }
        if parts.count == 2, parts[1] == "Index.noindex" {
            let project = parts[0].replacingOccurrences(of: #"-[A-Za-z]{20,}$"#, with: "", options: .regularExpression)
            return "\(project) · Index"
        }
        return url.lastPathComponent
    }

    private func addLemonPackets(to result: inout ScanResult<FileCandidate>,
                                 tracker: ScanProgressTracker? = nil) {
        guard canCleanLemonPackets() else { return }
        let preferences = home.appendingPathComponent("Library/Preferences")
        let systemPacket = systemLibrary.appendingPathComponent("Preferences/LemonDaemon_packet.dat")
        for name in lemonPackets {
            let url = preferences.appendingPathComponent(name)
            guard let stamp = FileStamp(url), !stamp.isDirectory, stamp.size == 0, stamp.owner == getuid() else { continue }
            add(url, .lemonResidue, selected: true, includeEmpty: true, to: &result, tracker: tracker)
        }
        if systemLibrary.path == "/Library", let stamp = FileStamp(systemPacket),
           !stamp.isDirectory, stamp.size == 0, stamp.owner == 0 {
            add(systemPacket, .lemonResidue, selected: false, note: L10n.tr("junk.note.lemon_admin"),
                includeEmpty: true, administrator: true, to: &result, tracker: tracker)
        }
    }

    private func canCleanLemonPackets() -> Bool {
        !fm.fileExists(atPath: systemLibrary.appendingPathComponent("Application Support/Lemon").path)
            && !installedApps().values.contains { $0.identifier == "com.tencent.Lemon" }
    }

    private func archiveLemonPacket(_ item: FileCandidate) throws -> String {
        let packet = "/Library/Preferences/LemonDaemon_packet.dat"
        guard item.id == packet, item.stamp.owner == 0, item.stamp.size == 0, !item.stamp.isDirectory else {
            throw CocoaError(.fileWriteNoPermission)
        }
        let script = """
        set -eu
        file=/Library/Preferences/LemonDaemon_packet.dat
        [ ! -L /Library/Preferences ]
        [ ! -L "$file" ]
        [ -f "$file" ]
        [ ! -e '/Applications/Tencent Lemon.app' ]
        [ ! -e '/Library/Application Support/Lemon' ]
        if /bin/launchctl print system/com.tencent.LemonDaemon >/dev/null 2>&1; then exit 1; fi
        [ "$(/usr/bin/stat -f '%u:%i:%z' "$file")" = '0:\(item.stamp.inode):0' ]
        recovery=$(/usr/bin/mktemp -d /private/var/tmp/serein-lemon.XXXXXXXX)
        /bin/mv "$file" "$recovery/"
        /usr/bin/printf '%s' "$recovery"
        """
        let task = Process()
        let output = Pipe()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        task.arguments = ["-e", "on run argv", "-e", "do shell script (item 1 of argv) with administrator privileges",
                          "-e", "end run", script]
        task.standardOutput = output
        task.standardError = output
        try task.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        let result = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard task.terminationStatus == 0, result.hasPrefix("/private/var/tmp/serein-lemon.") else {
            let message = result.contains("(-128)") ? L10n.tr("file.error.admin_cancelled") : L10n.tr("file.error.archive_failed")
            throw NSError(domain: "Serein", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
        }
        return result
    }

    private func deleteSimulator(_ identifier: UUID, at url: URL) throws {
        let root = home.appendingPathComponent("Library/Developer/CoreSimulator/Devices")
        guard url.deletingLastPathComponent().path == root.path,
              UUID(uuidString: url.lastPathComponent) == identifier,
              let data = try? Data(contentsOf: url.appendingPathComponent("device.plist")),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              plist["state"] as? Int == 1 else {
            throw NSError(domain: "Serein", code: 1, userInfo: [NSLocalizedDescriptionKey: L10n.tr("file.error.simulator_changed")])
        }
        let process = Process()
        let errors = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        process.arguments = ["simctl", "delete", identifier.uuidString]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = errors
        try process.run()
        let dataError = errors.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0, !fm.fileExists(atPath: url.path) else {
            let explanation = String(decoding: dataError, as: UTF8.self).split(separator: "\n").last
            throw NSError(domain: "Serein", code: 2, userInfo: [
                NSLocalizedDescriptionKey: explanation.map(String.init) ?? L10n.tr("file.error.simulator_delete_failed")
            ])
        }
    }

    private static func isPermissionError(_ error: Error) -> Bool {
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain {
            return ns.code == NSFileReadNoPermissionError || ns.code == NSFileWriteNoPermissionError
        }
        if ns.domain == NSPOSIXErrorDomain {
            return ns.code == Int(EACCES) || ns.code == Int(EPERM)
        }
        return false
    }

    private func canRecursivelyRemove(at url: URL) -> Bool {
        if geteuid() == 0 { return true }
        let parent = url.deletingLastPathComponent().path
        guard access(parent, W_OK | X_OK) == 0 else { return false }
        guard let stamp = FileStamp(url) else { return false }
        guard stamp.isDirectory else { return true }
        var writable = true
        func walk(_ dir: URL) {
            guard writable else { return }
            if access(dir.path, W_OK | X_OK) != 0 {
                writable = false
                return
            }
            guard let entries = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else {
                writable = false
                return
            }
            for entry in entries {
                var info = stat()
                guard lstat(entry.path, &info) == 0 else {
                    writable = false
                    return
                }
                if (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR) {
                    walk(entry)
                    if !writable { return }
                }
            }
        }
        walk(url)
        return writable
    }

    private func size(of url: URL, stamp: FileStamp, inaccessible: inout Set<String>) -> (Int64, Date, Bool) {
        guard stamp.isDirectory else { return (stamp.allocatedSize, stamp.modified, false) }
        var permissionErrors = Set<String>()
        var hadError = false
        let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey,
                                      .fileSizeKey, .totalFileAllocatedSizeKey, .contentModificationDateKey]
        let keySet = Set(keys)
        guard let files = fm.enumerator(at: url, includingPropertiesForKeys: keys, errorHandler: { path, error in
            hadError = true
            if Self.isPermissionError(error) {
                permissionErrors.insert(path.path)
            }
            return true
        }) else {
            inaccessible.insert(url.path)
            return (0, stamp.modified, true)
        }
        var bytes: Int64 = 0
        var newest = stamp.modified
        for case let file as URL in files {
            autoreleasepool {
                let values: URLResourceValues
                do {
                    values = try file.resourceValues(forKeys: keySet)
                } catch {
                    hadError = true
                    if Self.isPermissionError(error) {
                        permissionErrors.insert(file.path)
                    }
                    return
                }
                guard values.isSymbolicLink != true else { return }
                if let date = values.contentModificationDate { newest = max(newest, date) }
                if values.isRegularFile == true {
                    let logical = max(Int64(0), Int64(values.fileSize ?? 0))
                    let allocated = values.totalFileAllocatedSize.map { max(Int64(0), Int64($0)) } ?? logical
                    bytes += min(logical, allocated)
                }
            }
        }
        inaccessible.formUnion(permissionErrors)
        return (bytes, newest, hadError)
    }

    /// 计算 `.app` 主程序包内可读常规文件实际占用字节，用于列表展示与排序；支持随时取消。
    func bundleSize(at url: URL, shouldCancel: (@Sendable () -> Bool)? = nil) -> Int64? {
        guard shouldCancel?() != true, isCanonical(url), let stamp = FileStamp(url) else { return nil }
        guard stamp.isDirectory else { return stamp.allocatedSize }
        guard let rootPath = strdup(url.path) else { return nil }
        defer { free(rootPath) }
        var paths: [UnsafeMutablePointer<CChar>?] = [rootPath, nil]
        guard let fts = fts_open(&paths, FTS_PHYSICAL | FTS_NOCHDIR, nil) else { return nil }
        defer { fts_close(fts) }
        var bytes: Int64 = 0
        var scanned = 0
        while let entry = fts_read(fts) {
            scanned += 1
            if scanned & 0xFF == 0, shouldCancel?() == true { return nil }
            if Int32(entry.pointee.fts_info) == FTS_F, let stat = entry.pointee.fts_statp {
                bytes += FileStamp.diskBytes(info: stat.pointee)
            }
        }
        return shouldCancel?() == true ? nil : bytes
    }

    private func children(of folder: URL, inaccessible: inout Set<String>) -> [URL] {
        guard isCanonical(folder) else { return [] }
        if let stamp = FileStamp(folder), !stamp.isDirectory { return [] }
        do {
            return try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: [])
        } catch let error as NSError {
            if Self.isPermissionError(error) {
                inaccessible.insert(folder.path)
            }
            return []
        }
    }

    private func matching(_ pattern: String, in root: URL, inaccessible: inout Set<String>) -> [URL] {
        var current = [root]
        for component in pattern.split(separator: "/").map(String.init) {
            if component == "*" || component.hasPrefix("*.") {
                current = current.flatMap { children(of: $0, inaccessible: &inaccessible) }
                    .filter { component == "*" || $0.lastPathComponent.hasSuffix(String(component.dropFirst())) }
            } else if component.hasSuffix("*") && !component.dropLast().contains("*") {
                let prefix = String(component.dropLast())
                current = current.flatMap { children(of: $0, inaccessible: &inaccessible) }
                    .filter { $0.lastPathComponent.hasPrefix(prefix) }
            } else {
                current = current.map { $0.appendingPathComponent(component) }
            }
        }
        return current
    }

    private func isCanonical(_ url: URL) -> Bool {
        Self.normalizedMatchPath(url.standardizedFileURL.path) == Self.normalizedMatchPath(url.resolvingSymlinksInPath().path)
    }

    private func addDuplicateInstallers(to result: inout ScanResult<FileCandidate>,
                                        shouldCancel: (@Sendable () -> Bool)? = nil,
                                        tracker: ScanProgressTracker? = nil) {
        let downloads = home.appendingPathComponent("Downloads")
        let pattern = #" \([1-9][0-9]*\)$| copy(?: [1-9][0-9]*)?$| 副本(?: [1-9][0-9]*)?$"#
        for url in children(of: downloads, inaccessible: &result.inaccessible)
        where ["dmg", "pkg", "zip"].contains(url.pathExtension.lowercased()) && isCanonical(url) {
            if shouldCancel?() == true { return }
            let name = url.deletingPathExtension().lastPathComponent
            let originalName = name.replacingOccurrences(of: pattern, with: "", options: [.regularExpression, .caseInsensitive])
            guard name != originalName else { continue }
            let original = downloads.appendingPathComponent(originalName).appendingPathExtension(url.pathExtension)
            guard isCanonical(original), sameContent(url, original) else { continue }
            tracker?.inspecting(url.lastPathComponent)
            add(url, .duplicateInstallers, selected: true, note: L10n.tr("junk.note.duplicate_installer", original.lastPathComponent), original: original,
                to: &result, tracker: tracker)
        }
    }

    private func sameContent(_ left: URL, _ right: URL) -> Bool {
        guard let first = FileStamp(left), let second = FileStamp(right), !first.isDirectory,
              !second.isDirectory, first.size == second.size,
              first.inode != second.inode || first.device != second.device else { return false }
        return fm.contentsEqual(atPath: left.path, andPath: right.path)
            && FileStamp(left) == first && FileStamp(right) == second
    }

    private func nestedFiles(in root: URL, maxDepth: Int, inaccessible: inout Set<String>) -> [URL] {
        var output: [URL] = []
        func walk(_ dir: URL, depth: Int) {
            guard depth <= maxDepth else { return }
            for entry in children(of: dir, inaccessible: &inaccessible) {
                let inspected = FileStamp.inspect(entry)
                guard let stamp = inspected.stamp else {
                    if inspected.error == EACCES || inspected.error == EPERM { inaccessible.insert(entry.path) }
                    continue
                }
                if stamp.isDirectory {
                    walk(entry, depth: depth + 1)
                } else {
                    output.append(entry)
                }
            }
        }
        walk(root, depth: 1)
        return output
    }

    static func containsRuntimeSocketOrPID(_ dir: URL, maxDepth: Int = 4) -> Bool {
        func scan(_ current: URL, depth: Int) -> Bool {
            guard depth <= maxDepth,
                  let entries = try? FileManager.default.contentsOfDirectory(atPath: current.path) else { return false }
            for name in entries {
                let low = name.lowercased()
                if low.hasSuffix(".sock") || low.hasSuffix(".pid") {
                    return true
                }
                let child = current.appendingPathComponent(name)
                var info = stat()
                if lstat(child.path, &info) == 0 {
                    let kind = info.st_mode & mode_t(S_IFMT)
                    if kind == mode_t(S_IFSOCK) || kind == mode_t(S_IFIFO) { return true }
                    if kind == mode_t(S_IFDIR), scan(child, depth: depth + 1) { return true }
                }
            }
            return false
        }
        return scan(dir, depth: 0)
    }

    /// 跳过包含待安装 Sparkle 更新包的缓存目录，避免误删已下载的更新。
    static func hasStagedSparkleUpdate(_ dir: URL) -> Bool {
        let fm = FileManager.default
        for sub in ["org.sparkle-project.Sparkle/Installation", "org.sparkle-project.Sparkle/PersistentDownloads"] {
            let target = dir.appendingPathComponent(sub, isDirectory: true)
            guard let entries = try? fm.contentsOfDirectory(at: target, includingPropertiesForKeys: nil) else { continue }
            if entries.contains(where: { $0.lastPathComponent != ".DS_Store" }) {
                return true
            }
        }
        return false
    }

    static func normalizedMatchPath(_ path: String) -> String {
        for prefix in ["/private/var/", "/private/tmp/", "/private/etc/"] {
            if path.hasPrefix(prefix) {
                return String(path.dropFirst("/private".count))
            }
        }
        return path
    }

    static func isPathInUse(_ targetPath: String, openFiles: Set<String>) -> Bool {
        let normTarget = normalizedMatchPath(targetPath)
        let targetPrefix = normTarget + "/"
        return openFiles.contains { raw in
            let norm = normalizedMatchPath(raw)
            return norm == normTarget || norm.hasPrefix(targetPrefix)
        }
    }

    /// 垃圾扫描阶段对浏览器 profile 与 Electron 用户数据目录按同级根路径判定占用，避免 sibling 缓存仍被默认勾选。
    static func isJunkItemInUse(_ targetPath: String, openFiles: Set<String>) -> Bool {
        let roots = junkOwnershipRoots(for: normalizedMatchPath(targetPath))
        return roots.contains { isPathInUse($0, openFiles: openFiles) }
    }

    private static func junkOwnershipRoots(for path: String) -> [String] {
        var roots = [path]
        let patterns: [(String, (String) -> [String])] = [
            (#"^(.*/Library/Caches/Google/Chrome/[^/]+)/(?:Cache|Code Cache)$"#, { root in
                [root, root.replacingOccurrences(of: "/Library/Caches/Google/Chrome/", with: "/Library/Application Support/Google/Chrome/")]
            }),
            (#"^(.*/Library/Application Support/Google/Chrome)/(?:GraphiteDawnCache|GrShaderCache)$"#, { [$0] }),
            (#"^(.*/Library/Application Support/Google/Chrome/[^/]+)/(?:Service Worker/CacheStorage|GPUCache|DawnWebGPUCache|DawnGraphiteCache)$"#, { [$0] }),
            (#"^(.*/Library/Caches/Firefox/Profiles/[^/]+)/[^/]+$"#, { root in
                [root, root.replacingOccurrences(of: "/Library/Caches/Firefox/Profiles/", with: "/Library/Application Support/Firefox/Profiles/")]
            }),
            (#"^(.*/Library/Caches/Codex/[^/]+)/(?:Partitions/[^/]+/)?(?:Cache|Code Cache)$"#, { root in
                [root, root.replacingOccurrences(of: "/Library/Caches/Codex/", with: "/Library/Application Support/Codex/")]
            }),
            (#"^(.*/Library/Caches/com\.google\.antigravity/[^/]+)/(?:Cache|Code Cache)$"#, { root in
                let appRoot = root.replacingOccurrences(of: #"/Library/Caches/com\.google\.antigravity/[^/]+$"#,
                                                        with: "/Library/Application Support/Antigravity",
                                                        options: .regularExpression)
                return [root, appRoot]
            }),
            (#"^(.*/Library)/Caches/com\.apple\.Safari/WebKitCache$"#, { lib in
                ["\(lib)/Containers/com.apple.Safari/Data/Library/WebKit", "\(lib)/Safari"]
            }),
            (#"^(.*/Library/Application Support/(?:Claude|Claude-3p|Antigravity|微信开发者工具|Codex))/(?:(?:Default|codex-browser-app)/)?(?:Partitions/[^/]+/)?(?:Service Worker/)?[^/]+$"#, { [$0] })
        ]
        if let webKitRegex = try? NSRegularExpression(pattern: #"^(.*/Library)/Caches/([A-Za-z0-9_-]+(?:\.[A-Za-z0-9_-]+)+)$"#),
           let match = webKitRegex.firstMatch(in: path, range: NSRange(path.startIndex..., in: path)),
           let libRange = Range(match.range(at: 1), in: path),
           let idRange = Range(match.range(at: 2), in: path) {
            roots.append("\(path[libRange])/WebKit/\(path[idRange])")
        }
        if let containerWKRegex = try? NSRegularExpression(pattern: #"^(.*/Library/Containers/[^/]+/Data/Library)/Caches$"#),
           let match = containerWKRegex.firstMatch(in: path, range: NSRange(path.startIndex..., in: path)),
           let libRange = Range(match.range(at: 1), in: path) {
            roots.append("\(path[libRange])/WebKit")
        }
        for (pattern, expand) in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern),
               let match = regex.firstMatch(in: path, range: NSRange(path.startIndex..., in: path)),
               let range = Range(match.range(at: 1), in: path) {
                roots.append(contentsOf: expand(String(path[range])))
                break
            }
        }
        return roots
    }

    /// 还原 lsof -Fn 输出的 \\ 与 \xNN 字节转义序列。
    static func unescapeLsofPath(_ raw: String) -> String {
        guard raw.contains("\\") else { return raw }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(raw.utf8.count)
        let utf8 = Array(raw.utf8)
        var i = 0
        while i < utf8.count {
            if utf8[i] == 0x5C, i + 1 < utf8.count, utf8[i + 1] == 0x5C {
                bytes.append(0x5C)
                i += 2
            } else if utf8[i] == 0x5C, i + 3 < utf8.count, utf8[i + 1] == 0x78,
                      let hi = hexNibble(utf8[i + 2]), let lo = hexNibble(utf8[i + 3]) {
                bytes.append((hi << 4) | lo)
                i += 4
            } else {
                bytes.append(utf8[i])
                i += 1
            }
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    private static func hexNibble(_ byte: UInt8) -> UInt8? {
        switch byte {
        case 0x30...0x39: byte - 0x30
        case 0x41...0x46: byte - 0x41 + 10
        case 0x61...0x66: byte - 0x61 + 10
        default: nil
        }
    }

    private func openPaths() -> Set<String>? {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        process.arguments = ["-b", "-n", "-P", "-u", String(getuid()), "-Fn"]
        var env = ProcessInfo.processInfo.environment
        env["LC_ALL"] = "C.UTF-8"
        process.environment = env
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationReason == .exit, process.terminationStatus == 0 else { return nil }
        let paths = Set(String(decoding: data, as: UTF8.self).split(separator: "\n")
            .filter { $0.hasPrefix("n/") }
            .map { Self.normalizedMatchPath(Self.unescapeLsofPath(String($0.dropFirst()))) })
        guard !paths.isEmpty else { return nil }
        return paths
    }
}
