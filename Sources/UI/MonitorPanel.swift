import AppKit
import SwiftUI

struct MonitorPanel: View {
    let monitor: Monitor
    let updates: Updates
    @State private var showingSettings = false

    var body: some View {
        VStack(spacing: 10) {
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
            .padding(.horizontal, 4)

            if showingSettings { SettingsPanel(updates: updates) }
            else { buildList }

            HStack {
                Spacer()
                PanelActions(showingSettings: showingSettings) { showingSettings.toggle() }
            }
            .padding(.horizontal, 3)
            .padding(.top, 2)
        }
        .padding(14)
        .frame(width: 386)
    }

    @ViewBuilder private var buildList: some View {
        if monitor.builds.isEmpty {
            Group {
                if monitor.unavailable {
                    Label(L10n.text("monitor.scanFailed"), systemImage: "exclamationmark.triangle")
                } else {
                    Label(L10n.text("monitor.empty"), systemImage: "checkmark.circle")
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
                Label(warning.message, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                Spacer()
                PanelIconButton(label: L10n.text("action.dismiss"), symbol: "xmark", action: monitor.dismissError)
            }.padding(.horizontal, 12).padding(.vertical, 6)
                .floatingCard()
        }
        if let tag = updates.updateTag {
            Link(destination: ProjectInfo.releases) {
                HStack {
                    Text(L10n.text("update.banner", tag)).font(.callout)
                    Spacer()
                    Image(systemName: "tag").accessibilityHidden(true)
                }
                .padding(12)
                .contentShape(Rectangle())
            }
            .help(L10n.text("settings.openReleases"))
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
