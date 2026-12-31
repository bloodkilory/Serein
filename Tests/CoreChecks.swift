import AppKit
import Darwin
import Foundation

@main
struct CoreChecks {
    static func main() throws {
        if CommandLine.arguments.contains("--alloc-child") {
            let size = 24 * 1024 * 1024
            var buffer = [UInt8](repeating: 1, count: size)
            for i in stride(from: 0, to: size, by: 4096) { buffer[i] = UInt8(i & 0xff) }
            withExtendedLifetime(buffer) { Thread.sleep(forTimeInterval: 5) }
            return
        }
        L10n.overrideLanguage = "zh-Hans"
        defer { L10n.overrideLanguage = nil }
        let fm = FileManager.default
        let home = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("yuliang-check-\(UUID().uuidString)")
        try fm.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: home) }
        let tools = FileTools(home: home, systemApplications: home.appendingPathComponent("Applications"),
                              systemLibrary: home.appendingPathComponent("SystemLibrary"))
        let id = "local.yuliang.fixture"
        let app = home.appendingPathComponent("Applications/Sample.app")
        let contents = app.appendingPathComponent("Contents")
        try fm.createDirectory(at: contents, withIntermediateDirectories: true)
        let plist = try PropertyListSerialization.data(fromPropertyList: [
            "CFBundleIdentifier": id, "CFBundleName": "Sample", "CFBundlePackageType": "APPL",
            "CFBundleExecutable": "Sample"
        ], format: .xml, options: 0)
        try plist.write(to: contents.appendingPathComponent("Info.plist"))
        let executable = contents.appendingPathComponent("MacOS/Sample")
        try fm.createDirectory(at: executable.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: executable)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        let cache = home.appendingPathComponent("Library/Caches/\(id)")
        let lookalike = cache.deletingLastPathComponent().appendingPathComponent(id + ".helper")
        let prefs = home.appendingPathComponent("Library/Preferences/\(id).plist")
        let byHostDir = home.appendingPathComponent("Library/Preferences/ByHost")
        let byHostMatch = byHostDir.appendingPathComponent("\(id).12345678-1234-1234-1234-1234567890AB.plist")
        let byHostUnrelated = byHostDir.appendingPathComponent("\(id).helper.12345678-1234-1234-1234-1234567890AB.plist")
        let docs = home.appendingPathComponent("Library/Application Support/\(id)")
        let appScripts = home.appendingPathComponent("Library/Application Scripts/\(id)")
        let cookies = home.appendingPathComponent("Library/Cookies/\(id).binarycookies")
        let link = home.appendingPathComponent("Library/Logs/\(id)")
        for url in [cache, lookalike, docs, appScripts, byHostDir,
                    prefs.deletingLastPathComponent(), cookies.deletingLastPathComponent(),
                    link.deletingLastPathComponent()] {
            try fm.createDirectory(at: url, withIntermediateDirectories: true)
        }
        try Data("preferences".utf8).write(to: prefs)
        try Data("byhost".utf8).write(to: byHostMatch)
        try Data("other".utf8).write(to: byHostUnrelated)
        try Data("cookie".utf8).write(to: cookies)
        try fm.createSymbolicLink(at: link, withDestinationURL: lookalike)
        let apps = tools.installedApps().values
        require(apps.map(\.identifier) == [id], "识别测试应用，扫描得到 \(apps.map(\.identifier))")
        let helper = contents.appendingPathComponent("Helpers/Worker.app")
        let helperContents = helper.appendingPathComponent("Contents")
        try fm.createDirectory(at: helperContents, withIntermediateDirectories: true)
        try plist.write(to: helperContents.appendingPathComponent("Info.plist"))
        require(tools.application(at: helper) == nil, "应用包内的辅助程序不可单独卸载")
        let agents = home.appendingPathComponent("Library/LaunchAgents")
        try fm.createDirectory(at: agents, withIntermediateDirectories: true)
        let matchingAgent = agents.appendingPathComponent("local.custom.startup.plist")
        let disabledAgent = matchingAgent.appendingPathExtension("disabled")
        let unrelatedAgent = agents.appendingPathComponent("\(id).unrelated.plist")
        for (url, program) in [(matchingAgent, executable.path), (disabledAgent, executable.path),
                               (unrelatedAgent, executable.path + "Other")] {
            let data = try PropertyListSerialization.data(fromPropertyList: [
                "Label": "local.custom.startup", "ProgramArguments": [program]
            ], format: .xml, options: 0)
            try data.write(to: url)
        }
        let items = tools.uninstall(apps[0]).values
        require(Set(items.map { canonical($0.url) }) == Set([app, cache, prefs, byHostMatch, docs, appScripts, cookies, matchingAgent, disabledAgent].map(canonical)),
                "按 Bundle ID 和实际启动路径匹配，排除近似名称、无关 ByHost 和符号链接")
        require(items.first(where: { canonical($0.url) == canonical(app) })?.displayName == "Sample",
                "卸载主程序使用可读应用名")
        let resourcesDir = contents.appendingPathComponent("Resources")
        try fm.createDirectory(at: resourcesDir, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: resourcesDir.appendingPathComponent("LinkToPrefs"), withDestinationURL: prefs)
        let measuredAppSize = tools.bundleSize(at: app)
        let candidateAppSize = items.first(where: { canonical($0.url) == canonical(app) })?.bytes
        require(measuredAppSize != nil && measuredAppSize! > 0 && measuredAppSize == candidateAppSize,
                "应用体积与卸载主程序体积口径一致")
        require(tools.bundleSize(at: app, shouldCancel: { true }) == nil,
                "应用体积计算支持提前取消")
        require(items.first(where: { canonical($0.url) == canonical(prefs) })?.selectedByDefault == false, "偏好设置默认保留")
        require(items.first(where: { canonical($0.url) == canonical(byHostMatch) })?.selectedByDefault == false, "ByHost 偏好设置默认保留")
        require(items.first(where: { canonical($0.url) == canonical(docs) })?.selectedByDefault == false, "应用数据默认保留")
        require(items.first(where: { canonical($0.url) == canonical(appScripts) })?.selectedByDefault == false, "应用脚本容器默认保留")
        require(items.first(where: { canonical($0.url) == canonical(cookies) })?.selectedByDefault == false, "应用 Cookie 默认保留")
        try fm.moveItem(at: cache, to: cache.appendingPathExtension("old"))
        try fm.createDirectory(at: cache, withIntermediateDirectories: true)
        let oldCache = items.first { canonical($0.url) == canonical(cache) }!
        require(tools.move([oldCache], using: { _ in fatalError("替换后的路径不应被移动") }).failures.count == 1, "执行前识别被替换的目录")
        require(tools.move([oldCache], permanentDelete: true).failures.count == 1, "直接删除前同样识别被替换的目录")

        let outsideTarget = home.appendingPathComponent("KeepMe.txt")
        try Data("safe".utf8).write(to: outsideTarget)
        let directCandidate = FileTools(home: home, systemApplications: home.appendingPathComponent("Applications"),
                                        systemLibrary: home.appendingPathComponent("SystemLibrary"))
        let directAppDir = home.appendingPathComponent("Applications/DirectSample.app")
        let directContents = directAppDir.appendingPathComponent("Contents")
        try fm.createDirectory(at: directContents.appendingPathComponent("MacOS"), withIntermediateDirectories: true)
        let directID = "local.yuliang.direct"
        try PropertyListSerialization.data(fromPropertyList: [
            "CFBundleIdentifier": directID, "CFBundleName": "DirectSample", "CFBundlePackageType": "APPL",
            "CFBundleExecutable": "DirectSample"
        ], format: .xml, options: 0).write(to: directContents.appendingPathComponent("Info.plist"))
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: directContents.appendingPathComponent("MacOS/DirectSample"))
        let directAppCache = home.appendingPathComponent("Library/Caches/\(directID)")
        try fm.createDirectory(at: directAppCache, withIntermediateDirectories: true)
        try Data("bye".utf8).write(to: directAppCache.appendingPathComponent("temp.bin"))
        try fm.createSymbolicLink(at: directAppCache.appendingPathComponent("escape"), withDestinationURL: outsideTarget)
        let directApp = directCandidate.application(at: directAppDir)!
        let directItems = directCandidate.uninstall(directApp).values
        let reversedDirectItems = directItems.filter { $0.category != "应用程序" } + directItems.filter { $0.category == "应用程序" }
        var moveOrder: [String] = []
        _ = directCandidate.move(reversedDirectItems, uninstalling: directApp, using: { url in
            moveOrder.append(url.lastPathComponent)
        })
        require(moveOrder.first == directAppDir.lastPathComponent, "卸载执行前自动将主程序排在首位")
        let directResult = directCandidate.move(directItems, uninstalling: directApp, permanentDelete: true)
        require(directResult.hasSuccess && directResult.failures.isEmpty && directResult.moved.isEmpty
                && directResult.deleted.count == directItems.count,
                "直接删除将项目记入 deleted 而非 moved")
        require(!fm.fileExists(atPath: directAppDir.path) && !fm.fileExists(atPath: directAppCache.path)
                && fm.fileExists(atPath: outsideTarget.path),
                "直接删除不进废纸篓，且不顺着包内符号链接误删外部文件")

        let roAppDir = home.appendingPathComponent("Applications/ProtectedSample.app")
        let roContents = roAppDir.appendingPathComponent("Contents")
        try fm.createDirectory(at: roContents.appendingPathComponent("MacOS"), withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: [
            "CFBundleIdentifier": "local.yuliang.protected", "CFBundleName": "ProtectedSample",
            "CFBundlePackageType": "APPL", "CFBundleExecutable": "ProtectedSample"
        ], format: .xml, options: 0).write(to: roContents.appendingPathComponent("Info.plist"))
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: roContents.appendingPathComponent("MacOS/ProtectedSample"))
        let roCache = home.appendingPathComponent("Library/Caches/local.yuliang.protected")
        try fm.createDirectory(at: roCache, withIntermediateDirectories: true)
        try Data("keep".utf8).write(to: roCache.appendingPathComponent("item.bin"))
        let roApp = directCandidate.application(at: roAppDir)!
        let roItems = directCandidate.uninstall(roApp).values
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: roContents.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: roContents.path) }
        let roMove = directCandidate.move(roItems, uninstalling: roApp, permanentDelete: true)
        require(!roMove.hasSuccess && roMove.failures.count == 1
                && fm.fileExists(atPath: roAppDir.path) && fm.fileExists(atPath: roCache.path),
                "应用包内存在不可写子目录时在直接删除前整体拒绝，不误删残留文件")

        let reclaimCancelled = SystemMetrics.reclaimOutcome(exitStatus: 1, details: "User canceled. (-128)", before: 1000, after: 1000)
        require(!reclaimCancelled.succeeded && reclaimCancelled.cancelled && reclaimCancelled.message == "已取消清理。", "取消清理返回正确状态")
        let reclaimFailed = SystemMetrics.reclaimOutcome(exitStatus: 1, details: "", before: 1000, after: 1000)
        require(!reclaimFailed.succeeded && !reclaimFailed.cancelled && reclaimFailed.message == "清理内存失败。", "清理失败返回正确状态")
        let reclaimFreed = SystemMetrics.reclaimOutcome(exitStatus: 0, details: "", before: 2_000_000, after: 500_000)
        require(reclaimFreed.succeeded && reclaimFreed.freedBytes == 1_500_000
                && !reclaimFreed.message.contains("文件缓存") && !reclaimFreed.message.contains("回收"),
                "清理内存成功文案不包含文件缓存或回收")
        let reclaimFlat = SystemMetrics.reclaimOutcome(exitStatus: 0, details: "", before: 1_000_000, after: 1_000_000)
        require(reclaimFlat.succeeded && reclaimFlat.freedBytes == nil && reclaimFlat.message == "清理内存完成。",
                "无明显下降时简化展示清理内存完成")
        let reclaimNoise = SystemMetrics.reclaimOutcome(exitStatus: 0, details: "", before: 1_048_575, after: 0)
        require(reclaimNoise.succeeded && reclaimNoise.freedBytes == nil && reclaimNoise.message == "清理内存完成。",
                "微小波动（<1 MiB）不夸大报告已释放")
        let reclaimExactMiB = SystemMetrics.reclaimOutcome(exitStatus: 0, details: "", before: 1_048_576, after: 0)
        require(reclaimExactMiB.succeeded && reclaimExactMiB.freedBytes == 1_048_576,
                "达到 1 MiB 阈值按二进制单位报告已释放")
        require((SystemMetrics.fileBackedBytes() ?? 0) > 0, "进程内可读取当前文件页字节数")
        require(formatBytes(0) == "0 B", "零字节统一显示为 0 B")
        require(formatBytes(1_600_000_000) == "1.60 GB" && formatBytes(20_100_000_000) == "20.10 GB",
                "容量小数统一保留两位以便纵列对齐")
        require(formatMemoryBytes(25_769_803_776) == "24.00 GB" && formatMemoryBytes(0) == "0 B",
                "内存显示采用 1024 进制与活动监视器一致")
        require(formatCompactMemoryPair(used: 19_058_917_376, total: 25_769_803_776) == "17.75 / 24 GB"
                && formatCompactMemoryPair(used: 109_951_162_778, total: 137_438_953_472) == "102.4 / 128 GB",
                "概览紧凑内存比值省略重复单位与多余小数，避免与英文徽章并排截断")
        require(SystemMetrics.appFootprint(pid: getpid(), bundleURL: nil) != nil, "可读取当前进程树内存占用")
        let batchFootprints = SystemMetrics.appFootprints(for: [(pid: getpid(), bundleURL: nil)])
        require(batchFootprints[getpid()] != nil, "批量进程树快照可读取当前进程")
        // 校验多实例同包不重复计入，且包含非包内子进程（分配 24 MB 脏页以确保漏计子进程必然失败）
        let childProc = Process()
        childProc.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        childProc.arguments = ["--alloc-child"]
        try childProc.run()
        defer { if childProc.isRunning { childProc.terminate() } }
        usleep(250_000)
        let selfOnly = SystemMetrics.appFootprints(for: [
            (pid: getpid(), bundleURL: nil),
            (pid: childProc.processIdentifier, bundleURL: nil)
        ])
        let selfTree = SystemMetrics.appFootprints(for: [(pid: getpid(), bundleURL: nil)])
        let parentWithChild = selfTree[getpid()]
        let parentOnly = selfOnly[getpid()]
        let childBytes = selfOnly[childProc.processIdentifier]
        require(parentWithChild != nil && parentOnly != nil && childBytes != nil,
                "应能完整读取父子进程内存占用以核验去重汇总")
        require(childBytes! >= 16 * 1024 * 1024 && parentWithChild! >= parentOnly! + 16 * 1024 * 1024
                && abs(parentWithChild! - (parentOnly! + childBytes!)) < 8 * 1024 * 1024,
                "进程树汇总包含子进程且显式根之间不重复计入")

        // 校验 /private/var 与 /var 占用路径归一化及浏览器/Electron sibling 缓存占用检测
        let openMock: Set<String> = [
            "/private/var/folders/ab/cd/C/com.demo.app/data.bin",
            "/Users/demo/Library/Application Support/Google/Chrome/Default/Service Worker/Database/LOCK",
            "/Users/demo/Library/WebKit/com.demo.webview/WebsiteData/LOCK",
            "/Users/demo/Library/Containers/com.demo.sb/Data/Library/WebKit/WebsiteData/LOCK",
            "/Users/demo/Library/Safari/Bookmarks.plist",
            "/Users/demo/Library/Application Support/Antigravity/GPUCache/data_0",
            "/Users/demo/Library/Application Support/Claude/LOCK",
            "/Users/demo/Library/Application Support/微信开发者工具/LOCK",
            "/Users/demo/Library/Application Support/Codex/Default/LOCK",
            "/Users/demo/Library/Application Support/Firefox/Profiles/abc.default/.parentlock"
        ]
        require(FileTools.isPathInUse("/var/folders/ab/cd/C/com.demo.app", openFiles: openMock),
                "占用检测须兼容 /var 与 /private/var 前缀差异")
        require(!FileTools.isPathInUse("/var/folders/ab/cd/C/com.demo.app2", openFiles: openMock),
                "占用检测不得误撞近似前缀路径")
        require(FileTools.isJunkItemInUse("/Users/demo/Library/Application Support/Google/Chrome/Default/Service Worker/CacheStorage", openFiles: openMock),
                "Chrome Service Worker Database 打开时应判定 CacheStorage 正在使用")
        require(FileTools.isJunkItemInUse("/Users/demo/Library/Caches/Google/Chrome/Default/Code Cache", openFiles: openMock),
                "Chrome profile 打开时应判定同级 Code Cache 正在使用")
        require(FileTools.isJunkItemInUse("/Users/demo/Library/Application Support/Antigravity/Code Cache", openFiles: openMock),
                "Antigravity GPUCache 打开时应判定同级 Code Cache 正在使用")
        require(FileTools.isJunkItemInUse("/Users/demo/Library/Application Support/Antigravity/Partitions/hub/Cache", openFiles: openMock),
                "Antigravity 分区缓存应归属 Application Support/Antigravity 占用检查")
        require(FileTools.isJunkItemInUse("/Users/demo/Library/Application Support/Antigravity/Partitions/hub/Service Worker/CacheStorage", openFiles: openMock),
                "Antigravity 分区 Service Worker 缓存应归属 Application Support/Antigravity 占用检查")
        require(FileTools.isJunkItemInUse("/Users/demo/Library/Caches/Firefox/Profiles/abc.default/cache2", openFiles: openMock),
                "Firefox Application Support profile 锁打开时应判定 Caches 下对应缓存正在使用")
        let escapedWeChat = #"/Users/demo/Library/Application Support/\xe5\xbe\xae\xe4\xbf\xa1\xe5\xbc\x80\xe5\x8f\x91\xe8\x80\x85\xe5\xb7\xa5\xe5\x85\xb7/Cache"#
        require(FileTools.unescapeLsofPath(escapedWeChat) == "/Users/demo/Library/Application Support/微信开发者工具/Cache",
                "lsof 非 UTF-8 环境输出的 \\xNN 转义路径须正确还原")
        require(FileTools.unescapeLsofPath(#"/tmp/a\\x20b"#) == #"/tmp/a\x20b"#,
                "lsof 转义的双反斜杠 \\\\x20 须还原为字面 \\x20")
        require(FileTools.isJunkItemInUse("/Users/demo/Library/Application Support/Claude/Partitions/p/Service Worker/CacheStorage", openFiles: openMock),
                "Claude 分区 Service Worker 缓存应归属 Application Support/Claude 占用检查")
        require(FileTools.isJunkItemInUse("/Users/demo/Library/Caches/Codex/Default/Partitions/p/Cache", openFiles: openMock),
                "Codex 分区缓存应归属 Application Support/Codex 占用检查")
        require(FileTools.isJunkItemInUse("/Users/demo/Library/Application Support/Codex/GraphiteDawnCache", openFiles: openMock),
                "Codex GraphiteDawnCache 应归属 Application Support/Codex 占用检查")
        require(FileTools.isJunkItemInUse("/Users/demo/Library/Application Support/Codex/Default/GPUCache", openFiles: openMock),
                "Codex Default GPUCache 应归属 Application Support/Codex 占用检查")
        require(FileTools.isJunkItemInUse("/Users/demo/Library/Application Support/Codex/Default/Partitions/codex-browser-app/Service Worker/CacheStorage", openFiles: openMock),
                "Codex Default 分区 Service Worker 缓存应归属 Application Support/Codex 占用检查")
        require(FileTools.isJunkItemInUse("/Users/demo/Library/Application Support/Google/Chrome/Default/GPUCache", openFiles: openMock),
                "Chrome Default GPUCache 应归属对应 profile 占用检查")
        require(FileTools.isJunkItemInUse("/Users/demo/Library/Caches/com.demo.webview", openFiles: openMock),
                "WKWebView 应用打开 Library/WebKit 时应判定对应 Library/Caches 正在使用")
        require(FileTools.isJunkItemInUse("/Users/demo/Library/Containers/com.demo.sb/Data/Library/Caches", openFiles: openMock),
                "沙盒 WKWebView 应用打开容器内 WebKit 时应判定容器 Caches 正在使用")
        require(FileTools.isJunkItemInUse("/Users/demo/Library/Caches/com.apple.Safari/WebKitCache", openFiles: openMock),
                "Safari 运行打开 Library/Safari 时应判定 Safari WebKitCache 正在使用")
        require(FileTools.isJunkItemInUse("/Users/demo/Library/Application Support/微信开发者工具/Partitions/p/Cache", openFiles: openMock),
                "微信开发者工具分区缓存应归属 Application Support/微信开发者工具 占用检查")
        let launchctlOutput = """
        path = /private/var/folders/ab/cd/agent.plist
        program = /private/tmp/helper
        """
        require(FileTools.launchctlJobMatches(output: launchctlOutput,
                                              plistPath: "/var/folders/ab/cd/agent.plist",
                                              program: "/tmp/helper"),
                "launchctl path/program 双向兼容 /var、/tmp 与 /private 前缀差异")
        require(FileTools.unescapeLsofPath("/Users/demo/plain/path") == "/Users/demo/plain/path",
                "普通 ASCII 路径保持原样不变")
        require(FileTools.isJunkItemInUse("/Users/demo/Library/Caches/com.google.antigravity/Default/Cache", openFiles: openMock),
                "Antigravity Application Support 打开时应判定 Caches 下对应缓存正在使用")
        require(FileTools.isJunkItemInUse("/Users/demo/Library/Caches/Codex/Default/Cache", openFiles: openMock),
                "Codex Application Support profile 打开时应判定 Caches 下对应缓存正在使用")
        require(!FileTools.isJunkItemInUse("/Users/demo/Library/Caches/Google/Chrome/Profile 2/Cache", openFiles: openMock),
                "不同浏览器 profile 不应互相误判为占用")
        require(FileTools.isGenericVendorGroup("FN2V63AD2J.com.tencent", for: "com.tencent.qq"),
                "识别厂商级共享 App Group 并排除")
        require(FileTools.isGenericVendorGroup("fn2v63ad2j.com.tencent", for: "com.tencent.qq"),
                "厂商级共享 App Group 判断忽略大小写")
        require(!FileTools.isGenericVendorGroup("FN2V63AD2J.com.tencent.qq", for: "com.tencent.qq"),
                "应用专属 App Group 不应误判为厂商共享组")

        // 校验垃圾清理排除 GeoServices / WeType / GoogleUpdater / socket 目录 / 0 B 空目录，并识别新增缓存
        let protectedGeo = home.appendingPathComponent("Library/Caches/GeoServices")
        let protectedGameKit = home.appendingPathComponent("Library/Caches/GameKit")
        let protectedMozilla = home.appendingPathComponent("Library/Caches/Mozilla")
        let protectedShipIt = home.appendingPathComponent("Library/Caches/com.example.App.ShipIt")
        let protectedMSUpdater = home.appendingPathComponent("Library/Caches/com.microsoft.autoupdate2")
        let sparkleStaged = home.appendingPathComponent("Library/Caches/com.example.SparkleApp")
        let sparkleInstall = sparkleStaged.appendingPathComponent("org.sparkle-project.Sparkle/Installation")
        let protectedIME = home.appendingPathComponent("Library/Caches/WeType")
        let protectedUpdater = home.appendingPathComponent("Library/Caches/com.google.GoogleUpdater")
        let socketCache = home.appendingPathComponent("Library/Caches/cua-driver")
        let nestedSocketCache = home.appendingPathComponent("Library/Caches/nested-sock/sub")
        let pipCache = home.appendingPathComponent("Library/Caches/pip/http-v2")
        let swiftpmCache = home.appendingPathComponent("Library/Caches/org.swift.swiftpm")
        let emptyCache = home.appendingPathComponent("Library/Caches/flutter_engine")
        let uvCache = home.appendingPathComponent(".cache/uv")
        let clangCache = home.appendingPathComponent(".cache/clang")
        let brewDownloads = home.appendingPathComponent("Library/Caches/Homebrew/downloads")
        let tvosSupport = home.appendingPathComponent("Library/Developer/Xcode/tvOS DeviceSupport/AppleTV11,1 27.2.1 (24K157)/arm64e")
        let chromeSW = home.appendingPathComponent("Library/Application Support/Google/Chrome/Default/Service Worker/CacheStorage")
        let chromeHeadless = home.appendingPathComponent("Library/Caches/Google/Chrome-headless/scoped_dirABC/Default/Cache")
        let claudeCache = home.appendingPathComponent("Library/Application Support/Claude/Cache.noindex")
        let claudeCodeCache = home.appendingPathComponent("Library/Application Support/Claude/Code Cache")
        let claudePartCache = home.appendingPathComponent("Library/Application Support/Claude/Partitions/preview/Cache.noindex")
        let codexDawnCache = home.appendingPathComponent("Library/Application Support/Codex/GraphiteDawnCache")
        let codexGPUCache = home.appendingPathComponent("Library/Application Support/Codex/Default/GPUCache")
        let codexPartSW = home.appendingPathComponent("Library/Application Support/Codex/Default/Partitions/codex-browser-app/Service Worker/CacheStorage")
        let chromeRootDawn = home.appendingPathComponent("Library/Application Support/Google/Chrome/GraphiteDawnCache")
        let agPartSW = home.appendingPathComponent("Library/Application Support/Antigravity/Partitions/hub/Service Worker/CacheStorage")
        let containerCache = home.appendingPathComponent("Library/Containers/com.example.chat/Data/Library/Caches")
        let symbolCache = home.appendingPathComponent("Library/Developer/Xcode/DerivedData/SymbolCache.noindex")
        let claudeOldLog = home.appendingPathComponent("Library/Logs/Claude/main3.log")
        let claudeBaseLog = home.appendingPathComponent("Library/Logs/Claude/main.log")
        let simRotatedGzLog = home.appendingPathComponent("Library/Logs/CoreSimulator/system.log.0.gz")
        let pipxTimestampLog = home.appendingPathComponent("Library/Logs/pipx/cmd_2026-11-07_18.54.39.log")
        let daemonPIDLog = home.appendingPathComponent("Library/Logs/JetBrains/daemon-14594.log")
        let pythonToolLog = home.appendingPathComponent("Library/Logs/Tools/python3.log")
        let dirBaseLog = home.appendingPathComponent("Library/Logs/DirBase/worker.log")
        let dirBaseChildLog = home.appendingPathComponent("Library/Logs/DirBase/worker1.log")
        let codexOldLog = home.appendingPathComponent("Library/Logs/com.openai.codex/2026/12/01/app.log")
        for dir in [protectedGeo, protectedGameKit, protectedMozilla, protectedShipIt, protectedMSUpdater, sparkleInstall, protectedIME, protectedUpdater, socketCache, nestedSocketCache, pipCache, swiftpmCache, emptyCache, uvCache, clangCache,
                    brewDownloads, tvosSupport, chromeSW, chromeHeadless, claudeCache, claudeCodeCache, claudePartCache, codexDawnCache, codexGPUCache, codexPartSW, chromeRootDawn, agPartSW, containerCache, symbolCache,
                    claudeOldLog.deletingLastPathComponent(), simRotatedGzLog.deletingLastPathComponent(), pipxTimestampLog.deletingLastPathComponent(), daemonPIDLog.deletingLastPathComponent(), pythonToolLog.deletingLastPathComponent(), dirBaseLog, codexOldLog.deletingLastPathComponent()] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        try Data("geo".utf8).write(to: protectedGeo.appendingPathComponent("tile"))
        try Data("gk".utf8).write(to: protectedGameKit.appendingPathComponent("StoreBag"))
        try Data("mz".utf8).write(to: protectedMozilla.appendingPathComponent("update.mar"))
        try Data("si".utf8).write(to: protectedShipIt.appendingPathComponent("ShipIt_stderr.log"))
        try Data("ms".utf8).write(to: protectedMSUpdater.appendingPathComponent("cache"))
        try Data("pkg".utf8).write(to: sparkleInstall.appendingPathComponent("update.pkg"))
        try Data("ime".utf8).write(to: protectedIME.appendingPathComponent("dict"))
        try Data("upd".utf8).write(to: protectedUpdater.appendingPathComponent("bin"))
        try Data("12345".utf8).write(to: socketCache.appendingPathComponent("cua-driver.pid"))
        try Data("999".utf8).write(to: nestedSocketCache.appendingPathComponent("daemon.pid"))
        try Data("pip".utf8).write(to: pipCache.appendingPathComponent("wheel"))
        try Data("spm".utf8).write(to: swiftpmCache.appendingPathComponent("manifest"))
        try Data("uv".utf8).write(to: uvCache.appendingPathComponent("pkg"))
        try Data("clang".utf8).write(to: clangCache.appendingPathComponent("mod"))
        try Data("brew".utf8).write(to: brewDownloads.appendingPathComponent("bottle"))
        try Data("sym".utf8).write(to: tvosSupport.appendingPathComponent("sym"))
        try Data("sw".utf8).write(to: chromeSW.appendingPathComponent("entry"))
        try Data("hl".utf8).write(to: chromeHeadless.appendingPathComponent("data_0"))
        try Data("cl".utf8).write(to: claudeCache.appendingPathComponent("entry"))
        try Data("cc".utf8).write(to: claudeCodeCache.appendingPathComponent("entry"))
        try Data("cp".utf8).write(to: claudePartCache.appendingPathComponent("entry"))
        try Data("cd".utf8).write(to: codexDawnCache.appendingPathComponent("entry"))
        try Data("cg".utf8).write(to: codexGPUCache.appendingPathComponent("entry"))
        try Data("csw".utf8).write(to: codexPartSW.appendingPathComponent("entry"))
        try Data("chd".utf8).write(to: chromeRootDawn.appendingPathComponent("entry"))
        try Data("asw".utf8).write(to: agPartSW.appendingPathComponent("entry"))
        try Data("cc".utf8).write(to: containerCache.appendingPathComponent("entry"))
        try Data("sc".utf8).write(to: symbolCache.appendingPathComponent("entry"))
        let tenDaysAgo = Date(timeIntervalSinceNow: -10 * 86400)
        try Data("old".utf8).write(to: claudeOldLog)
        try Data("live".utf8).write(to: claudeBaseLog)
        try Data("gz".utf8).write(to: simRotatedGzLog)
        try Data("ts".utf8).write(to: pipxTimestampLog)
        try Data("pid".utf8).write(to: daemonPIDLog)
        try Data("py".utf8).write(to: pythonToolLog)
        try Data("wb".utf8).write(to: dirBaseChildLog)
        try Data("old".utf8).write(to: codexOldLog)
        try fm.setAttributes([.modificationDate: tenDaysAgo], ofItemAtPath: claudeOldLog.path)
        try fm.setAttributes([.modificationDate: tenDaysAgo], ofItemAtPath: simRotatedGzLog.path)
        try fm.setAttributes([.modificationDate: tenDaysAgo], ofItemAtPath: pipxTimestampLog.path)
        try fm.setAttributes([.modificationDate: tenDaysAgo], ofItemAtPath: daemonPIDLog.path)
        try fm.setAttributes([.modificationDate: tenDaysAgo], ofItemAtPath: pythonToolLog.path)
        try fm.setAttributes([.modificationDate: tenDaysAgo], ofItemAtPath: dirBaseChildLog.path)
        try fm.setAttributes([.modificationDate: tenDaysAgo], ofItemAtPath: codexOldLog.path)
        try fm.setAttributes([.modificationDate: tenDaysAgo], ofItemAtPath: symbolCache.path)
        try fm.setAttributes([.modificationDate: tenDaysAgo], ofItemAtPath: symbolCache.appendingPathComponent("entry").path)
        let extraJunk = tools.scanJunk(includeInstallers: true).values
        require(!extraJunk.contains { canonical($0.url) == canonical(protectedGeo) }, "排除系统定位缓存 GeoServices")
        require(!extraJunk.contains { canonical($0.url) == canonical(protectedGameKit) }, "排除系统框架缓存 GameKit")
        require(!extraJunk.contains { canonical($0.url) == canonical(protectedMozilla) }, "排除 Firefox 更新缓存 Mozilla")
        require(!extraJunk.contains { canonical($0.url) == canonical(protectedShipIt) }, "排除 Squirrel.Mac 更新缓存 *.ShipIt")
        require(!extraJunk.contains { canonical($0.url) == canonical(protectedMSUpdater) }, "排除共享更新器缓存 com.microsoft.autoupdate2")
        require(!extraJunk.contains { canonical($0.url) == canonical(sparkleStaged) }, "排除含待安装 Sparkle 更新包的缓存目录")
        require(!extraJunk.contains { canonical($0.url) == canonical(protectedIME) }, "排除输入法缓存 WeType")
        require(!extraJunk.contains { canonical($0.url) == canonical(protectedUpdater) }, "排除共享更新器缓存 GoogleUpdater")
        require(!extraJunk.contains { canonical($0.url) == canonical(socketCache) }, "排除含活跃 pid/sock 的目录")
        require(!extraJunk.contains { canonical($0.url) == canonical(nestedSocketCache.deletingLastPathComponent()) }, "递归排除子目录含活跃 pid/sock 的目录")
        require(extraJunk.first(where: { canonical($0.url) == canonical(pipCache) })?.category == "开发下载缓存", "pip 缓存归类至开发下载缓存")
        require(extraJunk.first(where: { canonical($0.url) == canonical(swiftpmCache) })?.category == "开发下载缓存"
                && extraJunk.first(where: { canonical($0.url) == canonical(swiftpmCache) })?.selectedByDefault == false,
                "SwiftPM 包缓存归类至开发下载缓存且默认不选中")
        require(!extraJunk.contains { canonical($0.url) == canonical(emptyCache) }, "排除 0 B 空缓存目录")
        require(extraJunk.first(where: { canonical($0.url) == canonical(chromeSW) })?.selectedByDefault == false
                && extraJunk.first(where: { canonical($0.url) == canonical(chromeSW) })?.displayName == "Chrome · Default Service Worker 缓存",
                "Chrome Service Worker CacheStorage 纳入、使用可读分区标签且默认不选中")
        let headlessRoot = home.appendingPathComponent("Library/Caches/Google/Chrome-headless")
        require(extraJunk.first(where: { canonical($0.url) == canonical(headlessRoot) })?.displayName == "Chrome Headless · 临时缓存",
                "Chrome Headless 临时目录聚合为单条可读项目")
        require(extraJunk.contains { canonical($0.url) == canonical(claudeCache) }, "识别 Claude Cache.noindex")
        require(extraJunk.contains { canonical($0.url) == canonical(claudeCodeCache) }, "识别非软链目录 Claude Code Cache")
        require(extraJunk.first(where: { canonical($0.url) == canonical(claudePartCache) })?.displayName == "Claude · preview Cache",
                "识别 Claude 分区缓存并使用可读分区名称")
        require(extraJunk.contains { canonical($0.url) == canonical(codexDawnCache) }
                && extraJunk.contains { canonical($0.url) == canonical(codexGPUCache) }
                && extraJunk.contains { canonical($0.url) == canonical(chromeRootDawn) },
                "识别 Codex 与 Chrome Application Support 下的 Dawn 与 GPU 缓存")
        require(extraJunk.first(where: { canonical($0.url) == canonical(codexPartSW) })?.selectedByDefault == false
                && extraJunk.first(where: { canonical($0.url) == canonical(codexPartSW) })?.displayName == "Codex · codex-browser-app Service Worker 缓存",
                "识别 Codex Default 分区 Service Worker 缓存并使用可读分区标签且默认不选中")
        require(extraJunk.first(where: { canonical($0.url) == canonical(agPartSW) })?.selectedByDefault == false,
                "识别 Antigravity 分区 Service Worker 缓存且默认不选中")
        require(extraJunk.contains { canonical($0.url) == canonical(containerCache) }, "识别容器内应用缓存")
        require(extraJunk.contains { canonical($0.url) == canonical(symbolCache) }, "识别 DerivedData SymbolCache.noindex")
        require(extraJunk.contains { canonical($0.url) == canonical(claudeOldLog) }, "识别 main3.log 轮转日志")
        require(extraJunk.contains { canonical($0.url) == canonical(simRotatedGzLog) }, "识别 .log.0.gz 轮转压缩日志")
        require(!extraJunk.contains { canonical($0.url) == canonical(pipxTimestampLog) }, "排除时间戳单次运行日志 cmd_YYYY-MM-DD_HH.MM.SS.log")
        require(!extraJunk.contains { canonical($0.url) == canonical(daemonPIDLog) }, "排除 PID 后缀日志 daemon-14594.log")
        require(!extraJunk.contains { canonical($0.url) == canonical(pythonToolLog) }, "排除无同名主日志的数字命名工具日志 python3.log")
        require(!extraJunk.contains { canonical($0.url) == canonical(dirBaseChildLog) }, "同名主日志路径为目录时不视为轮转日志")
        require(extraJunk.contains { canonical($0.url) == canonical(codexOldLog) }, "识别多级 Codex 过期日志")
        require(extraJunk.first(where: { canonical($0.url) == canonical(uvCache) })?.selectedByDefault == false, "uv 缓存纳入且默认不选中")
        require(extraJunk.first(where: { canonical($0.url) == canonical(clangCache) })?.selectedByDefault == true, "Clang 模块缓存默认选中")
        require(extraJunk.first(where: { canonical($0.url) == canonical(brewDownloads) })?.selectedByDefault == false, "Homebrew 下载缓存默认不选中")
        require(extraJunk.first(where: { canonical($0.url) == canonical(tvosSupport.deletingLastPathComponent()) })?.selectedByDefault == false,
                "tvOS DeviceSupport 纳入且默认不选中")
        let claudeLock = home.appendingPathComponent("Library/Application Support/Claude/LOCK")
        try Data("lock".utf8).write(to: claudeLock)
        let lockHandle = try FileHandle(forReadingFrom: claudeLock)
        defer { try? lockHandle.close() }
        let claudeCacheCandidate = extraJunk.first { canonical($0.url) == canonical(claudeCache) }!
        require(tools.move([claudeCacheCandidate], permanentDelete: true).failures.count == 1
                && fm.fileExists(atPath: claudeCache.path),
                "执行删除前阻止清理被同级应用锁占用的垃圾缓存")
        try lockHandle.close()
        // 垃圾清理同样支持直接删除
        let clangItem = extraJunk.first { canonical($0.url) == canonical(clangCache) }!
        let junkDirect = tools.move([clangItem], permanentDelete: true)
        require(junkDirect.deleted.count == 1 && junkDirect.moved.isEmpty && !fm.fileExists(atPath: clangCache.path),
                "垃圾清理直接删除成功且不进废纸篓")

        // 校验强力卸载扩展识别：PlugIns/*.appex、Contents/MacOS/*.app、Group Containers、Vendor/Product、open -a 启动项、系统启动项提示
        let extApp = home.appendingPathComponent("Applications/AcmeSuite.app")
        let extContents = extApp.appendingPathComponent("Contents")
        let plugIn = extContents.appendingPathComponent("PlugIns/Share.appex/Contents")
        let nestedMacOSApp = extContents.appendingPathComponent("MacOS/AcmeSub.app/Contents")
        let nestedResApp = extContents.appendingPathComponent("Resources/AcmeSpot.app/Contents")
        let nestedDeepResApp = extContents.appendingPathComponent("Resources/app/AcmeDeep.app/Contents")
        let nestedCliResApp = extContents.appendingPathComponent("Resources/codex-cli/AcmeCli.app/Contents")
        let fwResApp = extContents.appendingPathComponent("Frameworks/Demo.framework/Versions/A/Resources/AcmeFw.app/Contents")
        let fwDirectApp = extContents.appendingPathComponent("Frameworks/Demo.framework/Versions/A/AcmeDirect.app/Contents")
        let sharedUpdater = extContents.appendingPathComponent("Frameworks/GoogleUpdater.app/Contents")
        let sparkleHelper = extContents.appendingPathComponent("Frameworks/Sparkle.framework/Versions/B/Updater.app/Contents")
        try fm.createDirectory(at: extContents.appendingPathComponent("MacOS"), withIntermediateDirectories: true)
        try fm.createDirectory(at: plugIn.appendingPathComponent("MacOS"), withIntermediateDirectories: true)
        try fm.createDirectory(at: nestedMacOSApp.appendingPathComponent("MacOS"), withIntermediateDirectories: true)
        try fm.createDirectory(at: nestedResApp.appendingPathComponent("MacOS"), withIntermediateDirectories: true)
        try fm.createDirectory(at: nestedDeepResApp.appendingPathComponent("MacOS"), withIntermediateDirectories: true)
        try fm.createDirectory(at: nestedCliResApp.appendingPathComponent("MacOS"), withIntermediateDirectories: true)
        try fm.createDirectory(at: fwResApp.appendingPathComponent("MacOS"), withIntermediateDirectories: true)
        try fm.createDirectory(at: fwDirectApp.appendingPathComponent("MacOS"), withIntermediateDirectories: true)
        try fm.createDirectory(at: sharedUpdater.appendingPathComponent("MacOS"), withIntermediateDirectories: true)
        try fm.createDirectory(at: sparkleHelper.appendingPathComponent("MacOS"), withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: [
            "CFBundleIdentifier": "org.acme.Suite", "CFBundleName": "AcmeSuite",
            "CFBundleAlternateNames": ["AcmeAlt", "AcmeCollide", "GeoServices", "Knowledge"],
            "CFBundlePackageType": "APPL", "CFBundleExecutable": "AcmeSuite"
        ], format: .xml, options: 0).write(to: extContents.appendingPathComponent("Info.plist"))
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: extContents.appendingPathComponent("MacOS/AcmeSuite"))
        try PropertyListSerialization.data(fromPropertyList: [
            "CFBundleIdentifier": "org.acme.Suite.Share", "CFBundleName": "Share",
            "CFBundlePackageType": "XPC!", "CFBundleExecutable": "Share"
        ], format: .xml, options: 0).write(to: plugIn.appendingPathComponent("Info.plist"))
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: plugIn.appendingPathComponent("MacOS/Share"))
        try PropertyListSerialization.data(fromPropertyList: [
            "CFBundleIdentifier": "org.acme.sub", "CFBundleName": "AcmeSub",
            "CFBundlePackageType": "APPL", "CFBundleExecutable": "AcmeSub"
        ], format: .xml, options: 0).write(to: nestedMacOSApp.appendingPathComponent("Info.plist"))
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: nestedMacOSApp.appendingPathComponent("MacOS/AcmeSub"))
        try PropertyListSerialization.data(fromPropertyList: [
            "CFBundleIdentifier": "org.acme.spot", "CFBundleName": "AcmeSpot",
            "CFBundlePackageType": "APPL", "CFBundleExecutable": "AcmeSpot"
        ], format: .xml, options: 0).write(to: nestedResApp.appendingPathComponent("Info.plist"))
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: nestedResApp.appendingPathComponent("MacOS/AcmeSpot"))
        try PropertyListSerialization.data(fromPropertyList: [
            "CFBundleIdentifier": "org.acme.deep", "CFBundleName": "AcmeDeep",
            "CFBundlePackageType": "APPL", "CFBundleExecutable": "AcmeDeep"
        ], format: .xml, options: 0).write(to: nestedDeepResApp.appendingPathComponent("Info.plist"))
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: nestedDeepResApp.appendingPathComponent("MacOS/AcmeDeep"))
        try PropertyListSerialization.data(fromPropertyList: [
            "CFBundleIdentifier": "org.acme.cli", "CFBundleName": "AcmeCli",
            "CFBundlePackageType": "APPL", "CFBundleExecutable": "AcmeCli"
        ], format: .xml, options: 0).write(to: nestedCliResApp.appendingPathComponent("Info.plist"))
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: nestedCliResApp.appendingPathComponent("MacOS/AcmeCli"))
        try PropertyListSerialization.data(fromPropertyList: [
            "CFBundleIdentifier": "org.acme.fw", "CFBundleName": "AcmeFw",
            "CFBundlePackageType": "APPL", "CFBundleExecutable": "AcmeFw"
        ], format: .xml, options: 0).write(to: fwResApp.appendingPathComponent("Info.plist"))
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: fwResApp.appendingPathComponent("MacOS/AcmeFw"))
        try PropertyListSerialization.data(fromPropertyList: [
            "CFBundleIdentifier": "org.acme.fwdirect", "CFBundleName": "AcmeDirect",
            "CFBundlePackageType": "APPL", "CFBundleExecutable": "AcmeDirect"
        ], format: .xml, options: 0).write(to: fwDirectApp.appendingPathComponent("Info.plist"))
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: fwDirectApp.appendingPathComponent("MacOS/AcmeDirect"))
        let siblingApp = home.appendingPathComponent("Applications/AcmeTwin.app/Contents")
        try fm.createDirectory(at: siblingApp.appendingPathComponent("MacOS"), withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: [
            "CFBundleIdentifier": "org.acme.twin", "CFBundleName": "AcmeTwin",
            "CFBundleDisplayName": " AcmeCollide ",
            "CFBundlePackageType": "APPL", "CFBundleExecutable": "AcmeTwin"
        ], format: .xml, options: 0).write(to: siblingApp.appendingPathComponent("Info.plist"))
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: siblingApp.appendingPathComponent("MacOS/AcmeTwin"))
        try PropertyListSerialization.data(fromPropertyList: [
            "CFBundleIdentifier": "com.google.GoogleUpdater", "CFBundleName": "GoogleUpdater",
            "CFBundlePackageType": "APPL", "CFBundleExecutable": "GoogleUpdater"
        ], format: .xml, options: 0).write(to: sharedUpdater.appendingPathComponent("Info.plist"))
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: sharedUpdater.appendingPathComponent("MacOS/GoogleUpdater"))
        try PropertyListSerialization.data(fromPropertyList: [
            "CFBundleIdentifier": "org.sparkle-project.Sparkle.Updater", "CFBundleName": "Updater",
            "CFBundlePackageType": "APPL", "CFBundleExecutable": "Updater"
        ], format: .xml, options: 0).write(to: sparkleHelper.appendingPathComponent("Info.plist"))
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: sparkleHelper.appendingPathComponent("MacOS/Updater"))

        let extContainer = home.appendingPathComponent("Library/Containers/org.acme.Suite.Share")
        let macOSHelperContainer = home.appendingPathComponent("Library/Containers/org.acme.sub")
        let resHelperCache = home.appendingPathComponent("Library/Caches/org.acme.spot")
        let deepResHelperCache = home.appendingPathComponent("Library/Caches/org.acme.deep")
        let cliResHelperCache = home.appendingPathComponent("Library/Caches/org.acme.cli")
        let fwResHelperCache = home.appendingPathComponent("Library/Caches/org.acme.fw")
        let fwDirectHelperCache = home.appendingPathComponent("Library/Caches/org.acme.fwdirect")
        let altCache = home.appendingPathComponent("Library/Caches/AcmeAlt")
        let altSupport = home.appendingPathComponent("Library/Application Support/AcmeAlt")
        let collideSupport = home.appendingPathComponent("Library/Application Support/AcmeCollide")
        let subHTTPStorage = home.appendingPathComponent("Library/HTTPStorages/org.acme.Suite.Updater")
        let updaterCache = home.appendingPathComponent("Library/Caches/com.google.GoogleUpdater")
        let sparkleSharedCache = home.appendingPathComponent("Library/Caches/org.sparkle-project.Sparkle.Updater")
        let grpContainer = home.appendingPathComponent("Library/Group Containers/ABCD123456.org.acme.Suite")
        let grpPlist = home.appendingPathComponent("Library/Preferences/group.org.acme.Suite.plist")
        let vendorCache = home.appendingPathComponent("Library/Caches/Acme/Suite")
        let vendorSupport = home.appendingPathComponent("Library/Application Support/Acme/Suite")
        let customVendorCache = home.appendingPathComponent("Library/Caches/SoftAcme/AcmeSuite")
        let customVendorSupport = home.appendingPathComponent("Library/Application Support/SoftAcme/AcmeSuite")
        let protectedCloudKit = home.appendingPathComponent("Library/Caches/CloudKit")
        let protectedKnowledge = home.appendingPathComponent("Library/Application Support/Knowledge")
        let otherBundleVendorChild = home.appendingPathComponent("Library/Caches/\(id)/AcmeSuite")
        let otherAppSupportChild = home.appendingPathComponent("Library/Application Support/\(id).helper/AcmeSuite")
        let otherCacheUpperChild = home.appendingPathComponent("Library/Caches/\(id.uppercased()).helper/AcmeSuite")
        let caseSubCache = home.appendingPathComponent("Library/Caches/ORG.ACME.SUITE.CaseExtra")
        let namedSupport = home.appendingPathComponent("Library/Application Support/AcmeSuite")
        let subSupport = home.appendingPathComponent("Library/Application Support/org.acme.Suite.Updater")
        let unrelatedSub = home.appendingPathComponent("Library/Application Support/org.acme.SuiteOther")
        let openAgent = home.appendingPathComponent("Library/LaunchAgents/org.acme.open.plist")
        let openAfterArgsAgent = home.appendingPathComponent("Library/LaunchAgents/org.acme.afterargs.plist")
        let openUpdaterAssocAgent = home.appendingPathComponent("Library/LaunchAgents/org.acme.openupdater.plist")
        let openOtherAssocAgent = home.appendingPathComponent("Library/LaunchAgents/org.acme.openother.plist")
        let childAssocAgent = home.appendingPathComponent("Library/LaunchAgents/org.acme.childassoc.plist")
        let execSharedAssocAgent = home.appendingPathComponent("Library/LaunchAgents/org.acme.execshared.plist")
        let programOverrideAgent = home.appendingPathComponent("Library/LaunchAgents/org.acme.override.plist")
        let sharedUpdaterAssocAgent = home.appendingPathComponent("Library/LaunchAgents/org.acme.updaterassoc.plist")
        let sharedAssocAgent = home.appendingPathComponent("Library/LaunchAgents/org.acme.sharedassoc.plist")
        let stringAssocMatchAgent = home.appendingPathComponent("Library/LaunchAgents/org.acme.stringmatch.plist")
        let stringAssocOtherAgent = home.appendingPathComponent("Library/LaunchAgents/org.acme.stringother.plist")
        let sysDaemon = home.appendingPathComponent("SystemLibrary/LaunchDaemons/org.acme.Suite.helper.plist")
        let sysSharedDaemon = home.appendingPathComponent("SystemLibrary/LaunchDaemons/org.acme.Suite.shared.plist")
        let sysChildAssocDaemon = home.appendingPathComponent("SystemLibrary/LaunchDaemons/org.acme.Suite.childsys.plist")
        let sysSharedExecDaemon = home.appendingPathComponent("SystemLibrary/LaunchDaemons/org.acme.Suite.sharedexec.plist")
        let sysUpperDaemon = home.appendingPathComponent("SystemLibrary/LaunchDaemons/org.acme.Suite.upper.PLIST")
        let upperUserAgent = home.appendingPathComponent("Library/LaunchAgents/org.acme.upper.PLIST")
        for d in [extContainer, macOSHelperContainer, resHelperCache, deepResHelperCache, cliResHelperCache, fwResHelperCache, fwDirectHelperCache, altCache, altSupport, collideSupport, subHTTPStorage, updaterCache, sparkleSharedCache, grpContainer, vendorCache, vendorSupport, customVendorCache, customVendorSupport, protectedCloudKit, protectedKnowledge, otherBundleVendorChild, otherAppSupportChild, otherCacheUpperChild, caseSubCache,
                  namedSupport, subSupport, unrelatedSub, sysDaemon.deletingLastPathComponent()] {
            try fm.createDirectory(at: d, withIntermediateDirectories: true)
            try Data("x".utf8).write(to: d.appendingPathComponent("data"))
        }
        try Data("g".utf8).write(to: grpPlist)
        try PropertyListSerialization.data(fromPropertyList: [
            "Label": "org.acme.open", "ProgramArguments": ["open", "-a", extApp.path]
        ], format: .xml, options: 0).write(to: openAgent)
        try PropertyListSerialization.data(fromPropertyList: [
            "Label": "org.acme.afterargs", "ProgramArguments": ["/usr/bin/open", "/Applications/Other.app", "--args", "-a", extApp.path]
        ], format: .xml, options: 0).write(to: openAfterArgsAgent)
        try PropertyListSerialization.data(fromPropertyList: [
            "Label": "org.acme.override", "Program": "/bin/sh", "ProgramArguments": ["open", "-a", extApp.path]
        ], format: .xml, options: 0).write(to: programOverrideAgent)
        try PropertyListSerialization.data(fromPropertyList: [
            "Label": "org.acme.updaterassoc", "ProgramArguments": ["/bin/sh", "-c", "exit 0"],
            "AssociatedBundleIdentifiers": ["org.acme.Suite", "com.google.GoogleUpdater.wake"]
        ], format: .xml, options: 0).write(to: sharedUpdaterAssocAgent)
        try PropertyListSerialization.data(fromPropertyList: [
            "Label": "org.acme.sharedassoc", "ProgramArguments": ["/bin/sh", "-c", "exit 0"],
            "AssociatedBundleIdentifiers": ["org.acme.Suite", id]
        ], format: .xml, options: 0).write(to: sharedAssocAgent)
        try PropertyListSerialization.data(fromPropertyList: [
            "Label": "org.acme.stringmatch", "ProgramArguments": ["/bin/sh", "-c", "exit 0"],
            "AssociatedBundleIdentifiers": "org.acme.Suite"
        ], format: .xml, options: 0).write(to: stringAssocMatchAgent)
        try PropertyListSerialization.data(fromPropertyList: [
            "Label": "org.acme.stringother",
            "ProgramArguments": [extContents.appendingPathComponent("MacOS/AcmeSuite").path],
            "AssociatedBundleIdentifiers": id
        ], format: .xml, options: 0).write(to: stringAssocOtherAgent)
        try PropertyListSerialization.data(fromPropertyList: [
            "Label": "org.acme.openupdater", "ProgramArguments": ["open", "-a", extApp.path],
            "AssociatedBundleIdentifiers": ["org.acme.Suite", "com.google.GoogleUpdater.wake"]
        ], format: .xml, options: 0).write(to: openUpdaterAssocAgent)
        try PropertyListSerialization.data(fromPropertyList: [
            "Label": "org.acme.openother", "ProgramArguments": ["open", "-a", extApp.path],
            "AssociatedBundleIdentifiers": ["org.acme.Suite", id]
        ], format: .xml, options: 0).write(to: openOtherAssocAgent)
        try PropertyListSerialization.data(fromPropertyList: [
            "Label": "org.acme.childassoc",
            "ProgramArguments": [extContents.appendingPathComponent("MacOS/AcmeSuite").path],
            "AssociatedBundleIdentifiers": ["org.acme.Suite", "\(id.uppercased()).Helper"]
        ], format: .xml, options: 0).write(to: childAssocAgent)
        try PropertyListSerialization.data(fromPropertyList: [
            "Label": "org.acme.execshared", "ProgramArguments": [extContents.appendingPathComponent("MacOS/AcmeSuite").path],
            "AssociatedBundleIdentifiers": ["org.acme.Suite", id]
        ], format: .xml, options: 0).write(to: execSharedAssocAgent)
        try PropertyListSerialization.data(fromPropertyList: [
            "Label": "org.acme.Suite.helper", "ProgramArguments": ["/bin/sh", "-c", "exit 0"]
        ], format: .xml, options: 0).write(to: sysDaemon)
        try PropertyListSerialization.data(fromPropertyList: [
            "Label": "org.acme.Suite.shared", "ProgramArguments": ["/bin/sh", "-c", "exit 0"],
            "AssociatedBundleIdentifiers": ["org.acme.Suite", id]
        ], format: .xml, options: 0).write(to: sysSharedDaemon)
        try PropertyListSerialization.data(fromPropertyList: [
            "Label": "org.acme.Suite.childsys", "ProgramArguments": ["/bin/sh", "-c", "exit 0"],
            "AssociatedBundleIdentifiers": ["org.acme.Suite", "\(id.uppercased()).Helper"]
        ], format: .xml, options: 0).write(to: sysChildAssocDaemon)
        try PropertyListSerialization.data(fromPropertyList: [
            "Label": "org.acme.Suite.sharedexec",
            "ProgramArguments": [extContents.appendingPathComponent("MacOS/AcmeSuite").path],
            "AssociatedBundleIdentifiers": ["org.acme.Suite", id]
        ], format: .xml, options: 0).write(to: sysSharedExecDaemon)
        try PropertyListSerialization.data(fromPropertyList: [
            "Label": "org.acme.Suite.upper", "ProgramArguments": ["/bin/sh", "-c", "exit 0"]
        ], format: .xml, options: 0).write(to: sysUpperDaemon)
        try PropertyListSerialization.data(fromPropertyList: [
            "Label": "org.acme.upper",
            "ProgramArguments": [extContents.appendingPathComponent("MacOS/AcmeSuite").path]
        ], format: .xml, options: 0).write(to: upperUserAgent)

        try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: protectedCloudKit.path)
        try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: protectedKnowledge.path)
        defer {
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: protectedCloudKit.path)
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: protectedKnowledge.path)
        }
        let extInstalled = tools.application(at: extApp)!
        let extScan = tools.uninstall(extInstalled)
        let extItems = extScan.values
        let extFound = Set(extItems.map { canonical($0.url) })
        for expected in [extApp, extContainer, macOSHelperContainer, resHelperCache, deepResHelperCache, cliResHelperCache, fwResHelperCache, fwDirectHelperCache, altCache, altSupport, subHTTPStorage, grpContainer, grpPlist,
                         vendorCache, vendorSupport, customVendorCache, customVendorSupport, caseSubCache, namedSupport, subSupport, openAgent, upperUserAgent, stringAssocMatchAgent, sysDaemon, sysUpperDaemon] {
            require(extFound.contains(canonical(expected)), "卸载应识别关联项：\(expected.path)")
        }
        require(!extFound.contains(canonical(home.appendingPathComponent("Library/Caches/GeoServices")))
                && !extFound.contains(canonical(home.appendingPathComponent("Library/Application Support/Knowledge"))),
                "卸载顶层应用名匹配应跳过系统/共享目录 GeoServices 与 Knowledge")
        require(!extFound.contains(canonical(otherBundleVendorChild)),
                "卸载厂商子目录匹配应跳过其他已安装应用的 Bundle ID 目录")
        require(!extFound.contains(canonical(otherAppSupportChild))
                && !extFound.contains(canonical(otherCacheUpperChild)),
                "卸载厂商子目录匹配应按大小写无关排除其他应用子 Bundle ID 目录")
        require(!extFound.contains(canonical(childAssocAgent))
                && !extFound.contains(canonical(sysChildAssocDaemon)),
                "启动项排除应按大小写无关识别其他应用的子 Bundle ID 关联项")
        require(extItems.first(where: { canonical($0.url) == canonical(customVendorSupport) })?.selectedByDefault == false,
                "跨厂商子目录应用数据默认不选中")
        require(!extScan.inaccessible.contains(protectedCloudKit.path)
                && !extScan.inaccessible.contains(protectedKnowledge.path),
                "卸载厂商子目录扫描应跳过无关受保护目录以免误报未检查")
        require(!extFound.contains(canonical(stringAssocOtherAgent)), "单字符串 AssociatedBundleIdentifiers 指向其他应用时同样排除")
        require(!extFound.contains(canonical(collideSupport)), "卸载不得误收与其他应用显示名重名（含首尾空白）的数据目录")
        require(!extFound.contains(canonical(openUpdaterAssocAgent)), "open -a 匹配分支同样排除关联共享更新器的启动项")
        require(!extFound.contains(canonical(sysSharedDaemon)), "系统级启动项提示排除同时关联其他已安装应用的守护进程")
        require(!extFound.contains(canonical(sysSharedExecDaemon)), "系统级启动项提示 matchesExec 分支同样排除同时关联其他已安装应用的守护进程")
        require(!extFound.contains(canonical(unrelatedSub)), "卸载不得误伤近似前缀目录：\(unrelatedSub.path)")
        require(!extFound.contains(canonical(updaterCache)), "卸载不得将共享更新器纳入删除列表")
        require(!extFound.contains(canonical(sparkleSharedCache)), "卸载不得将 Sparkle 共享更新器组件纳入删除列表")
        require(!extFound.contains(canonical(sharedAssocAgent)), "卸载不得纳入同时关联其他已安装应用的启动项")
        require(!extFound.contains(canonical(openAfterArgsAgent)), "不得将 open --args 之后的 -a 误判为目标应用")
        require(!extFound.contains(canonical(programOverrideAgent)), "Program 覆盖 ProgramArguments[0] 时不得误判为 open -a 启动项")
        require(!extFound.contains(canonical(sharedUpdaterAssocAgent)), "卸载不得纳入同时关联共享更新器的启动项")
        require(!extFound.contains(canonical(openOtherAssocAgent)), "open -a 匹配分支同样排除关联其他已安装应用的启动项")
        require(!extFound.contains(canonical(execSharedAssocAgent)), "可执行文件匹配分支同样排除关联其他已安装应用的启动项")
        require(extItems.first(where: { canonical($0.url) == canonical(sysDaemon) })?.blockedReason != nil,
                "系统级启动项仅作只读提示不可直接勾选删除")
        require(extItems.first(where: { canonical($0.url) == canonical(vendorSupport) })?.selectedByDefault == false,
                "Vendor/Product 应用数据默认不选中")
        require(extItems.count == Set(extItems.map(\.id)).count, "卸载结果列表无重复路径")

        let downloads = home.appendingPathComponent("Downloads")
        try fm.createDirectory(at: downloads, withIntermediateDirectories: true)
        let original = downloads.appendingPathComponent("Installer.dmg")
        let copy = downloads.appendingPathComponent("Installer (1).dmg")
        let unrelated = downloads.appendingPathComponent("Installer (2).dmg")
        try Data("abcd".utf8).write(to: original)
        try Data("abcd".utf8).write(to: copy)
        try Data("efgh".utf8).write(to: unrelated)
        let duplicates = tools.scanJunk(includeInstallers: true).values.filter { $0.category == "重复安装包" }
        require(duplicates.map { canonical($0.url) } == [canonical(copy)],
                "逐字节确认重复安装包，得到 \(duplicates.map { $0.url.lastPathComponent })")
        require(duplicates.first?.selectedByDefault == true, "逐字节确认的重复安装包默认选中")
        try Data("ijkl".utf8).write(to: original)
        require(tools.move(duplicates, using: { _ in fatalError("找不到同内容原件时不应移动") }).failures.count == 1,
                "执行前重新确认保留副本")

        let old = Date(timeIntervalSinceNow: -40 * 86400)
        let reports = home.appendingPathComponent("Library/Logs/DiagnosticReports")
        try fm.createDirectory(at: reports, withIntermediateDirectories: true)
        let crash = reports.appendingPathComponent("old.ips")
        let recent = reports.appendingPathComponent("recent.ips")
        try Data("old crash".utf8).write(to: crash)
        try Data("new crash".utf8).write(to: recent)
        try fm.setAttributes([.modificationDate: old], ofItemAtPath: crash.path)
        let packet = prefs.deletingLastPathComponent().appendingPathComponent("LemonMonitor_packet.dat")
        let populatedPacket = prefs.deletingLastPathComponent().appendingPathComponent("LemonUpdate_packet.dat")
        try Data().write(to: packet)
        try Data("keep".utf8).write(to: populatedPacket)
        let sysReports = home.appendingPathComponent("SystemLibrary/Logs/DiagnosticReports")
        try fm.createDirectory(at: sysReports, withIntermediateDirectories: true)
        let sysCrash = sysReports.appendingPathComponent("system-old.ips")
        try Data("sys crash".utf8).write(to: sysCrash)
        try fm.setAttributes([.modificationDate: old], ofItemAtPath: sysCrash.path)
        let oldInstaller = downloads.appendingPathComponent("Standalone.dmg")
        try Data("dmg-content".utf8).write(to: oldInstaller)
        try fm.setAttributes([.modificationDate: old], ofItemAtPath: oldInstaller.path)
        let junk = tools.scanJunk(includeInstallers: true).values
        require(junk.contains { canonical($0.url) == canonical(crash) }
                && !junk.contains { canonical($0.url) == canonical(recent) }, "只认过期诊断日志")
        require(junk.first(where: { canonical($0.url) == canonical(crash) })?.selectedByDefault == true,
                "用户级过期诊断日志默认选中")
        require(junk.first(where: { canonical($0.url) == canonical(sysCrash) })?.selectedByDefault == false,
                "系统级诊断日志默认保留由用户勾选")
        require(junk.first(where: { canonical($0.url) == canonical(oldInstaller) })?.selectedByDefault == false,
                "独立安装文件默认不选中")
        require(junk.first(where: { $0.url == packet })?.selectedByDefault == true,
                "用户级空卸载残留默认选中")
        require(junk.contains { $0.url == packet } && !junk.contains { $0.url == populatedPacket },
                "卸载残留只匹配已知空文件")
        let picked = junk.filter { canonical($0.url) == canonical(crash) }
        let staging = home.appendingPathComponent("Moved")
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        let firstMove = tools.move(picked) { url in
            try fm.moveItem(at: url, to: staging.appendingPathComponent(url.lastPathComponent))
        }
        require(firstMove.moved.count == 1 && firstMove.failures.isEmpty && !fm.fileExists(atPath: crash.path),
                "成功移动后逐项报告")
        let partialMove = tools.move(picked + [oldCache]) { url in
            try fm.moveItem(at: url, to: staging.appendingPathComponent(url.lastPathComponent))
        }
        require(!partialMove.hasSuccess && partialMove.failures.count == 2, "重复与替换目录均应失败")
        let deniedJunkCache = home.appendingPathComponent("Library/Containers/com.example.denied/Data/Library/Caches")
        let deniedParentLibrary = home.appendingPathComponent("Library/Containers/com.example.deniedparent/Data/Library")
        let deniedParentCache = deniedParentLibrary.appendingPathComponent("Caches")
        try fm.createDirectory(at: deniedJunkCache, withIntermediateDirectories: true)
        try fm.createDirectory(at: deniedParentCache, withIntermediateDirectories: true)
        let espressifRoot = home.appendingPathComponent("Library/Caches/Espressif")
        let espressifCM = espressifRoot.appendingPathComponent("ComponentManager")
        let claude3pRoot = home.appendingPathComponent("Library/Application Support/Claude-3p")
        let claude3pDawn = claude3pRoot.appendingPathComponent("GraphiteDawnCache")
        let claude3pCode = claude3pRoot.appendingPathComponent("Code Cache")
        let claude3pGPU = claude3pRoot.appendingPathComponent("GPUCache")
        let claude3pVM = claude3pRoot.appendingPathComponent("vm_bundles")
        let sysCodexOldLog = home.appendingPathComponent("SystemLibrary/Logs/com.openai.codex/2026/12/01/old.log")
        let roJunkCache = home.appendingPathComponent("Library/Caches/com.example.rojunk")
        let roJunkSub = roJunkCache.appendingPathComponent("sub")
        let sparseJunkCache = home.appendingPathComponent("Library/Caches/com.example.sparse")
        let sparseLog = home.appendingPathComponent("Library/Logs/DiagnosticReports/sparse.ips")
        for dir in [espressifCM, claude3pDawn, claude3pCode, claude3pGPU, claude3pVM, sysCodexOldLog.deletingLastPathComponent(), roJunkSub, sparseJunkCache] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        try Data("keep".utf8).write(to: espressifRoot.appendingPathComponent("other.bin"))
        try Data("cm".utf8).write(to: espressifCM.appendingPathComponent("cache.bin"))
        try Data("d".utf8).write(to: claude3pDawn.appendingPathComponent("data"))
        try Data("c".utf8).write(to: claude3pCode.appendingPathComponent("data"))
        try Data("g".utf8).write(to: claude3pGPU.appendingPathComponent("data"))
        try Data("vm".utf8).write(to: claude3pVM.appendingPathComponent("vm.img"))
        try Data("sys".utf8).write(to: sysCodexOldLog)
        try fm.setAttributes([.modificationDate: old], ofItemAtPath: sysCodexOldLog.path)
        try Data("ro".utf8).write(to: roJunkSub.appendingPathComponent("file.bin"))
        try Data("0123456789".utf8).write(to: sparseJunkCache.appendingPathComponent("real.bin"))
        let sparseHole = sparseJunkCache.appendingPathComponent("hole.bin")
        for holeURL in [sparseHole, sparseLog] {
            let fd = open(holeURL.path, O_CREAT | O_RDWR | O_TRUNC, 0o644)
            require(fd >= 0 && ftruncate(fd, 4 * 1024 * 1024) == 0, "创建稀疏测试文件失败")
            close(fd)
        }
        try fm.setAttributes([.modificationDate: old], ofItemAtPath: sparseLog.path)
        let sparseApp = home.appendingPathComponent("Applications/SparseSample.app")
        let sparseContents = sparseApp.appendingPathComponent("Contents")
        try fm.createDirectory(at: sparseContents.appendingPathComponent("MacOS"), withIntermediateDirectories: true)
        try fm.createDirectory(at: sparseContents.appendingPathComponent("Resources"), withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: [
            "CFBundleIdentifier": "local.yuliang.sparse", "CFBundleName": "SparseSample",
            "CFBundlePackageType": "APPL", "CFBundleExecutable": "SparseSample"
        ], format: .xml, options: 0).write(to: sparseContents.appendingPathComponent("Info.plist"))
        try Data("0123456789".utf8).write(to: sparseContents.appendingPathComponent("MacOS/SparseSample"))
        let sparseAppHole = sparseContents.appendingPathComponent("Resources/hole.bin")
        let appHoleFD = open(sparseAppHole.path, O_CREAT | O_RDWR | O_TRUNC, 0o644)
        require(appHoleFD >= 0 && ftruncate(appHoleFD, 4 * 1024 * 1024) == 0, "创建应用包稀疏测试文件失败")
        close(appHoleFD)
        let sparseAppObj = tools.application(at: sparseApp)!
        let sparseBundleBytes = tools.bundleSize(at: sparseApp)
        let sparseAppCandidateBytes = tools.uninstall(sparseAppObj).values.first { canonical($0.url) == canonical(sparseApp) }?.bytes
        require(sparseBundleBytes != nil && sparseBundleBytes! < 1_000_000 && sparseBundleBytes == sparseAppCandidateBytes,
                "稀疏文件应按实际占用字节统计且应用列表与卸载体积口径一致")
        try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: deniedJunkCache.path)
        try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: deniedParentLibrary.path)
        defer {
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: deniedJunkCache.path)
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: deniedParentLibrary.path)
        }
        let deniedScan = tools.scanJunk()
        require(deniedScan.inaccessible.contains { FileTools.normalizedMatchPath($0) == FileTools.normalizedMatchPath(deniedJunkCache.path) },
                "垃圾扫描遇到无权限容器缓存时应准确记入未检查列表")
        require(deniedScan.inaccessible.contains { FileTools.normalizedMatchPath($0) == FileTools.normalizedMatchPath(deniedParentCache.path) },
                "父目录不可读时 FileStamp.inspect 应将容器缓存记入未检查列表")
        require(deniedScan.values.contains { canonical($0.url) == canonical(espressifCM) && $0.selectedByDefault }
                && !deniedScan.values.contains { canonical($0.url) == canonical(espressifRoot) },
                "仅将 Espressif/ComponentManager 纳入开发缓存，跳过 Espressif 根目录")
        for c3p in [claude3pDawn, claude3pCode, claude3pGPU] {
            require(deniedScan.values.contains { canonical($0.url) == canonical(c3p) && $0.selectedByDefault },
                    "识别 Claude-3p 可安全重建缓存：\(c3p.lastPathComponent)")
        }
        require(!deniedScan.values.contains { canonical($0.url) == canonical(claude3pVM) },
                "不得纳入 Claude-3p vm_bundles")
        require(!deniedScan.values.contains { canonical($0.url) == canonical(sysCodexOldLog) },
                "不得将系统日志目录内的 com.openai.codex 日志误判为用户 Codex 过期日志")
        require(!deniedScan.values.contains { canonical($0.url) == canonical(sparseLog) },
                "零实际占用的稀疏诊断日志不应虚报为可回收空间")
        let sparseJunkItem = deniedScan.values.first { canonical($0.url) == canonical(sparseJunkCache) }
        require(sparseJunkItem != nil && sparseJunkItem!.bytes == 10,
                "稀疏目录应按实际占用字节统计，得到 \(String(describing: sparseJunkItem?.bytes))")
        let roJunkItem = deniedScan.values.first { canonical($0.url) == canonical(roJunkCache) }!
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: roJunkSub.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: roJunkSub.path) }
        let roJunkMove = tools.move([roJunkItem], permanentDelete: true)
        require(roJunkMove.failures.count == 1 && roJunkMove.deleted.isEmpty
                && fm.fileExists(atPath: roJunkSub.appendingPathComponent("file.bin").path),
                "非卸载模式下直接删除同样应在执行前拒绝不可写子目录")

        let staleCopy = home.appendingPathComponent("Library/Logs/DiagnosticReports/second.ips")
        try Data("s".utf8).write(to: staleCopy)
        try fm.setAttributes([.modificationDate: old], ofItemAtPath: staleCopy.path)
        let secondPicked = tools.scanJunk(includeInstallers: true).values.filter { canonical($0.url) == canonical(staleCopy) }
        let mixedMove = tools.move(secondPicked + [oldCache]) { url in
            try fm.moveItem(at: url, to: staging.appendingPathComponent(url.lastPathComponent))
        }
        require(mixedMove.hasSuccess && mixedMove.moved.count == 1 && mixedMove.failures.count == 1,
                "部分成功部分失败时准确返回混合结果")
        require(tools.move(picked, using: { _ in fatalError("不能重复移动") }).failures.count == 1, "重复执行报告已变化")

        let chromeCache = home.appendingPathComponent("Library/Caches/Google/Chrome/Default/Cache")
        try fm.createDirectory(at: chromeCache, withIntermediateDirectories: true)
        try Data("cache".utf8).write(to: chromeCache.appendingPathComponent("data_0"))
        let derivedDir = home.appendingPathComponent("Library/Developer/Xcode/DerivedData/Demo-abcdefghijklmnopqrstuvwxyzab/Build/Intermediates.noindex")
        try fm.createDirectory(at: derivedDir, withIntermediateDirectories: true)
        let derivedFile = derivedDir.appendingPathComponent("build.o")
        try Data("obj".utf8).write(to: derivedFile)
        let oldDerivedDate = Date(timeIntervalSinceNow: -2 * 86400)
        try fm.setAttributes([.modificationDate: oldDerivedDate], ofItemAtPath: derivedFile.path)
        try fm.setAttributes([.modificationDate: oldDerivedDate], ofItemAtPath: derivedDir.path)
        let simID = UUID()
        let simDir = home.appendingPathComponent("Library/Developer/CoreSimulator/Devices/\(simID.uuidString)")
        try fm.createDirectory(at: simDir, withIntermediateDirectories: true)
        let simPlist = try PropertyListSerialization.data(fromPropertyList: [
            "name": "iPhone 16 Pro", "state": 1
        ], format: .xml, options: 0)
        try simPlist.write(to: simDir.appendingPathComponent("device.plist"))
        let semanticJunk = tools.scanJunk().values
        require(semanticJunk.first(where: { canonical($0.url) == canonical(chromeCache) })?.displayName == "Chrome · Default Cache",
                "浏览器缓存使用可读名称")
        require(semanticJunk.first(where: { canonical($0.url) == canonical(chromeCache) })?.selectedByDefault == true,
                "浏览器缓存默认选中")
        require(semanticJunk.first(where: { canonical($0.url) == canonical(derivedDir) })?.displayName == "Demo · Intermediates",
                "Xcode 构建中间文件剥离哈希后缀")
        require(semanticJunk.first(where: { canonical($0.url) == canonical(derivedDir) })?.selectedByDefault == true,
                "Xcode 构建中间文件默认选中")
        require(semanticJunk.first(where: { canonical($0.url) == canonical(simDir) })?.displayName == "iPhone 16 Pro",
                "模拟器主标题显示设备名而非 UUID")
        require(semanticJunk.first(where: { canonical($0.url) == canonical(simDir) })?.selectedByDefault == false,
                "模拟器设备永久删除，默认不选中")

        require(MemoryPressure(level: 1) == .normal && MemoryPressure(level: 2) == .warning
                && MemoryPressure(level: 4) == .critical && MemoryPressure(level: 16) == nil,
                "内存压力按系统状态映射")
        require(DiskSpace(total: 1_000, available: 400).usedFraction == 0.6, "磁盘条显示已用比例")
        require(DiskSpace(total: 0, available: 0).usedFraction == nil, "读不到容量时显示未知")
        require(MemoryUsage(total: 100, used: 70).percent == 70, "内存占用显示百分比")
        let barIndices = 0..<StatusGlyph.memoryBars
        require(barIndices.map { StatusGlyph.barFill($0, memory: 0.7) } == [1, 1, 1, 1, 1, 1, 1, 0, 0, 0],
                "70% 点亮七格")
        require(barIndices.map { StatusGlyph.barFill($0, memory: 0.75) } == [1, 1, 1, 1, 1, 1, 1, 0.5, 0, 0],
                "75% 点亮七格半")
        require(barIndices.allSatisfy { StatusGlyph.barFill($0, memory: 0) == 0 }, "空内存条")
        require(barIndices.allSatisfy { StatusGlyph.barFill($0, memory: 1) == 1 }, "满内存条")
        let reading = StatusGlyph(used: 0.849, memory: 0.75)
        require(reading.hasSameReading(as: StatusGlyph(used: 0.848, memory: 0.752)),
                "百分比和颜色不变时跳过重绘")
        require(!reading.hasSameReading(as: StatusGlyph(used: 0.851, memory: 0.75)),
                "磁盘颜色越过阈值时即使读数相同也要重绘")
        require(!reading.hasSameReading(as: StatusGlyph(used: 0.849, memory: 0.756))
                && !reading.hasSameReading(as: StatusGlyph(used: 0.849, memory: nil)),
                "内存整数读数变化或暂不可用时重绘")
        require(StatusGlyph.itemWidth == 49 && MeterNumerals.path(for: "100", height: 7.5).boundingBoxOfPath.width + 1.22 + 1.35 < 24.75,
                "三位内存读数完整装进内存条中央")
        require(MeterNumerals.path(for: "100", height: 4.65, spacing: 1.05).boundingBoxOfPath.width + 0.88 < 10.42,
                "磁盘满载的三位数字无需横向压扁即可装进圆环")
        require(MeterNumerals.path(for: "99", height: 5.85, spacing: 1.20).boundingBoxOfPath.width + 1.04 < 9.7,
                "磁盘两位数装进圆环")
        for tone in [MeterTone.storage, .normal, .warning, .critical, .unknown] {
            require(contrastWithWhite(tone.buttonFill(dark: true)) >= 4.5,
                    "深色模式下 \(tone) 实心按钮满足纯白文字 WCAG AA 对比度")
        }

        let progressCollector = SendableCollector<ScanProgress>()
        let streamed = tools.scanJunk(includeInstallers: true, onProgress: { progressCollector.append($0) })
        let progressEvents = progressCollector.snapshot()
        let streamedTotal = streamed.values.reduce(Int64(0)) { $0 + $1.bytes }
        require(!progressEvents.isEmpty, "流式扫描触发进度回调")
        require(zip(progressEvents, progressEvents.dropFirst()).allSatisfy { $0.stageIndex <= $1.stageIndex },
                "流式扫描阶段索引单调不减")
        require(progressEvents.allSatisfy { $0.stageIndex >= 1 && $0.stageIndex <= $0.totalStages },
                "流式扫描阶段索引在合法范围内")
        require(progressEvents.last?.totalBytes == streamedTotal && progressEvents.last?.itemCount == streamed.values.count,
                "流式扫描最终统计与返回结果一致")

        let cancelFlag = ScanCancellation()
        let cancelCounter = SendableCollector<Int>()
        let partial = tools.scanJunk(
            includeInstallers: true,
            shouldCancel: { cancelFlag.isCancelled },
            onProgress: { _ in
                cancelCounter.append(1)
                cancelFlag.cancel()
            }
        )
        require(cancelFlag.isCancelled && !cancelCounter.snapshot().isEmpty && partial.values.count < streamed.values.count,
                "取消标记生效并提前停止扫描")

        let busyDark = StatusGlyph(used: 0.65, memory: 0.86).image(dark: true, busyPhase: 0.25)
        let busyLight = StatusGlyph(used: 0.65, memory: 0.86).image(dark: false, busyPhase: 0.75)
        require(busyDark.size == StatusGlyph.size && busyLight.size == StatusGlyph.size,
                "忙碌态状态栏图标正常生成对应尺寸")

        let selfPID: pid_t = 4242
        let acceptedAppURLs: [URL] = [
            URL(fileURLWithPath: "/Applications/Alfred 5.app"),
            URL(fileURLWithPath: "/Users/xtt/Applications/QuotaNest.app"),
            URL(fileURLWithPath: "/Users/xtt/IdeaProjects/MenuClock/app/dist/MenuClock.app"),
            URL(fileURLWithPath: "/Applications/Demo.APP"),
            URL(fileURLWithPath: "/Applications/Alfred 5.app/", isDirectory: true),
            URL(fileURLWithPath: "/Users/xtt/.codex/computer-use/Codex Computer Use.app")
        ]
        for appURL in acceptedAppURLs {
            require(
                SystemMetrics.isQuittableUserApp(
                    pid: 5000,
                    currentPID: selfPID,
                    isTerminated: false,
                    isProhibited: false,
                    bundleURL: appURL
                ),
                "顶层独立应用应允许展示与退出：\(appURL.path)"
            )
        }

        require(
            !SystemMetrics.isQuittableUserApp(
                pid: 5000, currentPID: selfPID, isTerminated: true, isProhibited: false,
                bundleURL: URL(fileURLWithPath: "/Applications/Alfred 5.app")
            ),
            "已终止进程不应展示"
        )
        require(
            !SystemMetrics.isQuittableUserApp(
                pid: -1, currentPID: selfPID, isTerminated: false, isProhibited: false,
                bundleURL: URL(fileURLWithPath: "/Applications/Xcode.app")
            ) && !SystemMetrics.isQuittableUserApp(
                pid: 0, currentPID: selfPID, isTerminated: false, isProhibited: false,
                bundleURL: URL(fileURLWithPath: "/Applications/Xcode.app")
            ),
            "pid <= 0 的占位记录不应展示"
        )
        require(
            !SystemMetrics.isQuittableUserApp(
                pid: selfPID, currentPID: selfPID, isTerminated: false, isProhibited: false,
                bundleURL: URL(fileURLWithPath: "/Users/xtt/Applications/Serein.app")
            ),
            "当前应用自身不应展示"
        )
        require(
            !SystemMetrics.isQuittableUserApp(
                pid: 5000, currentPID: selfPID, isTerminated: false, isProhibited: true,
                bundleURL: URL(fileURLWithPath: "/Applications/Alfred 5.app")
            ),
            "prohibited 后台进程不应展示"
        )
        require(
            !SystemMetrics.isQuittableUserApp(
                pid: 7149, currentPID: selfPID, isTerminated: false, isProhibited: false,
                bundleURL: nil
            ),
            "无 bundleURL 的 WebKit XPC 子进程不应展示"
        )

        let rejectedAppURLs: [URL] = [
            URL(fileURLWithPath: "/System/Library/Frameworks/WebKit.framework/XPCServices/com.apple.WebKit.WebContent.xpc"),
            URL(fileURLWithPath: "/System/Applications/Finder.app"),
            URL(fileURLWithPath: "/Library/Apple/System/Library/PrivateFrameworks/MobileDevice.framework/Versions/A/Resources/MobileDeviceUpdater.app"),
            URL(fileURLWithPath: "/Library/Input Methods/WeType.app"),
            URL(fileURLWithPath: "/Users/xtt/Library/Input Methods/CustomIME.app"),
            URL(fileURLWithPath: "/Applications/WeChat.app/Contents/MacOS/WeChatAppEx.app"),
            URL(fileURLWithPath: "/Applications/WeChat.app/Contents/MacOS/WeChatAppEx.app/Contents/Frameworks/WeChatAppEx Framework.framework/Versions/C/Helpers/WeChatAppEx Helper (Renderer).app"),
            URL(fileURLWithPath: "/Applications/TencentMeeting.app/Contents/Frameworks/WeMeetFramework.framework/Versions/3.49.4.405/Frameworks/wmexternal.app"),
            URL(fileURLWithPath: "/Applications/Paste.app/Contents/Library/LoginItems/Paste Helper.app"),
            URL(fileURLWithPath: "/Applications/Doubao.app/Contents/Helpers/豆包.app"),
            URL(fileURLWithPath: "/Users/xtt/.codex/computer-use/Codex Computer Use.app/Contents/SharedSupport/SkyComputerUseClient.app")
        ]
        for appURL in rejectedAppURLs {
            require(
                !SystemMetrics.isQuittableUserApp(
                    pid: 5000,
                    currentPID: selfPID,
                    isTerminated: false,
                    isProhibited: false,
                    bundleURL: appURL
                ),
                "系统组件/输入法/嵌套 Helper 不应展示：\(appURL.path)"
            )
        }

        // MenuBarHider 核心过滤与键推导检查
        require(!MenuBarHiderTools.isEligibleThirdPartyBundleID("com.apple.controlcenter"), "系统应用不应列为可原生隐藏候选")
        require(!MenuBarHiderTools.isEligibleThirdPartyBundleID("local.xtt.serein"), "Serein 自身不应列为可隐藏候选")
        require(MenuBarHiderTools.isEligibleThirdPartyBundleID("com.anthropic.claudefordesktop"), "第三方非系统应用应通过候选过滤")
        require(
            MenuBarHiderTools.derivedVisibleCCKeys(from: ["NSStatusItem Preferred Position Item-0", "OtherKey"]) == ["NSStatusItem VisibleCC Item-0"],
            "应从 Preferred Position 推导对应的 VisibleCC 键"
        )
        require(
            MenuBarHiderTools.derivedVisibleCCKeys(from: []) == ["NSStatusItem VisibleCC Item-0"],
            "无偏好键时应兜底返回 Item-0"
        )
        let testSuiteName = "local.xtt.serein.check.\(UUID().uuidString)"
        if let testDefaults = UserDefaults(suiteName: testSuiteName) {
            defer { testDefaults.removePersistentDomain(forName: testSuiteName) }
            MenuBarHiderTools.recordManagedHidden(
                bundleIdentifier: "com.example.trayapp",
                keys: ["NSStatusItem VisibleCC Item-0"],
                hidden: true,
                defaults: testDefaults
            )
            require(
                MenuBarHiderTools.managedHiddenMap(defaults: testDefaults)["com.example.trayapp"] == ["NSStatusItem VisibleCC Item-0"],
                "应持久化记录已托管原生隐藏的应用及键名"
            )
            MenuBarHiderTools.recordManagedHidden(
                bundleIdentifier: "com.example.trayapp",
                keys: ["NSStatusItem VisibleCC Item-0"],
                hidden: false,
                defaults: testDefaults
            )
            require(
                MenuBarHiderTools.managedHiddenMap(defaults: testDefaults)["com.example.trayapp"] == nil,
                "恢复显示后应从托管隐藏清单移除，避免退出守护再次写回隐藏"
            )
        }

        // 双语本地化核验（en 与 zh-Hans 键集一致、英文单复数、分类解析、扫描/卸载/清理内存与菜单栏隐藏文案）
        let enStringsURL = URL(fileURLWithPath: "Resources/en.lproj/Localizable.strings")
        let zhStringsURL = URL(fileURLWithPath: "Resources/zh-Hans.lproj/Localizable.strings")
        guard let enData = try? Data(contentsOf: enStringsURL),
              let zhData = try? Data(contentsOf: zhStringsURL),
              let enDict = try? PropertyListSerialization.propertyList(from: enData, format: nil) as? [String: String],
              let zhDict = try? PropertyListSerialization.propertyList(from: zhData, format: nil) as? [String: String] else {
            fatalError("无法解析 Resources/en.lproj 或 Resources/zh-Hans.lproj 的 Localizable.strings")
        }
        require(!enDict.isEmpty && Set(enDict.keys) == Set(zhDict.keys),
                "en.lproj 与 zh-Hans.lproj 的键集必须完全一致")
        require(enDict.values.allSatisfy { !$0.isEmpty } && zhDict.values.allSatisfy { !$0.isEmpty },
                "本地化文案不得为空")
        for (key, value) in enDict {
            require(value.range(of: #"[\p{Han}]"#, options: .regularExpression) == nil,
                    "英文字符串表不应包含中文字符：\(key) = \(value)")
        }

        L10n.overrideLanguage = "en"
        require(MemoryPressure.normal.localizedTitle == "Normal"
                && MemoryPressure.warning.localizedTitle == "High"
                && MemoryPressure.critical.localizedTitle == "Critical",
                "英文内存压力状态文案正确")
        require(SystemMetrics.reclaimOutcome(exitStatus: 1, details: "User canceled. (-128)", before: 1000, after: 1000).message == "Memory reclaim canceled.",
                "英文取消清理内存文案正确")
        require(SystemMetrics.reclaimOutcome(exitStatus: 1, details: "", before: 1000, after: 1000).message == "Memory reclaim failed.",
                "英文清理内存失败文案正确")
        require(SystemMetrics.reclaimOutcome(exitStatus: 0, details: "", before: 1_000_000, after: 1_000_000).message == "Memory reclaim complete.",
                "英文清理内存完成文案正确")
        require(SystemMetrics.reclaimOutcome(exitStatus: 0, details: "", before: 2_097_152, after: 0).message == "Memory reclaim complete — freed 2.00 MB.",
                "英文清理内存释放量文案正确")
        require(L10n.count("count.items", 1) == "1 item" && L10n.count("count.items", 3) == "3 items",
                "英文 item 单复数正确")
        require(L10n.count("count.apps", 1) == "1 app" && L10n.count("count.apps", 2) == "2 apps",
                "英文 app 单复数正确")
        require(L10n.count("count.simulators", 1) == "1 simulator" && L10n.count("count.simulators", 4) == "4 simulators",
                "英文 simulator 单复数正确")
        for category in ScanCategory.allCases {
            require(ScanCategory.resolve(category.title) == category,
                    "英文分类标题可反解回唯一 ScanCategory：\(category.title)")
            require(category.title.range(of: #"[\p{Han}]"#, options: .regularExpression) == nil
                    && category.shortTitle.range(of: #"[\p{Han}]"#, options: .regularExpression) == nil,
                    "英文分类名称与短标签不得包含中文：\(category.title)")
        }
        let enJunk = tools.scanJunk(includeInstallers: true).values
        require(enJunk.first(where: { canonical($0.url) == canonical(pipCache) })?.category == "Developer Caches",
                "英文垃圾扫描分类为 Developer Caches")
        require(enJunk.first(where: { canonical($0.url) == canonical(chromeSW) })?.displayName == "Chrome · Default Service Worker Cache",
                "英文 Chrome Service Worker 缓存名称正确")
        require(enJunk.first(where: { canonical($0.url) == canonical(headlessRoot) })?.displayName == "Chrome Headless · Temp Cache",
                "英文 Chrome Headless 缓存名称正确")
        require(enJunk.first(where: { canonical($0.url) == canonical(simDir) })?.category == "Simulator Devices",
                "英文模拟器分类名称正确")
        require(enJunk.allSatisfy { item in
            let text = [item.category, item.note, item.blockedReason].compactMap { $0 }.joined(separator: " ")
            return text.range(of: #"[\p{Han}]"#, options: .regularExpression) == nil
        }, "英文垃圾扫描分类、备注与阻塞原因均不含中文")
        let enUninstall = tools.uninstall(extInstalled).values
        require(enUninstall.first(where: { canonical($0.url) == canonical(extApp) })?.category == "Application",
                "英文卸载主程序分类为 Application")
        require(enUninstall.first(where: { canonical($0.url) == canonical(sysDaemon) })?.blockedReason == "Read-only notice — manage manually in System Settings or Finder",
                "英文系统级启动项提示文案正确")
        let sandboxedCheck = MenuBarHideCandidate(
            id: "com.example.sandboxed", bundleIdentifier: "com.example.sandboxed",
            name: "SandboxedApp", appPath: nil, pid: 0, isRunning: false, isInOverflow: false,
            hasLivePosition: false, isSystemHidden: false, isSandboxed: true,
            statusItemKeys: ["NSStatusItem VisibleCC Item-0"], note: nil
        )
        let enMenuBarFail = MenuBarHiderTools.setNativeHidden(true, for: [sandboxedCheck])
        require(enMenuBarFail.failed.first?.reason == "Sandboxed app — toggle in System Settings",
                "英文状态栏隐藏失败原因正确")

        print("通过：卸载归属、符号链接、目录替换、重复安装包、诊断日志、逐项移动、语义命名、流式扫描、可退出应用过滤、菜单栏原生隐藏规则、双语本地化、对比度和监控数据。")
    }

    static func contrastWithWhite(_ color: NSColor) -> Double {
        let rgb = color.usingColorSpace(.sRGB)!
        func linear(_ c: CGFloat) -> Double {
            let v = Double(c)
            return v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        let lum = 0.2126 * linear(rgb.redComponent) + 0.7152 * linear(rgb.greenComponent) + 0.0722 * linear(rgb.blueComponent)
        return 1.05 / (lum + 0.05)
    }

    static func canonical(_ url: URL) -> String {
        guard let path = realpath(url.path, nil) else { return url.path }
        defer { free(path) }
        return String(cString: path)
    }

    static func require(_ condition: @autoclosure () -> Bool, _ reason: String) {
        guard condition() else {
            fatalError(reason)
        }
    }
}

private final class SendableCollector<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Value] = []

    func append(_ value: Value) {
        lock.lock()
        values.append(value)
        lock.unlock()
    }

    func snapshot() -> [Value] {
        lock.lock()
        let copy = values
        lock.unlock()
        return copy
    }
}
