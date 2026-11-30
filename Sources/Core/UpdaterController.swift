import Foundation

/// Auto-update controller intentionally disabled for MoePeekPlus so it never
/// connects to upstream Appcast feeds or presents Sparkle update dialogs.
@Observable
@MainActor
final class UpdaterController {
    let isUpdatesEnabled: Bool = false
    let canCheckForUpdates: Bool = false

    var automaticallyChecksForUpdates: Bool {
        get { false }
        set { /* Intentionally disabled */ }
    }

    init() {}

    func checkForUpdates() {
        // Upstream Sparkle auto-update is permanently disabled in MoePeekPlus.
    }
}
