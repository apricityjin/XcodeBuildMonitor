import Foundation
import Observation

@MainActor @Observable
final class Updates {
    struct Installation {
        let canStart: () -> Bool
        let start: () -> Void
    }

    enum Relation: Equatable {
        case newerRelease, current, newerBuild, cannotCompare
    }

    struct Record: Codable, Equatable {
        let checkedAt: Date
        let result: ReleaseCheck
        var previousSuccessfulTag: String? = nil
        var checkedFromVersion: String? = nil
    }

    private static let automaticKey = "automaticallyChecksForUpdates"
    private static let recordKey = "lastGitHubReleaseCheck"
    private let defaults: UserDefaults
    private let now: () -> Date
    private let installation: Installation?
    private let fetch: @Sendable () async -> ReleaseCheck
    @ObservationIgnored private var checkTask: Task<Void, Never>?
    @ObservationIgnored private var scheduler: Task<Void, Never>?
    @ObservationIgnored private var checkingAutomatically = false
    @ObservationIgnored var onChange: (() -> Void)?
    @ObservationIgnored var onCheckFinished: ((Bool, Bool) -> Void)?
    private(set) var automaticallyChecks: Bool
    private(set) var isChecking = false
    private(set) var last: Record?
    let currentVersion: String?

    var latestTag: String? {
        if case .release(let tag) = last?.result { return tag }
        return last?.previousSuccessfulTag
    }

    var relation: Relation? {
        guard case .release(let latestTag) = last?.result else { return nil }
        guard let currentVersion, let installed = ReleaseVersion(currentVersion), let latest = ReleaseVersion(latestTag)
        else { return .cannotCompare }
        if latest > installed { return .newerRelease }
        return installed > latest ? .newerBuild : .current
    }

    var updateTag: String? { relation == .newerRelease ? latestTag : nil }
    var canInstallUpdate: Bool { installation?.canStart() == true }

    func installUpdate() {
        guard canInstallUpdate else { return }
        installation?.start()
    }

    init(
        defaults: UserDefaults = .standard,
        currentVersion: String? = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
        now: @escaping () -> Date = Date.init,
        installation: Installation? = nil,
        fetch: @escaping @Sendable () async -> ReleaseCheck = { await GitHubReleaseClient.live.latest() }
    ) {
        self.defaults = defaults
        self.currentVersion = currentVersion
        self.now = now
        self.installation = installation
        self.fetch = fetch
        defaults.register(defaults: [Self.automaticKey: true])
        automaticallyChecks = defaults.bool(forKey: Self.automaticKey)
        if let data = defaults.data(forKey: Self.recordKey),
           let cached = try? JSONDecoder().decode(Record.self, from: data),
           Self.canReuse(cached, installedVersion: currentVersion) {
            last = cached
        }
    }

    private static func canReuse(_ cached: Record, installedVersion: String?) -> Bool {
        guard let installedVersion else { return true }
        if let checkedFromVersion = cached.checkedFromVersion {
            // Sparkle relaunches with the new bundle but leaves user defaults intact.
            return checkedFromVersion == installedVersion
        }
        // Older records do not say which bundle performed the check. Preserve
        // a usable cached release, but recheck if it predates this installation.
        let tag = if case .release(let tag) = cached.result { tag } else { cached.previousSuccessfulTag }
        guard let tag, let available = ReleaseVersion(tag),
              let installed = ReleaseVersion(installedVersion) else { return false }
        return available >= installed
    }

    func scheduleAutomaticChecks() {
        guard scheduler == nil else { return }
        scheduler = Task { [weak self] in
            while !Task.isCancelled {
                guard self != nil else { return }
                self?.checkAutomaticallyIfDue()
                try? await Task.sleep(for: .seconds(60 * 60))
            }
        }
    }

    func setAutomatic(_ enabled: Bool) {
        guard automaticallyChecks != enabled else { return }
        automaticallyChecks = enabled
        defaults.set(enabled, forKey: Self.automaticKey)
        if enabled {
            checkAutomaticallyIfDue()
        } else if checkingAutomatically {
            checkTask?.cancel()
            checkTask = nil
            checkingAutomatically = false
            isChecking = false
        }
    }

    @discardableResult
    func checkAutomaticallyIfDue() -> Task<Void, Never>? {
        guard automaticallyChecks else { return nil }
        if let checkedAt = last?.checkedAt, (0..<(24 * 60 * 60.0)).contains(now().timeIntervalSince(checkedAt)) {
            return nil
        }
        return startCheck(automatic: true)
    }

    @discardableResult
    func checkNow() -> Task<Void, Never>? {
        startCheck(automatic: false)
    }

    private func startCheck(automatic: Bool) -> Task<Void, Never>? {
        guard !isChecking else { return nil }
        isChecking = true
        checkingAutomatically = automatic
        let load = fetch
        let task = Task { [weak self] in
            guard !Task.isCancelled else { return }
            let result = await load()
            guard !Task.isCancelled, let self else { return }
            var record = Record(checkedAt: now(), result: result, checkedFromVersion: currentVersion)
            if case .failed = result { record.previousSuccessfulTag = latestTag }
            last = record
            if let data = try? JSONEncoder().encode(record) {
                defaults.set(data, forKey: Self.recordKey)
            }
            checkTask = nil
            checkingAutomatically = false
            isChecking = false
            let succeeded = if case .release = result { true } else { false }
            onCheckFinished?(automatic, succeeded)
            onChange?()
        }
        checkTask = task
        return task
    }
}
