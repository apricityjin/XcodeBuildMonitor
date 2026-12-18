import AppKit
import SwiftUI

@main @MainActor
final class XcodeBuildMonitorApp: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let popover = NSPopover()
    private var panelSession: UUID?
    private var outsideClickMonitor: Any?
    private let monitor = Monitor()
    private let installer = SparkleInstallation()
    private lazy var updates = Updates(installation: installer.map { installer in
        .init(canStart: { installer.canStart }, start: { [weak self] in
            self?.popover.performClose(nil)
            installer.install()
        })
    })
    private let language = LanguagePreferences()

    static func main() {
        let app = NSApplication.shared
        let delegate = XcodeBuildMonitorApp()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Task { await DiagnosticLog.shared.record(.appStarted) }
        popover.delegate = self
        popover.behavior = .transient
        item.button?.target = self
        item.button?.action = #selector(togglePanel)
        item.button?.imagePosition = .imageLeading
        monitor.onChange = { [weak self] in self?.updateStatusItem() }
        updates.onChange = { [weak self] in self?.updateStatusItem() }
        language.onChange = { [weak self] in self?.updateStatusItem() }
        updateStatusItem()
        installer?.start()
        updates.onCheckFinished = { automatic, succeeded in
            Task { await DiagnosticLog.shared.record(.updateCheck(automatic: automatic, succeeded: succeeded)) }
        }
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

    func popoverDidShow(_ notification: Notification) {
        Task { await DiagnosticLog.shared.record(.panelOpened) }
    }

    func popoverDidClose(_ notification: Notification) {
        panelSession = nil
        if let outsideClickMonitor {
            NSEvent.removeMonitor(outsideClickMonitor)
            self.outsideClickMonitor = nil
        }
        Task { await DiagnosticLog.shared.record(.panelClosed) }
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
        guard let button = item.button, panelSession == nil, !popover.isShown else { return }
        let session = UUID()
        panelSession = session
        // Each opening starts at Builds; the monitor, updates and preferences stay alive.
        let content = NSHostingController(rootView: MonitorPanel(
            monitor: monitor, updates: updates, language: language,
            onSizeChange: { [weak self] size in
                Task { @MainActor [weak self] in
                    guard let self, self.panelSession == session, self.popover.isShown else { return }
                    resizePanel(to: size)
                }
            }
        ))
        // Ask SwiftUI for the ideal size while closed, then leave sizing to AppKit.
        content.sizingOptions = [.preferredContentSize]
        let size = content.preferredContentSize
        content.sizingOptions = []
        popover.contentViewController = content
        resizePanel(to: size)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        guard popover.isShown else {
            panelSession = nil
            return
        }
        // The transient popover handles this app's events; a menu-bar-only app
        // may not be active, so also observe clicks delivered to other apps.
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.panelSession == session, self.popover.isShown else { return }
                self.popover.performClose(nil)
            }
        }
    }

    private func resizePanel(to size: NSSize) {
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else { return }
        popover.animates = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let target = NSSize(width: ceil(size.width), height: ceil(size.height))
        guard popover.contentSize != target else { return }
        popover.contentSize = target
    }
}

@MainActor @Observable
final class Monitor {
    private let scanner = BuildScanner(historyDirectory: FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".xbm", isDirectory: true))
    private var saved = BuildHistorySnapshot()
    var history: [BuildHistoryRecord] { saved.records }
    var historyProjectGroups: [String: String] { saved.projectGroups }
    var historyStorageFailed: Bool { saved.storageFailed }
    private(set) var builds: [BuildSnapshot] = []
    private(set) var stopping: [ProcessIdentity: Date] = [:]
    var onChange: (() -> Void)?
    private(set) var unavailable = false
    private(set) var stopError: StopProblem?
    private(set) var now = Date()
    @ObservationIgnored private var reportedAvailability = false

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
        let storageFailedBefore = historyStorageFailed
        defer {
            if before != (builds.count, unavailable) { onChange?() }
            if !reportedAvailability || before.1 != unavailable {
                let available = !unavailable
                Task { await DiagnosticLog.shared.record(.monitorAvailable(available)) }
            }
            if !reportedAvailability || storageFailedBefore != historyStorageFailed {
                let available = !historyStorageFailed
                Task { await DiagnosticLog.shared.record(.historyStorageAvailable(available)) }
            }
            reportedAvailability = true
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

    func deleteHistoryRecords(_ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        Task {
            saved = await scanner.deleteHistoryRecords(ids)
            await DiagnosticLog.shared.record(.historyCleanup(count: ids.count, succeeded: !saved.storageFailed))
        }
    }

    func stop(_ build: BuildSnapshot) {
        if let sent = stopping[build.id], now.timeIntervalSince(sent) < 8 { return }
        do {
            try ProcessTable.interrupt(build.id)
            stopping[build.id] = Date()
            stopError = nil
            Task { await DiagnosticLog.shared.record(.buildStop(succeeded: true)) }
        } catch {
            Task { await DiagnosticLog.shared.record(.buildStop(succeeded: false)) }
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
