import Foundation

/// Lightweight bilingual localization helper backed by standard `.lproj/Localizable.strings`
/// bundles (`en` default + `zh-Hans` Simplified Chinese). Automatically follows macOS system
/// and per-app language preferences (`-AppleLanguages`).
enum L10n {
    private static let lock = NSLock()
    private nonisolated(unsafe) static var _overrideLanguage: String?
    private nonisolated(unsafe) static var _fallbackResourcesDirectory: URL?

    /// Optional runtime override (`"en"` or `"zh-Hans"`) used by unit tests and verification checks.
    static var overrideLanguage: String? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _overrideLanguage
        }
        set {
            lock.lock()
            _overrideLanguage = newValue
            lock.unlock()
        }
    }

    /// Optional fallback directory containing `en.lproj` / `zh-Hans.lproj` when running standalone CLI checks.
    static var fallbackResourcesDirectory: URL? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _fallbackResourcesDirectory
        }
        set {
            lock.lock()
            _fallbackResourcesDirectory = newValue
            lock.unlock()
        }
    }

    private static var defaultFallbackResourcesDirectory: URL? {
        let cwdResources = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
            .appendingPathComponent("Resources", isDirectory: true)
        if FileManager.default.fileExists(atPath: cwdResources.appendingPathComponent("en.lproj").path) {
            return cwdResources
        }
        let execParentResources = URL(fileURLWithPath: CommandLine.arguments[0])
            .standardizedFileURL
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Resources", isDirectory: true)
        if FileManager.default.fileExists(atPath: execParentResources.appendingPathComponent("en.lproj").path) {
            return execParentResources
        }
        return nil
    }

    private static func lprojBundle(named language: String) -> Bundle? {
        if let path = Bundle.main.path(forResource: language, ofType: "lproj"),
           let bundle = Bundle(path: path) {
            return bundle
        }
        if let root = fallbackResourcesDirectory ?? defaultFallbackResourcesDirectory {
            let dir = root.appendingPathComponent("\(language).lproj", isDirectory: true)
            if let bundle = Bundle(path: dir.path) {
                return bundle
            }
        }
        return nil
    }

    static var activeBundle: Bundle {
        if let lang = overrideLanguage, let bundle = lprojBundle(named: lang) {
            return bundle
        }
        if Bundle.main.path(forResource: "Localizable", ofType: "strings") != nil
            || Bundle.main.path(forResource: "en", ofType: "lproj") != nil {
            return Bundle.main
        }
        let preferred = Bundle.preferredLocalizations(from: ["en", "zh-Hans"]).first ?? "en"
        if let bundle = lprojBundle(named: preferred) {
            return bundle
        }
        return Bundle.main
    }

    static var isChinese: Bool {
        if let lang = overrideLanguage {
            return lang.lowercased().hasPrefix("zh")
        }
        if let preferred = Bundle.main.preferredLocalizations.first,
           Bundle.main.path(forResource: "en", ofType: "lproj") != nil {
            return preferred.lowercased().hasPrefix("zh")
        }
        let preferred = Bundle.preferredLocalizations(from: ["en", "zh-Hans"]).first ?? "en"
        return preferred.lowercased().hasPrefix("zh")
    }

    static func tr(_ key: String) -> String {
        activeBundle.localizedString(forKey: key, value: nil, table: "Localizable")
    }

    static func tr(_ key: String, _ args: CVarArg...) -> String {
        let format = activeBundle.localizedString(forKey: key, value: nil, table: "Localizable")
        return String(format: format, locale: Locale.current, arguments: args)
    }

    static func count(_ baseKey: String, _ value: Int) -> String {
        let key = value == 1 ? "\(baseKey).one" : "\(baseKey).other"
        return tr(key, value)
    }

    static func count(_ baseKey: String, _ value: Int, _ arg2: CVarArg) -> String {
        let key = value == 1 ? "\(baseKey).one" : "\(baseKey).other"
        return tr(key, value, arg2)
    }
}

/// Canonical language-independent category identifiers shared by scanner, uninstaller, and UI visuals.
enum ScanCategory: String, CaseIterable, Sendable {
    case webCache = "category.web_cache"
    case appCache = "category.app_cache"
    case devDownloadCache = "category.dev_download_cache"
    case gradleCache = "category.gradle_cache"
    case gradleDist = "category.gradle_dist"
    case steamCache = "category.steam_cache"
    case oldDiagnostics = "category.old_diagnostics"
    case rotatedLogs = "category.rotated_logs"
    case xcodeIntermediates = "category.xcode_intermediates"
    case xcodeDeviceSupport = "category.xcode_device_support"
    case simulators = "category.simulators"
    case duplicateInstallers = "category.duplicate_installers"
    case downloadedInstallers = "category.downloaded_installers"
    case lemonResidue = "category.lemon_residue"
    case application = "category.application"
    case appLogs = "category.app_logs"
    case windowState = "category.window_state"
    case preferences = "category.preferences"
    case appData = "category.app_data"
    case appWebData = "category.app_web_data"
    case appContainers = "category.app_containers"
    case appLaunchItems = "category.app_launch_items"

    var title: String {
        L10n.tr(rawValue)
    }

    var shortTitle: String {
        L10n.tr("\(rawValue).short")
    }

    static func resolve(_ value: String) -> ScanCategory? {
        if let direct = ScanCategory(rawValue: value) {
            return direct
        }
        return allCases.first { $0.title == value }
    }
}
