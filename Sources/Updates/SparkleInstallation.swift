import AppKit
import Observation
import Sparkle

@MainActor @Observable
final class SparkleInstallation {
    private let controller: SPUStandardUpdaterController
    #if XBM_LOCAL_BRIDGE_TEST
    private let bridgeProbe: LocalBridgeProbe
    #endif
    @ObservationIgnored private var readiness: NSKeyValueObservation?
    private(set) var canStart = false

    init?() {
        // An unconfigured source build can still check release metadata, but not install an update.
        guard let key = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String,
              Data(base64Encoded: key)?.count == 32 else { return nil }
        #if XBM_LOCAL_BRIDGE_TEST
        guard LocalBridgeProbe.isExplicitlyEnabled() else {
            LocalBridgeProbe.report("refusing to start outside the explicitly authorized bridge configuration")
            return nil
        }
        let probe = LocalBridgeProbe()
        bridgeProbe = probe
        controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: probe, userDriverDelegate: nil)
        #else
        controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: nil, userDriverDelegate: nil)
        #endif
    }

    func start() {
        guard readiness == nil else { return }
        readiness = controller.updater.observe(\.canCheckForUpdates, options: .new) { [weak self] _, _ in
            Task { @MainActor [weak self] in self?.refreshReadiness() }
        }
        controller.startUpdater()
        refreshReadiness()
        #if XBM_LOCAL_BRIDGE_TEST
        LocalBridgeProbe.report("starting one signed in-app update check")
        controller.updater.checkForUpdatesInBackground()
        #endif
    }

    func install() {
        guard controller.updater.canCheckForUpdates else { return }
        NSApp.activate()
        // Sparkle owns the confirmation, signature verification, replacement and restart of this bundle.
        controller.checkForUpdates(nil)
    }

    private func refreshReadiness() {
        canStart = controller.updater.canCheckForUpdates
    }
}

#if XBM_LOCAL_BRIDGE_TEST
/// Only compiled for the deliberately built, never-published 0.3.1 release test.
@MainActor
private final class LocalBridgeProbe: NSObject, SPUUpdaterDelegate {
    private static let appPath = "/Applications/XcodeBuildMonitor.app"
    private static let feed = "https://raw.githubusercontent.com/\(ProjectInfo.slug)/main/updates/appcast.xml"
    private static let enclosure = ProjectInfo.releases.appendingPathComponent(
        "download/v0.4.0/XcodeBuildMonitor-0.4.0-macos-arm64.dmg"
    )

    static func isExplicitlyEnabled() -> Bool {
        let bundle = Bundle.main
        return ProcessInfo.processInfo.arguments.contains("--xbm-local-update-smoke")
            && bundle.bundleURL.resolvingSymlinksInPath().path == appPath
            && bundle.bundleIdentifier == "io.github.apricityjin.XcodeBuildMonitor"
            && bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String == "0.3.1"
            && bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String == "2"
            && bundle.object(forInfoDictionaryKey: "SUFeedURL") as? String == feed
            && bundle.object(forInfoDictionaryKey: "SUDefaultsDomain") as? String
                == "io.github.apricityjin.XcodeBuildMonitor.bridge-test"
            && bundle.object(forInfoDictionaryKey: "SUAllowsAutomaticUpdates") as? Bool == true
            && bundle.object(forInfoDictionaryKey: "SUAutomaticallyUpdate") as? Bool == true
            && bundle.object(forInfoDictionaryKey: "SUAllowsPackageUpdates") as? Bool == false
            && bundle.object(forInfoDictionaryKey: "SUVerifyUpdateBeforeExtraction") as? Bool == true
            && bundle.object(forInfoDictionaryKey: "SURequireSignedFeed") as? Bool == true
            && bundle.object(forInfoDictionaryKey: "SURequireFeedBundleIdentifier") as? Bool == true
            && bundle.object(forInfoDictionaryKey: "SUSignedFeedFailureExpirationInterval") as? Int == 0
    }

    func feedURLString(for updater: SPUUpdater) -> String? { Self.feed }

    func updater(_ updater: SPUUpdater, shouldProceedWithUpdate item: SUAppcastItem, updateCheck: SPUUpdateCheck) throws {
        guard Self.allows(item) else {
            throw NSError(domain: "XBMBridgeSmokeTest", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "The appcast did not offer the exact expected update for this bridge test."
            ])
        }
    }

    func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem,
                 immediateInstallationBlock install: @escaping () -> Void) -> Bool {
        guard Self.allows(item) else { return false }
        Self.report("validated 0.4.0 (3); requesting installer relaunch")
        install()
        return true
    }

    func updater(_ updater: SPUUpdater, didAbortWithError error: any Error) {
        let failure = error as NSError
        Self.report("update aborted: \(failure.domain) code \(failure.code)")
    }

    private static func allows(_ item: SUAppcastItem) -> Bool {
        item.versionString == "3" && item.displayVersionString == "0.4.0" && item.fileURL == enclosure
    }

    static func report(_ message: String) {
        FileHandle.standardError.write(Data("XBM bridge: \(message)\n".utf8))
    }
}
#endif
