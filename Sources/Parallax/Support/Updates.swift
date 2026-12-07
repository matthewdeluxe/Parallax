import SwiftUI
import AppKit
import Sparkle

/// Automatic updates through Sparkle. Every update is checked against the EdDSA public key in Info.plist
/// before it's installed, so only builds signed with the project's release key are accepted.
@MainActor @Observable
final class Updates: NSObject, SPUUpdaterDelegate {
    static let shared = Updates()

    @ObservationIgnored private var controller: SPUStandardUpdaterController?
    private(set) var canCheck = false
    /// Bumped when a preference changes, so views re-read them.
    private var revision = 0
    @ObservationIgnored private var observation: NSKeyValueObservation?

    /// Sparkle only runs from a real app bundle that has a feed and key (not `swift run`, not self-tests).
    var isAvailable: Bool { controller != nil }

    func start() {
        let env = ProcessInfo.processInfo.environment
        guard controller == nil,
              Bundle.main.bundleURL.pathExtension == "app",
              Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") != nil,
              Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") != nil,
              !env.keys.contains(where: { $0.hasSuffix("_SELFTEST") }) else { return }
        let c = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: self, userDriverDelegate: nil)
        controller = c
        canCheck = c.updater.canCheckForUpdates
        observation = c.updater.observe(\.canCheckForUpdates, options: [.new]) { [weak self] u, _ in
            MainActor.assumeIsolated { self?.canCheck = u.canCheckForUpdates }
        }
        if env["PARALLAX_CHECK_UPDATES"] != nil { c.updater.checkForUpdatesInBackground() }
    }

    func checkForUpdates() { controller?.checkForUpdates(nil) }

    var automaticallyChecks: Bool {
        get { _ = revision; return controller?.updater.automaticallyChecksForUpdates ?? false }
        set { controller?.updater.automaticallyChecksForUpdates = newValue; revision += 1 }
    }

    var automaticallyDownloads: Bool {
        get { _ = revision; return controller?.updater.automaticallyDownloadsUpdates ?? false }
        set { controller?.updater.automaticallyDownloadsUpdates = newValue; revision += 1 }
    }

    var lastChecked: Date? { controller?.updater.lastUpdateCheckDate }

    // MARK: SPUUpdaterDelegate

    /// Developer override for testing against a local feed.
    nonisolated func feedURLString(for updater: SPUUpdater) -> String? {
        ProcessInfo.processInfo.environment["PARALLAX_FEED_URL"]
    }
}

/// "Check for Updates…" in the Parallax menu.
struct CheckForUpdatesButton: View {
    @State private var updates = Updates.shared

    var body: some View {
        Button("Check for Updates…") { updates.checkForUpdates() }
            .disabled(!updates.canCheck)
    }
}

/// Update preferences, shown in Settings › General.
struct UpdateSettingsSection: View {
    @State private var updates = Updates.shared

    var body: some View {
        Section("Updates") {
            if updates.isAvailable {
                Toggle("Check for updates automatically", isOn: Binding(get: { updates.automaticallyChecks }, set: { updates.automaticallyChecks = $0 }))
                Toggle("Download and install updates in the background", isOn: Binding(get: { updates.automaticallyDownloads }, set: { updates.automaticallyDownloads = $0 }))
                    .disabled(!updates.automaticallyChecks)
                LabeledContent("Version \(Bundle.main.shortVersion)") {
                    Button("Check Now") { updates.checkForUpdates() }.disabled(!updates.canCheck)
                }
                Caption(updates.lastChecked.map { "Last checked \($0.formatted(.relative(presentation: .named)))." + Self.note } ?? Self.note)
            } else {
                Caption("Updates are available in builds made with build.sh. This copy (version \(Bundle.main.shortVersion)) was run from the command line.")
            }
        }
    }

    static let note = " Updates come from the project's GitHub releases and are checked against Parallax's signing key before they're installed."
}

extension Bundle {
    var shortVersion: String { object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev" }
}
