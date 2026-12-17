import AppKit
import SwiftUI

struct MonitorPanel: View {
    let monitor: Monitor
    let updates: Updates
    let language: LanguagePreferences
    private var l10n: L10n { language.localization }
    @State private var page = PanelPage.builds

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Label(l10n.text("panel.\(page.rawValue)"), systemImage: page.symbol)
                    .font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                if page == .builds, !monitor.builds.isEmpty {
                    Text(l10n.text("panel.running", Int64(monitor.builds.count)))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 4)

            switch page {
            case .builds: buildList
            case .settings: SettingsPanel(updates: updates, language: language)
            case .history:
                HistoryPanel(records: monitor.history, storageFailed: monitor.historyStorageFailed,
                             delete: monitor.deleteHistoryRecord)
            }

            HStack {
                Spacer()
                PanelActions(page: $page)
            }
            .padding(.horizontal, 3)
            .padding(.top, 2)
        }
        .padding(14)
        .frame(width: 386)
        .environment(\.monitorLocalization, l10n)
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
        let source = build.activity == nil ? "xcodebuild" : "MCP"
        let folder = job.project.flatMap { $0.split(separator: "/").dropLast().last.map(String.init) }
        let detail = [folder == job.title ? nil : folder, job.configuration]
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
                .help([job.project, job.configuration, job.matchFields["-destination"], job.matchFields["-derivedDataPath"]]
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
                if let activity = build.activity {
                    if let file = activity.latestCompiledFile {
                        let label = l10n.text("build.latestCompiledFile", file)
                        Text(label).lineLimit(1).truncationMode(.middle).help(label)
                    }
                    HStack(spacing: 8) {
                        if let target = activity.target, target != job.title {
                            Text(target).lineLimit(1).truncationMode(.middle)
                        }
                        if activity.compileTasks > 0 {
                            Spacer(minLength: 0)
                            Text(l10n.text("build.compileTasks", Int64(activity.compileTasks)))
                                .monospacedDigit()
                                .help(l10n.text("build.compileTasksHelp"))
                        }
                    }
                } else {
                    Text(l10n.text("build.noLog"))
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

private struct HistoryPanel: View {
    @Environment(\.monitorLocalization) private var l10n
    let records: [BuildHistoryRecord]
    let storageFailed: Bool
    let delete: (UUID) -> Void
    @State private var selectedKey: String?
    @State private var contentHeight: CGFloat = 400

    var body: some View {
        if storageFailed || records.isEmpty {
            Label(l10n.text(storageFailed ? "history.storageFailed" : "history.empty"),
                  systemImage: storageFailed ? "exclamationmark.triangle" : "clock")
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, minHeight: records.isEmpty ? 86 : 0)
                .padding(12)
                .floatingCard()
        }
        // Keep the selected project stable as new runs arrive. If its last
        // failure was deleted, fall back to the most recent remaining run.
        let projects = Dictionary(grouping: records, by: \.projectKey)
        if let current = selectedKey.flatMap({ projects[$0]?.first }) ?? records.first {
            let choices = projects.values.compactMap(\.first).sorted { $0.startedAt > $1.startedAt }
            let byName = Dictionary(grouping: choices, by: \.projectName)
            Picker(l10n.text("history.project"), selection: Binding(
                get: { current.projectKey }, set: { selectedKey = $0 }
            )) {
                ForEach(choices, id: \.projectKey) { project in
                    Text(verbatim: projectLabel(project, matches: byName[project.projectName] ?? []))
                        .lineLimit(1).truncationMode(.middle)
                        .tag(project.projectKey)
                }
            }
            .pickerStyle(.menu)
            .frame(maxWidth: .infinity, alignment: .leading)
            .help(current.projectKey.hasPrefix("/") ? current.projectKey : current.projectName)
            .padding(.horizontal, 4)
            .onChange(of: current.projectKey, initial: true) { selectedKey = current.projectKey }

            ScrollView {
                LazyVStack(spacing: 8) {
                    ForEach(projects[current.projectKey] ?? []) { record in
                        HistoryRow(record: record) { delete(record.id) }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .floatingCard()
                    }
                }
                .onGeometryChange(for: CGFloat.self) { min($0.size.height + 8, 400) } action: { contentHeight = $0 }
            }
            .contentMargins(4, for: .scrollContent)
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: contentHeight)
            .id(current.projectKey)
        }
    }

    private func projectLabel(_ project: BuildHistoryRecord, matches: [BuildHistoryRecord]) -> String {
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
                if record.result == .failed {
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
            }
            if record.result == .failed {
                if record.errors.isEmpty {
                    Text(l10n.text("history.noErrors")).font(.caption).foregroundStyle(.secondary)
                } else {
                    DisclosureGroup(l10n.text("history.errors", Int64(record.errors.count))) {
                        Text(verbatim: record.errors.joined(separator: "\n\n"))
                            .font(.system(.caption, design: .monospaced))
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                            .padding(.top, 4)
                    }
                    .font(.caption.weight(.medium))
                }
            }
        }
    }
}
