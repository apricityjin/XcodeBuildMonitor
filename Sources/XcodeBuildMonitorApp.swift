import AppKit
import SwiftUI

@main @MainActor
final class XcodeBuildMonitorApp: NSObject, NSApplicationDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let popover = NSPopover()
    private let monitor = Monitor()

    static func main() {
        let app = NSApplication.shared
        let delegate = XcodeBuildMonitorApp()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let content = NSHostingController(rootView: MonitorPanel(monitor: monitor))
        content.sizingOptions = [.preferredContentSize, .intrinsicContentSize]
        popover.contentViewController = content
        popover.behavior = .transient
        item.button?.target = self
        item.button?.action = #selector(togglePanel)
        item.button?.imagePosition = .imageLeading
        monitor.onChange = { [weak self] in self?.updateStatusItem() }
        updateStatusItem()
        // During launch the menu bar window can be visible but still have a zero-height frame.
        Task {
            for _ in 0..<40 {
                if let window = item.button?.window, !window.frame.isEmpty {
                    showPanel()
                    break
                }
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showPanel()
        return true
    }

    private func updateStatusItem() {
        let count = monitor.builds.count
        let symbol = monitor.error == nil ? "hammer.fill" : "exclamationmark.triangle"
        let title = "Xcode Build Monitor · \(count) 个构建"
        let icon = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
        icon?.isTemplate = true
        item.button?.image = icon
        item.button?.title = count == 0 ? "" : " \(count)"
        item.button?.toolTip = title
    }

    @objc private func togglePanel() {
        if popover.isShown { popover.performClose(nil) }
        else { showPanel() }
    }

    private func showPanel() {
        guard let button = item.button, !popover.isShown else { return }
        if let view = popover.contentViewController?.view {
            popover.contentSize = view.fittingSize
        }
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
    }
}

@MainActor @Observable
final class Monitor {
    private let scanner = BuildScanner()
    private(set) var builds: [BuildSnapshot] = []
    private(set) var stopping: [ProcessIdentity: Date] = [:]
    var onChange: (() -> Void)?
    private(set) var error: String?
    private(set) var stopError: String?
    private(set) var now = Date()

    init() {
        Task { [weak self] in
            while !Task.isCancelled, let self {
                await sample()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func sample() async {
        let before = (builds.count, error)
        defer {
            if before != (builds.count, error) { onChange?() }
        }
        do {
            builds = try await scanner.sample()
            let visible = Set(builds.map(\.id))
            stopping = stopping.filter { visible.contains($0.key) }
            error = nil
            now = Date()
        } catch {
            builds = []
            self.error = "无法读取构建进程，正在重试。"
        }
    }

    func stop(_ build: BuildSnapshot) {
        if let sent = stopping[build.id], now.timeIntervalSince(sent) < 8 { return }
        do {
            try ProcessTable.interrupt(build.id)
            stopping[build.id] = Date()
            stopError = nil
        } catch {
            stopError = (error as? POSIXError)?.code == .ESRCH
                ? "任务已结束或身份改变，未发送停止信号。"
                : "无法停止 PID \(build.id.pid)：\(error.localizedDescription)"
        }
    }

    func dismissError() { stopError = nil }
}

private struct MonitorPanel: View {
    let monitor: Monitor

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label("Xcode 构建", systemImage: "hammer.fill").font(.headline)
                Spacer()
                Text(monitor.builds.isEmpty ? "本机" : "\(monitor.builds.count) 个进行中")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
            }
            .padding(16)
            Divider()
            if monitor.builds.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: monitor.error == nil ? "checkmark.circle" : "exclamationmark.triangle")
                        .font(.system(size: 26, weight: .light))
                        .foregroundStyle(monitor.error == nil ? Color.secondary : Color.orange)
                    Text(monitor.error ?? "当前没有构建").font(.headline)
                    Text("启动 XcodeBuildMCP 或 xcodebuild 后自动显示")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 28)
            } else {
                ScrollView {
                    VStack(spacing: 10) {
                        ForEach(monitor.builds) { build in
                            BuildRow(build: build, now: monitor.now, request: monitor.stopping[build.id]) {
                                monitor.stop(build)
                            }
                        }
                    }.padding(12)
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(height: min(420, CGFloat(monitor.builds.count) * 118 + 14))
            }
            if let warning = monitor.stopError {
                HStack {
                    Text(warning).font(.caption).foregroundStyle(.orange)
                    Spacer()
                    Button("关闭", systemImage: "xmark", action: monitor.dismissError).labelStyle(.iconOnly)
                }.padding(12)
            }
            Divider()
            HStack {
                Text("仅当前用户 · 每秒刷新").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("退出") { NSApp.terminate(nil) }
                    .keyboardShortcut("q")
                    .help("退出监控，不停止任何构建")
            }.padding(.horizontal, 16).padding(.vertical, 10)
        }
        .frame(width: 386)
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

    var body: some View {
        let job = build.process
        let source = build.activity == nil ? "xcodebuild" : "MCP"
        let folder = job.project.flatMap { path in
            path.split(separator: "/").dropLast().last.map(String.init)
        }
        let detail = [source, job.configuration, folder].compactMap { $0 }
            .joined(separator: "  ·  ")
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(job.title).font(.headline).lineLimit(1).truncationMode(.middle)
                    HStack(spacing: 4) {
                        Text(detail).lineLimit(1).truncationMode(.middle)
                        Text("·  PID \(String(job.id.pid))").fixedSize()
                    }.font(.caption).foregroundStyle(.secondary)
                }
                .help([job.project, job.matchFields["-destination"], job.matchFields["-derivedDataPath"]]
                    .compactMap { $0 }.joined(separator: "\n"))
                Spacer()
                Button(role: .destructive, action: stop) {
                    Label(stopping ? "停止中" : retry ? "重试" : "停止", systemImage: "stop.fill")
                }
                .controlSize(.small)
                .buttonStyle(.bordered).tint(.red).disabled(stopping)
                .help("向 \(job.title)（PID \(String(job.id.pid))）发送中断信号")
                .accessibilityLabel("停止 \(job.title)，PID \(String(job.id.pid))")
            }
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text(stopping ? "等待进程退出" : retry ? "已发中断，进程未退出" : build.activity?.stage ?? "正在\(job.action)")
                    .font(.subheadline.weight(.medium)).lineLimit(1)
                Spacer()
                Text(elapsed).monospacedDigit().font(.subheadline)
            }
            HStack(spacing: 8) {
                if let activity = build.activity {
                    Text(activity.target ?? "最近构建活动").lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Text("已观察 \(activity.steps) 步").monospacedDigit()
                } else {
                    Text("未关联实时日志，仅显示耗时")
                }
            }.font(.caption).foregroundStyle(.secondary)
        }
        .padding(12)
        .frame(height: 108)
        .background(.background.opacity(0.65), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(.quaternary))
    }
}
