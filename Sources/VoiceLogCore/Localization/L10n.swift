import Foundation

/// Display language selectable in Settings.
///
/// `.system` follows macOS's preferred language list (`ko` or `en`), while `.korean` and
/// `.english` let the user switch VoiceLog's UI independently of the OS language.
public enum AppLanguage: String, CaseIterable, Identifiable, Sendable, Codable {
    case system
    case korean = "ko"
    case english = "en"

    public var id: String { rawValue }

    /// Native or localized label shown in the language picker.
    ///
    /// Autonyms ("한국어", "English") stay readable regardless of the currently active language
    /// so a user who accidentally switches languages can always find their way back.
    public var displayName: String {
        switch self {
        case .system: return L10n.tr("시스템 기본")
        case .korean: return "한국어"
        case .english: return "English"
        }
    }

    /// Concrete localization bundle code (`"ko"` or `"en"`).
    public var resolvedCode: String {
        switch self {
        case .korean:
            return "ko"
        case .english:
            return "en"
        case .system:
            // Keep unit tests deterministic regardless of the host macOS language.
            if L10n.isRunningUnderTests {
                return "ko"
            }
            return Bundle.preferredLocalizations(
                from: L10n.supportedCodes,
                forPreferences: Locale.preferredLanguages
            ).first ?? "ko"
        }
    }

    /// `Locale` matching the resolved display language, used for date/number formatting and
    /// SwiftUI's `.environment(\.locale, ...)`.
    public var effectiveLocale: Locale {
        switch self {
        case .system:
            return .autoupdatingCurrent
        case .korean:
            return Locale(identifier: "ko_KR")
        case .english:
            return Locale(identifier: "en_US")
        }
    }
}

/// Centralized localization lookup shared by `VoiceLogCore` and `VoiceLogApp`.
///
/// Uses `VoiceLogCore`'s SwiftPM resource bundle (`ko.lproj` / `en.lproj`) so both library
/// errors/prompts and SwiftUI views follow the same language setting — including instant
/// runtime switching in Settings without requiring an app restart.
public enum L10n {

    public static let supportedCodes = ["ko", "en"]
    public static let languageDefaultsKey = "VoiceLog.appLanguage"

    /// Scoped override for concurrency-safe unit tests (`L10n.$taskLanguage.withValue(.english)`).
    @TaskLocal public static var taskLanguage: AppLanguage?

    private static let lock = NSLock()
    private nonisolated(unsafe) static var cachedLanguage: AppLanguage = {
        if let raw = UserDefaults.standard.string(forKey: languageDefaultsKey),
            let saved = AppLanguage(rawValue: raw)
        {
            return saved
        }
        return .system
    }()

    /// Currently configured app language. Updating it persists to `UserDefaults` and syncs
    /// `AppleLanguages` so native macOS panels (`NSOpenPanel`, `NSSavePanel`, menu bar items)
    /// also match on subsequent launches.
    public static var language: AppLanguage {
        get {
            lock.withLock { cachedLanguage }
        }
        set {
            lock.withLock { cachedLanguage = newValue }
            UserDefaults.standard.set(newValue.rawValue, forKey: languageDefaultsKey)
            switch newValue {
            case .system:
                UserDefaults.standard.removeObject(forKey: "AppleLanguages")
            case .korean, .english:
                UserDefaults.standard.set([newValue.rawValue], forKey: "AppleLanguages")
            }
        }
    }

    /// Active language code (`"ko"` or `"en"`) after applying any task-local override.
    public static var activeLanguageCode: String {
        (taskLanguage ?? language).resolvedCode
    }

    /// Active `Locale` for formatting dates and numbers in the UI.
    public static var activeLocale: Locale {
        (taskLanguage ?? language).effectiveLocale
    }

    static var isRunningUnderTests: Bool {
        let env = ProcessInfo.processInfo.environment
        if env["XCTestConfigurationFilePath"] != nil || env["XCTestBundlePath"] != nil {
            return true
        }
        let name = ProcessInfo.processInfo.processName.lowercased()
        return name.contains("xctest") || name.contains("swiftpm-testing")
    }

    /// Resolves the `.lproj` bundle for `code` inside `VoiceLogCore`'s resource bundle.
    ///
    /// Also checks `Bundle.main.resourceURL` as a fallback for hand-assembled `.app` bundles.
    public static func bundle(for code: String) -> Bundle {
        if let root = resourceBundle,
            let path = root.path(forResource: code, ofType: "lproj"),
            let lproj = Bundle(path: path)
        {
            return lproj
        }
        return resourceBundle ?? .main
    }

    /// Locates `VoiceLog_VoiceLogCore.bundle` in both SwiftPM test runs and `.app` bundles.
    private static let resourceBundle: Bundle? = {
        // Inside a hand-assembled macOS .app, Scripts/build-app.sh copies *.bundle into
        // Contents/Resources/. Check there first so we never crash if SwiftPM's generated
        // Bundle.module only probes Bundle.main.bundleURL.
        if let resourceURL = Bundle.main.resourceURL {
            let bundled = resourceURL.appendingPathComponent("VoiceLog_VoiceLogCore.bundle")
            if let found = Bundle(url: bundled) {
                return found
            }
        }
        return Bundle.module
    }()

    /// Looks up a localized string for `key` in the currently active language.
    ///
    /// When a key is absent from the `.strings` table, `defaultValue` (or `key` itself) is
    /// returned so untranslated text degrades gracefully instead of showing raw keys.
    public static func tr(_ key: String, defaultValue: String? = nil) -> String {
        let bundle = bundle(for: activeLanguageCode)
        let fallback = defaultValue ?? key
        return bundle.localizedString(forKey: key, value: fallback, table: nil)
    }

    /// Looks up a localized format string and interpolates `arguments` using the active locale.
    public static func tr(_ key: String, _ arguments: CVarArg...) -> String {
        let format = tr(key)
        return String(format: format, locale: activeLocale, arguments: arguments)
    }
}
