# Contributing

The app ships in English and Simplified Chinese (`zh-Hans`). **Settings → Language** changes the app immediately and does not change macOS preferences. **System Default** uses the language macOS chooses for the app, with English as the fallback.

To add or improve translations:

1. Open `XcodeBuildMonitor.xcodeproj` in Xcode and select `Sources/Resources/Localizable.xcstrings`. Add the language in Xcode and translate the catalog entries. Keep existing string keys. Use English entries as context.
2. To make a new language an explicit choice in the app, add its localization identifier to `AppLanguage` in `Sources/UI/Localization.swift` and add a `language.<identifier>` catalog entry. Use the language’s own spelling for its name.
3. Preserve format placeholders (`%@`, `%lld`, `%1$@`, and `%2$@`). They stand for build names, PIDs, counts, or version tags. Translate tooltips, accessibility labels, and error states as well as visible text. Build names and raw project data are not UI strings.
4. Verify the new language in the app’s picker and with **System Default** by selecting an App Language in the Xcode scheme. Check the menu bar tooltip, date format, settings, build stages, stop button, and empty/offline states. Run `make test`.

For changes to project structure, regenerate the checked-in Xcode project with `xcodegen generate`.
