import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct MonitorPanel: View {
    static let width: CGFloat = 386

    let monitor: Monitor
    let updates: Updates
    let language: LanguagePreferences
    var onSizeChange: (CGSize) -> Void = { _ in }
    private var l10n: L10n { language.localization }
    @State private var page = PanelPage.builds
    @State private var historyProjectKey: String?

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Label(l10n.text("panel.\(page.rawValue)"), systemImage: page.symbol)
                    .font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                PanelActions(page: $page)
            }
            .padding(.horizontal, 4)

            pageContent.frame(maxWidth: .infinity)

            // Page-owned accessories share the footer; navigation stays in the header.
            Group { pageAccessory }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 4)
        }
        .padding(14)
        .frame(width: Self.width)
        // Measure the new page's ideal height, not the popover's animated frame.
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGSize.self, of: { $0.size }, action: onSizeChange)
        // Pin the ideal content to the visible top while AppKit animates the viewport.
        .frame(minHeight: 0, maxHeight: .infinity, alignment: .topLeading)
        .clipped()
        .environment(\.monitorLocalization, l10n)
        .onChange(of: page) { _, destination in
            if let page = DiagnosticEvent.Page(rawValue: destination.rawValue) {
                Task { await DiagnosticLog.shared.record(.pageShown(page)) }
            }
        }
    }

    @ViewBuilder private var pageContent: some View {
        switch page {
        case .builds: VStack(spacing: 10) { buildList }
        case .settings: SettingsPanel(updates: updates, language: language)
        case .history:
            HistoryPanel(records: monitor.history, projectGroups: monitor.historyProjectGroups,
                         storageFailed: monitor.historyStorageFailed, selectedKey: $historyProjectKey,
                         delete: monitor.deleteHistoryRecords)
        }
    }

    @ViewBuilder private var pageAccessory: some View {
        switch page {
        case .builds where !monitor.builds.isEmpty:
            Text(l10n.text("panel.running", Int64(monitor.builds.count)))
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
        case .history where !monitor.history.isEmpty:
            HistoryCleanupMenu(monitor: monitor, selectedKey: historyProjectKey)
        case .builds, .history, .settings:
            EmptyView()
        }
    }

    @ViewBuilder private var buildList: some View {
        if monitor.builds.isEmpty {
            Group {
                if monitor.unavailable {
                    Label(l10n.text("monitor.scanFailed"), systemImage: "exclamationmark.triangle")
                } else {
                    Label(l10n.text("monitor.empty"), systemImage: "checkmark.circle")
                        .foregroundStyle(.secondary)
                }
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, minHeight: 86)
            .padding(.horizontal, 12)
            .floatingCard()
        } else if monitor.builds.count > 4 {
            ScrollView { buildRows }
                .contentMargins(4, for: .scrollContent)
                .scrollBounceBehavior(.basedOnSize)
                .frame(height: 400)
        } else {
            buildRows
        }
        if let warning = monitor.stopError {
            HStack {
                Label(warning.message(in: l10n), systemImage: "exclamationmark.triangle")
                    .font(.callout)
                Spacer()
                PanelIconButton(label: l10n.text("action.dismiss"), symbol: "xmark", action: monitor.dismissError)
            }.padding(.horizontal, 12).padding(.vertical, 6)
                .floatingCard()
        }
        if let tag = updates.updateTag {
            Link(destination: ProjectInfo.releases) {
                HStack {
                    Text(l10n.text("update.banner", tag)).font(.callout)
                    Spacer()
                    Image(systemName: "tag").accessibilityHidden(true)
                }
                .padding(12)
                .contentShape(Rectangle())
            }
            .help(l10n.text("settings.openReleases"))
            .floatingCard()
        }
    }

    private var buildRows: some View {
        VStack(spacing: 8) {
            ForEach(monitor.builds) { build in
                BuildRow(build: build, now: monitor.now, request: monitor.stopping[build.id]) {
                    monitor.stop(build)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .floatingCard()
            }
        }
    }
}

private struct BuildRow: View {
    @Environment(\.monitorLocalization) private var l10n
    let build: BuildSnapshot
    let now: Date
    let request: Date?
    private var stopping: Bool { request.map { now.timeIntervalSince($0) < 8 } ?? false }
    private var retry: Bool { request != nil && !stopping }
    let stop: () -> Void

    private var elapsed: String { elapsedTime(now.timeIntervalSince(build.id.start)) }

    private var status: String {
        if stopping { return l10n.text("build.waitingForExit") }
        if retry { return l10n.text("build.stillRunning") }
        if let stage = build.activity?.stage { return l10n.text("build.stage.\(stage.rawValue)") }
        return l10n.text("build.action.\(build.process.action.rawValue)")
    }

    private var resultSymbol: String? {
        guard request == nil else { return nil }
        switch build.activity?.stage {
        case .succeeded: return "checkmark.circle"
        case .failed: return "exclamationmark.circle"
        case .interrupted: return "stop.circle"
        default: return nil
        }
    }

    var body: some View {
        let job = build.process
        let source = build.isTracked ? "XBM" : build.activity == nil || build.readsRedirectedOutput ? "xcodebuild" : "MCP"
        let folder = job.project.flatMap { $0.split(separator: "/").dropLast().last.map(String.init) }
        let detail = [job.destinationLabel, job.configuration, folder == job.title ? nil : folder]
            .compactMap { $0 }.joined(separator: " · ")
        let pid = String(job.id.pid)
        let stopLabel = l10n.text(stopping ? "build.stop.wait" : retry ? "build.stop.retry" : "build.stop.label",
                                  job.title, pid)
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(job.title).font(.headline).lineLimit(1).truncationMode(.middle)
                    HStack(spacing: 0) {
                        if !detail.isEmpty {
                            Text(detail).lineLimit(1).truncationMode(.middle)
                            Text(" · ").fixedSize()
                        }
                        Text("\(source) · PID \(pid)").fixedSize()
                    }.font(.caption).foregroundStyle(.secondary)
                }
                .help([job.project, job.configuration, job.destinationLabel, job.matchFields["-derivedDataPath"]]
                    .compactMap { $0 }.joined(separator: "\n"))
                Spacer()
                Button(role: .destructive, action: stop) {
                    Label(stopLabel, systemImage: "stop.fill")
                        .labelStyle(.iconOnly)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color(nsColor: stopping ? .secondaryLabelColor : .systemRed))
                        .frame(width: 30, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .disabled(stopping)
                .help(stopLabel)
                .accessibilityLabel(stopLabel)
            }
            HStack(spacing: 6) {
                Group {
                    if let resultSymbol { Image(systemName: resultSymbol) }
                    else { ProgressView().controlSize(.small) }
                }.accessibilityHidden(true)
                Text(status).font(.subheadline.weight(.medium)).lineLimit(1)
                Spacer()
                Text(elapsed).monospacedDigit().font(.subheadline)
                    .accessibilityLabel(l10n.text("build.elapsed", elapsed))
            }
            VStack(alignment: .leading, spacing: 4) {
                if let activity = build.activity, activity.stage != nil || activity.compileTasks > 0 {
                    if let file = activity.latestCompiledFile {
                        let label = l10n.text("build.latestCompiledFile", file)
                        Text(label).lineLimit(1).truncationMode(.middle).help(label)
                    }
                    HStack(spacing: 8) {
                        if let target = activity.target, target != job.title {
                            Text(target).lineLimit(1).truncationMode(.middle)
                        }
                        if activity.clangObserved == nil, activity.compileTasks > 0 {
                            Spacer(minLength: 0)
                            Text(l10n.text("build.compileTasks", Int64(activity.compileTasks)))
                                .monospacedDigit()
                                .help(l10n.text("build.compileTasksHelp"))
                        }
                    }
                    HStack(spacing: 10) {
                        if let clang = activity.clangObserved, let plan = activity.clangPlanned {
                            Text(l10n.text("build.clangPlanCount", Int64(clang), Int64(plan)))
                                .help(l10n.text("build.clangPlanHelp"))
                        } else if let clang = activity.clangObserved, clang > 0 {
                            Text(l10n.text("build.clangObserved", Int64(clang)))
                        }
                        if let swift = activity.swiftObserved, swift > 0 {
                            Text(l10n.text("build.swiftObserved", Int64(swift)))
                                .help(l10n.text("build.swiftObservedHelp"))
                        }
                    }
                    .monospacedDigit()
                    .lineLimit(1)
                } else {
                    Text(l10n.text(build.isTracked ? "build.waitingForActivity" : "build.noLog"))
                }
            }.font(.caption).foregroundStyle(.secondary)
        }
    }
}

private func elapsedTime(_ duration: TimeInterval) -> String {
    guard let seconds = Int(exactly: max(0, duration.rounded(.down))) else { return "—" }
    if seconds >= 3600 {
        return String(format: "%ld:%02ld:%02ld", seconds / 3600, seconds / 60 % 60, seconds % 60)
    }
    return String(format: "%02ld:%02ld", seconds / 60, seconds % 60)
}

private struct HistoryCleanupMenu: View {
    @Environment(\.monitorLocalization) private var l10n
    let monitor: Monitor
    let selectedKey: String?
    @State private var pendingHistoryCleanup: HistoryCleanup?

    var body: some View {
        let label = l10n.text("history.cleanup")
        return Menu {
            Button(l10n.text("history.clearProject"), role: .destructive) {
                requestHistoryCleanup(.project(selectedKey))
            }
            Button(l10n.text("history.clearAll"), role: .destructive) {
                requestHistoryCleanup(.all)
            }
        } label: {
            Label(label, systemImage: "trash")
                .labelStyle(.iconOnly)
                .font(.system(size: 12, weight: .semibold))
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(label)
        .accessibilityLabel(label)
        .confirmationDialog(
            l10n.text(pendingHistoryCleanup?.titleKey ?? "history.clearAllPrompt"),
            isPresented: Binding(
                get: { pendingHistoryCleanup != nil },
                set: { if !$0 { pendingHistoryCleanup = nil } }
            ),
            titleVisibility: .visible,
            presenting: pendingHistoryCleanup
        ) { cleanup in
            Button(l10n.text("history.clearConfirm"), role: .destructive) {
                monitor.deleteHistoryRecords(cleanup.ids)
            }
            Button(l10n.text("history.cancel"), role: .cancel) {}
        } message: { cleanup in
            Text(cleanup.message(in: l10n))
        }
    }

    private func requestHistoryCleanup(_ scope: HistoryCleanup.Scope) {
        // New records and changes to the selection must not alter the confirmation.
        pendingHistoryCleanup = HistoryCleanup(records: monitor.history, projectGroups: monitor.historyProjectGroups, scope: scope)
    }
}

private struct HistoryCleanup {
    enum Scope {
        case project(String?)
        case all
    }

    let ids: Set<UUID>
    let projectLabel: String?

    init?(records: [BuildHistoryRecord], projectGroups: [String: String], scope: Scope) {
        guard !records.isEmpty else { return nil }
        switch scope {
        case .project(let selectedKey):
            let projects = HistoryProjects(records: records, groupKeys: projectGroups)
            guard let selection = projects.selection(for: selectedKey),
                  let project = selection.runs.first else { return nil }
            let matches = projects.representatives.filter { $0.projectName == project.projectName }
            projectLabel = historyProjectLabel(project, matches: matches)
            ids = Set(selection.runs.map(\.id))
        case .all:
            projectLabel = nil
            ids = Set(records.map(\.id))
        }
    }

    var titleKey: String {
        projectLabel == nil ? "history.clearAllPrompt" : "history.clearProjectPrompt"
    }

    func message(in l10n: L10n) -> String {
        [
            projectLabel.map { l10n.text("history.clearProjectLabel", $0) },
            l10n.text("history.clearCount", Int64(ids.count)),
            l10n.text("history.clearImpact")
        ].compactMap { $0 }.joined(separator: "\n")
    }
}

private struct HistoryProjects {
    private let groupKeys: [String: String]
    private let runsByGroup: [String: [BuildHistoryRecord]]
    private let firstGroup: String?

    init(records: [BuildHistoryRecord], groupKeys: [String: String]) {
        self.groupKeys = groupKeys
        runsByGroup = Dictionary(grouping: records) { groupKeys[$0.projectKey] ?? $0.projectKey }
        firstGroup = records.first.map { groupKeys[$0.projectKey] ?? $0.projectKey }
    }

    var representatives: [BuildHistoryRecord] { runsByGroup.values.compactMap(\.first) }

    func groupKey(for projectKey: String) -> String { groupKeys[projectKey] ?? projectKey }

    func selection(for selectedKey: String?) -> (key: String, runs: [BuildHistoryRecord])? {
        if let selectedKey {
            // Accept an original key selected before its group was resolved.
            let key = groupKey(for: selectedKey)
            if let runs = runsByGroup[key] { return (key, runs) }
        }
        guard let firstGroup, let runs = runsByGroup[firstGroup] else { return nil }
        return (firstGroup, runs)
    }
}

private struct HistoryPanel: View {
    @Environment(\.monitorLocalization) private var l10n
    let records: [BuildHistoryRecord]
    let projectGroups: [String: String]
    let storageFailed: Bool
    @Binding var selectedKey: String?
    let delete: (Set<UUID>) -> Void
    @State private var showLegacy = false

    var body: some View {
        let tracked = records.filter { $0.projectKey.hasPrefix("tracked:") }
        let legacy = records.filter { !$0.projectKey.hasPrefix("tracked:") }
        let visibleRecords = (tracked.isEmpty || (showLegacy && !legacy.isEmpty)) ? legacy : tracked
        VStack(alignment: .leading, spacing: 10) {
            if storageFailed || records.isEmpty {
                Label(l10n.text(storageFailed ? "history.storageFailed" : "history.empty"),
                      systemImage: storageFailed ? "exclamationmark.triangle" : "clock")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, minHeight: records.isEmpty ? 86 : 0)
                    .padding(12)
                    .floatingCard()
            }
            if !tracked.isEmpty && !legacy.isEmpty {
                Picker(l10n.text("history.recordSource"), selection: $showLegacy) {
                    Text(l10n.text("history.tracked")).tag(false)
                    Text(l10n.text("history.legacy")).tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            // The old history is still accessible, but unverified directories
            // do not compete with explicitly identified projects in the picker.
            let projects = HistoryProjects(records: visibleRecords, groupKeys: projectGroups)
            if let selection = projects.selection(for: selectedKey), let current = selection.runs.first {
                let choices = projects.representatives.sorted { $0.startedAt > $1.startedAt }
                let byName = Dictionary(grouping: choices, by: \.projectName)
                Picker(l10n.text("history.project"), selection: Binding(
                    get: { selection.key }, set: { selectedKey = $0 }
                )) {
                    ForEach(choices, id: \.projectKey) { project in
                        Text(verbatim: historyProjectLabel(project, matches: byName[project.projectName] ?? []))
                            .lineLimit(1).truncationMode(.middle)
                            .tag(projects.groupKey(for: project.projectKey))
                    }
                }
                .pickerStyle(.menu)
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(current.projectKey.hasPrefix("/") ? current.projectKey : current.projectName)
                .padding(.horizontal, 4)
                .onChange(of: selection.key, initial: true) { selectedKey = selection.key }

                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(selection.runs) { record in
                            HistoryRow(record: record) { delete([record.id]) }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .floatingCard()
                        }
                    }
                }
                .contentMargins(4, for: .scrollContent)
                .scrollBounceBehavior(.basedOnSize)
                .scrollIndicators(.never, axes: .vertical)
                .frame(maxHeight: 400)
                .fixedSize(horizontal: false, vertical: true)
                .id(selection.key)
            }
        }
    }
}

private func historyProjectLabel(_ project: BuildHistoryRecord, matches: [BuildHistoryRecord]) -> String {
    guard matches.count > 1 else { return project.projectName }
    if project.projectKey.hasPrefix("/") {
        let folder = (project.projectKey as NSString).deletingLastPathComponent
        let sameFolder = matches.contains {
            $0.projectKey != project.projectKey && ($0.projectKey as NSString).deletingLastPathComponent == folder
        }
        let path = (sameFolder ? project.projectKey : folder) as NSString
        return "\(project.projectName) · \(path.abbreviatingWithTildeInPath)"
    }
    let index = matches.filter { $0.projectKey < project.projectKey }.count + 1
    return "\(project.projectName) · #\(index)"
}

private struct HistoryRow: View {
    @Environment(\.monitorLocalization) private var l10n
    let record: BuildHistoryRecord
    let delete: () -> Void
    @State private var copied = false
    @State private var confirmingDelete = false

    private var status: (title: String, symbol: String, color: Color) {
        switch record.result {
        case .succeeded: (l10n.text("build.stage.succeeded"), "checkmark.circle.fill", .green)
        case .failed: (l10n.text("build.stage.failed"), "xmark.circle.fill", .red)
        case .stopped: (l10n.text("history.stopped"), "stop.circle", .secondary)
        case .unknown: (l10n.text("history.unknown"), "questionmark.circle", .secondary)
        }
    }

    var body: some View {
        let start = record.startedAt.formatted(Date.FormatStyle(date: .numeric, time: .standard, locale: l10n.locale))
        let elapsed = elapsedTime(record.duration)
        let status = status
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Label {
                    Text(status.title).font(.subheadline.weight(.medium))
                } icon: {
                    Image(systemName: status.symbol).foregroundStyle(status.color)
                }
                if let variant = record.variant {
                    Text(verbatim: variant).foregroundStyle(.secondary)
                        .lineLimit(1).help(variant)
                }
                Spacer(minLength: 0)
                Text(start).foregroundStyle(.secondary)
                    .help(l10n.text("history.started", start))
                    .accessibilityLabel(l10n.text("history.started", start))
                HStack(spacing: 3) {
                    Image(systemName: "timer").foregroundStyle(.secondary)
                    Text(elapsed)
                }
                .fixedSize()
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(l10n.text("build.elapsed", elapsed))
                .help(l10n.text("build.elapsed", elapsed))
            }
            .font(.caption).monospacedDigit()
            HStack(spacing: 2) {
                if let command = record.command, !command.isEmpty {
                    Text(verbatim: command)
                        .font(.system(.caption, design: .monospaced))
                        .lineLimit(1).truncationMode(.middle)
                        .textSelection(.enabled).help(command)
                    Spacer(minLength: 0)
                    PanelIconButton(label: l10n.text(copied ? "history.copied" : "history.copy"),
                                    symbol: copied ? "checkmark" : "doc.on.doc") {
                        NSPasteboard.general.clearContents()
                        copied = NSPasteboard.general.setString(command, forType: .string)
                    }
                    .task(id: copied) {
                        guard copied else { return }
                        try? await Task.sleep(for: .seconds(1.5))
                        copied = false
                    }
                } else {
                    Text(l10n.text("history.noCommand")).font(.caption).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                }
                PanelIconButton(label: l10n.text("history.delete"), symbol: "trash") {
                    confirmingDelete = true
                }
                .confirmationDialog(l10n.text("history.deletePrompt"), isPresented: $confirmingDelete,
                                    titleVisibility: .visible) {
                    Button(l10n.text("history.delete"), role: .destructive, action: delete)
                    Button(l10n.text("history.cancel"), role: .cancel) {}
                } message: {
                    Text(verbatim: "\(record.projectName) · \(start)")
                }
            }
            if record.result == .failed {
                if record.errors.isEmpty {
                    Text(l10n.text("history.noErrors")).font(.caption).foregroundStyle(.secondary)
                } else {
                    HStack(alignment: .top, spacing: 6) {
                        DisclosureGroup(l10n.text("history.errors", Int64(record.errors.count))) {
                            Text(verbatim: record.errors.joined(separator: "\n\n"))
                                .font(.system(.caption, design: .monospaced))
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .textSelection(.enabled)
                                .padding(.top, 4)
                        }
                        .font(.caption.weight(.medium))
                        Spacer(minLength: 0)
                        Menu {
                            Button(l10n.text("history.copyErrors"), systemImage: "doc.on.doc") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(diagnosticText, forType: .string)
                            }
                            Button(l10n.text("history.exportErrors"), systemImage: "square.and.arrow.up") {
                                exportDiagnostics()
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle").padding(4)
                        }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .fixedSize()
                        .help(l10n.text("history.errorActions"))
                        .accessibilityLabel(l10n.text("history.errorActions"))
                    }
                }
            }
        }
    }

    private var diagnosticText: String {
        [record.projectName, record.startedAt.ISO8601Format(), record.errors.joined(separator: "\n\n")]
            .joined(separator: "\n\n") + "\n"
    }

    private func exportDiagnostics() {
        let text = diagnosticText
        let save = NSSavePanel()
        save.title = l10n.text("history.exportErrors")
        save.allowedContentTypes = [.plainText]
        save.nameFieldStringValue = "xbm-errors-\(record.id.uuidString.prefix(8)).txt"
        save.begin { response in
            guard response == .OK, let url = save.url else { return }
            do {
                try text.write(to: url, atomically: true, encoding: .utf8)
            } catch {
                let alert = NSAlert()
                alert.alertStyle = .warning
                alert.messageText = l10n.text("history.exportFailed")
                alert.runModal()
            }
        }
    }

}
