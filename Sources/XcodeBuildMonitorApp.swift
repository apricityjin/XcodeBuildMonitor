import AppKit
import SwiftUI

@main @MainActor
final class XcodeBuildMonitorApp: NSObject, NSApplicationDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let popover = NSPopover()
    private let monitor = Monitor()
    private let updates = Updates()
    private let language = LanguagePreferences()

    static func main() {
        let app = NSApplication.shared
        let delegate = XcodeBuildMonitorApp()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let content = NSHostingController(rootView: MonitorPanel(monitor: monitor, updates: updates, language: language))
        content.sizingOptions = [.preferredContentSize, .intrinsicContentSize]
        popover.contentViewController = content
        popover.behavior = .transient
        item.button?.target = self
        item.button?.action = #selector(togglePanel)
        item.button?.imagePosition = .imageLeading
        monitor.onChange = { [weak self] in self?.updateStatusItem() }
        updates.onChange = { [weak self] in self?.updateStatusItem() }
        language.onChange = { [weak self] in self?.updateStatusItem() }
        updateStatusItem()
        updates.scheduleAutomaticChecks()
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
        let symbol = monitor.unavailable ? "exclamationmark.triangle" : "hammer.fill"
        let available = updates.updateTag != nil
        let title = language.localization.text(available ? "statusItem.withUpdate" : "statusItem.label", Int64(count))
        let icon = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
        icon?.isTemplate = true
        item.button?.image = icon
        item.button?.title = (count == 0 ? "" : " \(count)") + (available ? " ↑" : "")
        item.button?.toolTip = title
        item.button?.setAccessibilityLabel(title)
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
    private let scanner = BuildScanner(historyDirectory: FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".xbm", isDirectory: true))
    private var saved = BuildHistorySnapshot()
    var history: [BuildHistoryRecord] { saved.records }
    var historyStorageFailed: Bool { saved.storageFailed }
    private(set) var builds: [BuildSnapshot] = []
    private(set) var stopping: [ProcessIdentity: Date] = [:]
    var onChange: (() -> Void)?
    private(set) var unavailable = false
    private(set) var stopError: StopProblem?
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
        let before = (builds.count, unavailable)
        defer {
            if before != (builds.count, unavailable) { onChange?() }
        }
        do {
            builds = try await scanner.sample()
            let snapshot = await scanner.historySnapshot
            if saved != snapshot { saved = snapshot }
            let visible = Set(builds.map(\.id))
            stopping = stopping.filter { visible.contains($0.key) }
            unavailable = false
            now = Date()
        } catch {
            builds = []
            unavailable = true
        }
    }

    func deleteHistoryRecord(_ id: UUID) {
        Task { saved = await scanner.deleteHistoryRecord(id) }
    }

    func stop(_ build: BuildSnapshot) {
        if let sent = stopping[build.id], now.timeIntervalSince(sent) < 8 { return }
        do {
            try ProcessTable.interrupt(build.id)
            stopping[build.id] = Date()
            stopError = nil
        } catch {
            stopError = (error as? POSIXError)?.code == .ESRCH
                ? .identityChanged : .failed(build.id.pid)
        }
    }

    func dismissError() { stopError = nil }
}

enum StopProblem {
    case identityChanged, failed(pid_t)

    func message(in l10n: L10n) -> String {
        switch self {
        case .identityChanged: return l10n.text("build.stop.identityChanged")
        case .failed(let pid): return l10n.text("build.stop.failed", String(pid))
        }
    }
}
