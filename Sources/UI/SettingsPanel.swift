import SwiftUI

struct SettingsPanel: View {
    let updates: Updates

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 10) {
                sectionTitle("settings.version")
                LabeledContent(L10n.text("settings.currentVersion"),
                               value: updates.currentVersion ?? L10n.text("settings.unknown"))
                LabeledContent(L10n.text("settings.latestVersion"),
                               value: updates.latestTag ?? L10n.text("settings.unknown"))
                LabeledContent(L10n.text("settings.lastCheck"),
                               value: updates.last?.checkedAt.formatted(date: .abbreviated, time: .shortened)
                                   ?? L10n.text("settings.never"))
                Divider()
                Toggle(L10n.text("settings.autoCheck"), isOn: Binding(
                    get: { updates.automaticallyChecks },
                    set: { updates.setAutomatic($0) }
                ))
                .toggleStyle(.switch)
                .controlSize(.small)
                .help(L10n.text("settings.autoCheckHelp"))
                HStack(spacing: 8) {
                    Button(L10n.text("settings.checkNow")) { updates.checkNow() }
                        .disabled(updates.isChecking)
                    if updates.isChecking { ProgressView().controlSize(.small) }
                }
                Text(status).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            VStack(alignment: .leading, spacing: 10) {
                sectionTitle("settings.project")
                LabeledContent(L10n.text("settings.repository")) {
                    Link(ProjectInfo.slug, destination: ProjectInfo.repository)
                }
                Link(L10n.text("settings.openReleases"), destination: ProjectInfo.releases)
            }
        }
        .padding(16)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func sectionTitle(_ key: String) -> some View {
        Text(L10n.text(key)).font(.subheadline.weight(.semibold)).accessibilityAddTraits(.isHeader)
    }

    private var status: String {
        if updates.isChecking { return L10n.text("update.checking") }
        switch updates.last?.result {
        case .release:
            switch updates.relation {
            case .newerRelease: return L10n.text("update.available")
            case .current: return L10n.text("update.current")
            case .newerBuild: return L10n.text("update.newerBuild")
            case .cannotCompare, nil: return L10n.text("update.cannotCompare")
            }
        case .failed(let problem): return L10n.text("update.problem.\(problem.rawValue)")
        case nil: return L10n.text("update.notChecked")
        }
    }
}
