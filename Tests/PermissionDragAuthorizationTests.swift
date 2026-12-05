import Foundation
import Testing
import UniformTypeIdentifiers
@testable import MoePeekPlus

@Suite("Permission Drag Authorization")
@MainActor
struct PermissionDragAuthorizationTests {
    @Test func appBundleItemProviderRegistersFileURLAndResolvesExactBundleURL() async throws {
        let expectedURL = URL(fileURLWithPath: "/Applications/MoePeekPlus.app")
        let provider = PermissionDragItemFactory.makeAppBundleItemProvider(bundleURL: expectedURL)

        #expect(provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier))
        #expect(provider.suggestedName == "MoePeekPlus")

        let loadedURL = try await loadFileURL(from: provider)
        #expect(loadedURL.standardizedFileURL == expectedURL.standardizedFileURL)
    }

    @Test func appBundleItemProviderDefaultsToMainBundleURL() async throws {
        let provider = PermissionDragItemFactory.makeAppBundleItemProvider()

        #expect(provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier))

        let loadedURL = try await loadFileURL(from: provider)
        #expect(loadedURL.standardizedFileURL == Bundle.main.bundleURL.standardizedFileURL)
    }

    @Test func permissionDeepLinkURLsAreConstructedCorrectly() {
        #expect(
            PermissionManager.accessibilitySettingsURL.absoluteString
                == "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        )
        #expect(
            PermissionManager.screenRecordingSettingsURL.absoluteString
                == "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
        )

        var openedURLs: [URL] = []
        let manager = PermissionManager(
            accessibilityChecker: { false },
            screenRecordingChecker: { false },
            urlOpener: { openedURLs.append($0) },
            pollInterval: 60
        )
        defer { manager.stopPolling() }

        manager.openAccessibilitySettings()
        manager.openScreenRecordingSettings()

        #expect(openedURLs == [
            PermissionManager.accessibilitySettingsURL,
            PermissionManager.screenRecordingSettingsURL,
        ])
        #expect(manager.isPolling)
    }

    @Test func pollingFlipsPermissionStatesAndAutoStopsWhenAllGranted() async throws {
        var accessibilityGranted = false
        var screenRecordingGranted = false

        let manager = PermissionManager(
            accessibilityChecker: { accessibilityGranted },
            screenRecordingChecker: { screenRecordingGranted },
            urlOpener: { _ in },
            pollInterval: 0.02
        )
        defer { manager.stopPolling() }

        #expect(!manager.isAccessibilityGranted)
        #expect(!manager.isScreenRecordingGranted)
        #expect(!manager.allPermissionsGranted)
        #expect(!manager.isPolling)

        manager.startPolling()
        #expect(manager.isPolling)

        accessibilityGranted = true
        let accessibilityFlipped = await waitUntil(timeoutSeconds: 1.0) {
            manager.isAccessibilityGranted
        }
        #expect(accessibilityFlipped)
        #expect(!manager.isScreenRecordingGranted)
        #expect(!manager.allPermissionsGranted)
        #expect(manager.isPolling)

        screenRecordingGranted = true
        let allFlippedAndStopped = await waitUntil(timeoutSeconds: 1.0) {
            manager.isScreenRecordingGranted && manager.allPermissionsGranted && !manager.isPolling
        }
        #expect(allFlippedAndStopped)
        #expect(manager.isAccessibilityGranted)
        #expect(manager.isScreenRecordingGranted)
        #expect(manager.allPermissionsGranted)
        #expect(!manager.isPolling)
    }

    // MARK: - Helpers

    private func loadFileURL(from provider: NSItemProvider) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, error in
                if let error {
                    continuation.resume(throwing: error)
                    return
                }
                if let url = item as? URL {
                    continuation.resume(returning: url)
                } else if let data = item as? Data,
                          let url = URL(dataRepresentation: data, relativeTo: nil)
                {
                    continuation.resume(returning: url)
                } else if let nsURL = item as? NSURL, let url = nsURL as URL? {
                    continuation.resume(returning: url)
                } else {
                    continuation.resume(
                        throwing: NSError(
                            domain: "PermissionDragAuthorizationTests",
                            code: 1,
                            userInfo: [NSLocalizedDescriptionKey: "Unexpected fileURL item: \(String(describing: item))"]
                        )
                    )
                }
            }
        }
    }

    private func waitUntil(
        timeoutSeconds: TimeInterval,
        condition: @MainActor () -> Bool
    ) async -> Bool {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            if condition() {
                return true
            }
            try? await Task.sleep(for: .milliseconds(15))
        }
        return condition()
    }
}
