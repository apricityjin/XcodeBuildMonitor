import AppKit
import SwiftUI

struct MonitorPanel: View {
    let monitor: Monitor
    let updates: Updates
    @State private var showingSettings = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label(
                    L10n.text(showingSettings ? "panel.settings" : "panel.builds"),
                    systemImage: showingSettings ? "gearshape" : "hammer.fill"
                ).font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                if !showingSettings, !monitor.builds.isEmpty {
                    Text(L10n.text("panel.running", Int64(monitor.builds.count)))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(16)
            Divider()

            if showingSettings { SettingsPanel(updates: updates) }
            else { buildList }

            Divider()
            HStack {
                Spacer()
                let settingsLabel = L10n.text(showingSettings ? "action.showBuilds" : "panel.settings")
                Button(settingsLabel, systemImage: showingSettings ? "chevron.backward" : "gearshape") {
                    showingSettings.toggle()
                }
                .labelStyle(.iconOnly)
                .help(settingsLabel)
                .accessibilityLabel(settingsLabel)
                Button(L10n.text("action.quit")) { NSApp.terminate(nil) }
                    .keyboardShortcut("q")
                    .help(L10n.text("help.quit"))
            }.padding(.horizontal, 16).padding(.vertical, 10)
        }
        .frame(width: 386)
    }

    @ViewBuilder private var buildList: some View {
        if monitor.builds.isEmpty {
            Group {
                if monitor.unavailable {
                    Label(L10n.text("monitor.scanFailed"), systemImage: "exclamationmark.triangle")
                } else {
                    Text(L10n.text("monitor.empty")).foregroundStyle(.secondary)
                }
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, minHeight: 100)
            .padding(.horizontal, 16)
        } else if monitor.builds.count > 4 {
            ScrollView { buildRows }
                .scrollBounceBehavior(.basedOnSize)
                .frame(height: 400)
        } else {
            buildRows
        }
        if let warning = monitor.stopError {
            HStack {
                Label(warning.message, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                Spacer()
                Button(L10n.text("action.dismiss"), systemImage: "xmark", action: monitor.dismissError)
                    .labelStyle(.iconOnly)
                    .help(L10n.text("action.dismiss"))
            }.padding(.horizontal, 16).padding(.vertical, 8)
        }
        if let tag = updates.updateTag {
            Divider()
            Link(destination: ProjectInfo.releases) {
                Label(L10n.text("update.banner", tag), systemImage: "arrow.up.right.circle")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 16).padding(.vertical, 8)
            .help(L10n.text("settings.openReleases"))
        }
    }

    private var buildRows: some View {
        VStack(spacing: 0) {
            ForEach(monitor.builds) { build in
                if build.id != monitor.builds.first?.id { Divider().padding(.horizontal, 16) }
                BuildRow(build: build, now: monitor.now, request: monitor.stopping[build.id]) {
                    monitor.stop(build)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            }
        }
    }
}

private struct BuildRow: View {
    let build: BuildSnapshot
    let now: Date
    let request: Date?
    private var stopping: Bool { request.map { now.timeIntervalSince($0) < 8 } ?? false }
    private var retry: Bool { request != nil && !stopping }
    let stop: () -> Void

    private var elapsed: String {
        let seconds = max(0, Int(now.timeIntervalSince(build.id.start)))
        if seconds >= 3600 {
            return String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
        }
        return String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }

    private var status: String {
        if stopping { return L10n.text("build.waitingForExit") }
        if retry { return L10n.text("build.stillRunning") }
        if let stage = build.activity?.stage { return L10n.text("build.stage.\(stage.rawValue)") }
        return L10n.text("build.action.\(build.process.action.rawValue)")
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
        let stopLabel = L10n.text(stopping ? "build.stop.wait" : retry ? "build.stop.retry" : "build.stop.label",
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
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Color(nsColor: stopping ? .secondaryLabelColor : .systemRed))
                        .frame(width: 44, height: 44)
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
                    .accessibilityLabel(L10n.text("build.elapsed", elapsed))
            }
            HStack(spacing: 8) {
                if let activity = build.activity {
                    if let target = activity.target, target != job.title {
                        Text(target).lineLimit(1).truncationMode(.middle)
                    }
                    Spacer(minLength: 0)
                    Text(L10n.text("build.stepCount", Int64(activity.steps))).monospacedDigit()
                } else {
                    Text(L10n.text("build.noLog"))
                }
            }.font(.caption).foregroundStyle(.secondary)
        }
    }
}
