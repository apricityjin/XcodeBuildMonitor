# Contributing

The menu bar app follows the language macOS selects for the app. It ships in English and Simplified Chinese (`zh-Hans`), with English as the fallback.

To add or improve translations:

1. Open `XcodeBuildMonitor.xcodeproj` in Xcode and select `Sources/Resources/Localizable.xcstrings`. Add your language using the language picker, then translate the catalog entries. Keep string keys unchanged; use the English entry as context.
2. Preserve format placeholders such as `%@`, `%lld`, and the positional `%1$@` / `%2$@`. They stand for build names, PIDs, counts, or version tags. Translate stop tooltips and accessibility labels as well as the visible panels. Build names and raw project data are not UI strings.
3. Select the language under the scheme’s **Run → Options → App Language**, then run the app. Check the menu bar icon’s tooltip, settings, build steps and stop button with at least two builds, and the empty or offline states. `make test` runs the tests.

For changes to project structure, regenerate the checked-in Xcode project with `xcodegen generate`.
