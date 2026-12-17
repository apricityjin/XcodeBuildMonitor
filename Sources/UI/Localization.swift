import Foundation
import SwiftUI

enum AppLanguage: String, CaseIterable, Identifiable {
    case system
    case simplifiedChinese = "zh-Hans"
    case english = "en"

    var id: Self { self }
    var nameKey: String { "language.\(rawValue)" }
}

struct L10n: Sendable {
    private let translations: Bundle
    private let fallback: Bundle?
    let locale: Locale

    init(language: AppLanguage = .system, bundle: Bundle = .main, systemLocale: Locale = .autoupdatingCurrent) {
        func resources(for code: String) -> Bundle? {
            bundle.resourceURL.flatMap {
                Bundle(url: $0.appendingPathComponent("\(code).lproj", isDirectory: true))
            }
        }
        let override = language == .system ? nil : resources(for: language.rawValue)
        translations = override ?? bundle
        fallback = resources(for: AppLanguage.english.rawValue)
        let code = override == nil ? bundle.preferredLocalizations.first : language.rawValue
        if let code, code != "Base" {
            var components = Locale.Components(identifier: code)
            components.region = systemLocale.region
            components.hourCycle = systemLocale.hourCycle
            locale = Locale(components: components)
        } else {
            locale = systemLocale
        }
    }

    func text(_ key: String, _ arguments: CVarArg...) -> String {
        let localized = translations.localizedString(forKey: key, value: nil, table: nil)
        let format = localized == key ? fallback?.localizedString(forKey: key, value: nil, table: nil) ?? key : localized
        return arguments.isEmpty ? format : String(format: format, locale: locale, arguments: arguments)
    }

    func date(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: locale))
    }
}

@MainActor @Observable
final class LanguagePreferences {
    private static let key = "appLanguage"
    private let defaults: UserDefaults
    private let bundle: Bundle
    private(set) var selection: AppLanguage
    private(set) var localization: L10n
    @ObservationIgnored var onChange: (() -> Void)?

    init(defaults: UserDefaults = .standard, bundle: Bundle = .main) {
        self.defaults = defaults
        self.bundle = bundle
        let saved = defaults.string(forKey: Self.key).flatMap(AppLanguage.init(rawValue:)) ?? .system
        selection = saved
        localization = L10n(language: saved, bundle: bundle)
    }

    func select(_ language: AppLanguage) {
        guard selection != language else { return }
        selection = language
        localization = L10n(language: language, bundle: bundle)
        defaults.set(language.rawValue, forKey: Self.key)
        onChange?()
    }
}

private enum LocalizationKey: EnvironmentKey {
    static let defaultValue = L10n()
}

extension EnvironmentValues {
    var monitorLocalization: L10n {
        get { self[LocalizationKey.self] }
        set { self[LocalizationKey.self] = newValue }
    }
}
