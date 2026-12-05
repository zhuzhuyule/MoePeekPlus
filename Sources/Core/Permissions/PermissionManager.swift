import AppKit

// "AXTrustedCheckOptionPrompt" — same value as kAXTrustedCheckOptionPrompt,
// but using a string literal avoids the concurrency warning on the Unmanaged global var.
nonisolated(unsafe) private let axTrustedPromptKey = "AXTrustedCheckOptionPrompt" as CFString

/// Manages Accessibility and Screen Recording permission states with live refresh and polling.
@MainActor
@Observable
final class PermissionManager: PermissionChecking {
    static let accessibilitySettingsURL = URL(
        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
    )!
    static let screenRecordingSettingsURL = URL(
        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
    )!

    private(set) var isAccessibilityGranted = false
    private(set) var isScreenRecordingGranted = false
    private var pollTimer: Timer?

    private let accessibilityChecker: () -> Bool
    private let screenRecordingChecker: () -> Bool
    private let urlOpener: (URL) -> Void
    private let pollInterval: TimeInterval

    var isPolling: Bool {
        pollTimer != nil
    }

    var allPermissionsGranted: Bool {
        isAccessibilityGranted && isScreenRecordingGranted
    }

    init(
        accessibilityChecker: @escaping () -> Bool = { AXIsProcessTrusted() },
        screenRecordingChecker: @escaping () -> Bool = { CGPreflightScreenCaptureAccess() },
        urlOpener: @escaping (URL) -> Void = { NSWorkspace.shared.open($0) },
        pollInterval: TimeInterval = 1.5
    ) {
        self.accessibilityChecker = accessibilityChecker
        self.screenRecordingChecker = screenRecordingChecker
        self.urlOpener = urlOpener
        self.pollInterval = pollInterval
        refresh()
    }

    /// Synchronously query current macOS TCC trust status so callers never rely on stale cached state.
    func refresh() {
        let accessibility = accessibilityChecker()
        let screenRecording = screenRecordingChecker()
        if accessibility != isAccessibilityGranted {
            isAccessibilityGranted = accessibility
        }
        if screenRecording != isScreenRecordingGranted {
            isScreenRecordingGranted = screenRecording
        }
        if allPermissionsGranted {
            stopPolling()
        }
    }

    /// Prompt the system accessibility permission dialog.
    func requestAccessibility() {
        let options = [axTrustedPromptKey: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        refresh()
        startPolling()
    }

    /// Prompt the system screen recording permission dialog.
    func requestScreenRecording() {
        CGRequestScreenCaptureAccess()
        refresh()
        startPolling()
    }

    /// Open System Settings > Accessibility.
    func openAccessibilitySettings() {
        urlOpener(Self.accessibilitySettingsURL)
        startPolling()
    }

    /// Open System Settings > Screen Recording.
    func openScreenRecordingSettings() {
        urlOpener(Self.screenRecordingSettingsURL)
        startPolling()
    }

    /// Start polling permissions every `pollInterval` seconds (default 1.5s) until both are granted.
    func startPolling() {
        refresh()
        guard !allPermissionsGranted, pollTimer == nil else { return }
        pollTimer = Timer.scheduledTimer(withTimeInterval: pollInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refresh()
            }
        }
    }

    func stopPolling() {
        pollTimer?.invalidate()
        pollTimer = nil
    }
}

@MainActor
protocol PermissionChecking: AnyObject {
    var isAccessibilityGranted: Bool { get }
    var isScreenRecordingGranted: Bool { get }
    func refresh()
}

extension PermissionChecking {
    func refresh() {}
}
