import SwiftUI

struct SettingsPanel: View {
    @Environment(\.monitorLocalization) private var l10n
    let updates: Updates
    let language: LanguagePreferences

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            LabeledContent(l10n.text("settings.language")) {
                Picker(l10n.text("settings.language"), selection: Binding(
                    get: { language.selection },
                    set: { language.select($0) }
                )) {
                    ForEach(AppLanguage.allCases) { choice in
                        Text(l10n.text(choice.nameKey)).tag(choice)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
            }
            .padding(12)
            .floatingCard()
            VStack(alignment: .leading, spacing: 10) {
                sectionTitle("settings.version")
                valueRow("settings.currentVersion", updates.currentVersion ?? l10n.text("settings.unknown"))
                valueRow(latestVersionKey, updates.latestTag ?? l10n.text("settings.unknown"))
                valueRow("settings.lastCheck", updates.last.map { l10n.date($0.checkedAt) }
                    ?? l10n.text("settings.never"))
                Divider()

                LabeledContent(l10n.text("settings.autoCheck")) {
                    Toggle(l10n.text("settings.autoCheck"), isOn: Binding(
                        get: { updates.automaticallyChecks },
                        set: { updates.setAutomatic($0) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .help(l10n.text("settings.autoCheckHelp"))
                }
                HStack(spacing: 8) {
                    if updates.isChecking { ProgressView().controlSize(.small).accessibilityHidden(true) }
                    if let status {
                        Text(status).font(.caption)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 4)
                    PanelIconButton(label: l10n.text("settings.checkNow"), symbol: "arrow.clockwise") {
                        updates.checkNow()
                    }
                    .disabled(updates.isChecking)
                }
            }.padding(12).floatingCard()
            VStack(alignment: .leading, spacing: 8) {
                sectionTitle("settings.project")
                LabeledContent(l10n.text("settings.repository")) {
                    HStack(spacing: 6) {
                        Link(ProjectInfo.slug, destination: ProjectInfo.repository)
                            .lineLimit(1).truncationMode(.middle)
                            .help(ProjectInfo.slug)
                        ReleaseLinkIcon()
                    }
                }
            }.padding(12).floatingCard()
        }
        .labeledContentStyle(TrailingValueStyle())
        .fixedSize(horizontal: false, vertical: true)
    }

    private func sectionTitle(_ key: String) -> some View {
        Text(l10n.text(key)).font(.subheadline.weight(.semibold)).accessibilityAddTraits(.isHeader)
    }

    private func valueRow(_ key: String, _ value: String) -> some View {
        LabeledContent(l10n.text(key)) {
            Text(value).multilineTextAlignment(.trailing)
        }
    }

    private var latestVersionKey: String {
        if case .failed = updates.last?.result, updates.latestTag != nil { return "settings.lastKnownVersion" }
        return "settings.latestVersion"
    }

    private var status: String? {
        if updates.isChecking { return l10n.text("update.checking") }
        switch updates.last?.result {
        case .release:
            switch updates.relation {
            case .newerRelease: return l10n.text("update.available")
            case .current: return l10n.text("update.current")
            case .newerBuild: return l10n.text("update.newerBuild")
            case .cannotCompare, nil: return l10n.text("update.cannotCompare")
            }
        case .failed(let problem): return l10n.text("update.problem.\(problem.rawValue)")
        case nil: return nil
        }
    }
}

private struct TrailingValueStyle: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            configuration.label
            Spacer(minLength: 0)
            configuration.content
        }
    }
}
