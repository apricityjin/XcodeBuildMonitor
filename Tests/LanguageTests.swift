import XCTest

final class LanguageTests: XCTestCase {
    private var resources: Bundle { Bundle(for: Self.self) }

    func testExplicitLanguagesLoadRealTranslationsAndFormatDates() throws {
        let region = Locale(identifier: "en_US")
        let english = L10n(language: .english, bundle: resources, systemLocale: region)
        let chinese = L10n(language: .simplifiedChinese, bundle: resources, systemLocale: region)

        XCTAssertEqual(english.text("settings.language"), "Language")
        XCTAssertEqual(chinese.text("settings.language"), "语言")
        XCTAssertEqual(english.text(AppLanguage.simplifiedChinese.nameKey), "简体中文")
        XCTAssertEqual(chinese.text(AppLanguage.english.nameKey), "English")
        XCTAssertEqual(english.text("build.stop.label", "Fixture", "42"), "Stop Fixture (PID 42)")
        XCTAssertEqual(chinese.text("build.stop.label", "Fixture", "42"), "停止 Fixture（PID 42）")
        XCTAssertNotEqual(english.text("help.quit"), chinese.text("help.quit"))
        XCTAssertNotEqual(english.text("statusItem.label", Int64(12)), chinese.text("statusItem.label", Int64(12)))
        XCTAssertEqual(english.locale.region, region.region)
        XCTAssertEqual(chinese.locale.region, region.region)

        let date = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-17T08:12:00Z"))
        XCTAssertTrue(english.date(date).contains("Dec"), english.date(date))
        XCTAssertFalse(chinese.date(date).contains("Dec"), chinese.date(date))
        XCTAssertNotEqual(english.date(date), chinese.date(date))
    }

    func testSystemUsesTheBundleLanguage() {
        let system = L10n(language: .system, bundle: resources)
        let baseline = resources.localizedString(forKey: "settings.language", value: nil, table: nil)
        XCTAssertNotEqual(baseline, "settings.language", "Test target must contain the compiled catalog")
        XCTAssertEqual(system.text("settings.language"), baseline)
    }

    @MainActor
    func testPreferenceChangesImmediatelyAndPersistsWithoutSettingAppleLanguages() throws {
        let suite = "XcodeBuildMonitor.LanguageTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let savedAppleLanguages = defaults.array(forKey: "AppleLanguages") as? [String]
        let language = LanguagePreferences(defaults: defaults, bundle: resources)
        var callbacks = 0
        language.onChange = { callbacks += 1 }
        XCTAssertEqual(language.selection, .system)

        language.select(.simplifiedChinese)
        XCTAssertEqual(language.localization.text("panel.settings"), "设置")
        XCTAssertEqual(callbacks, 1)
        XCTAssertEqual(LanguagePreferences(defaults: defaults, bundle: resources).selection, .simplifiedChinese)

        language.select(.english)
        language.select(.english)
        XCTAssertEqual(language.localization.text("panel.settings"), "Settings")
        XCTAssertEqual(callbacks, 2)
        XCTAssertEqual(LanguagePreferences(defaults: defaults, bundle: resources).selection, .english)

        language.select(.system)
        XCTAssertEqual(callbacks, 3)
        XCTAssertEqual(LanguagePreferences(defaults: defaults, bundle: resources).selection, .system)
        XCTAssertEqual(defaults.array(forKey: "AppleLanguages") as? [String], savedAppleLanguages)
    }
}
