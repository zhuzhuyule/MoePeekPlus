import Foundation
import UniformTypeIdentifiers

/// Builds an `NSItemProvider` carrying the app bundle's `.fileURL` representation so users can
/// drag the app token directly into macOS System Settings → Privacy & Security permission lists.
enum PermissionDragItemFactory {
    static func makeAppBundleItemProvider(bundleURL: URL = Bundle.main.bundleURL) -> NSItemProvider {
        let provider = NSItemProvider(object: bundleURL as NSURL)
        provider.suggestedName = bundleURL.deletingPathExtension().lastPathComponent
        if !provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            let fileURLData = bundleURL.dataRepresentation
            provider.registerDataRepresentation(
                forTypeIdentifier: UTType.fileURL.identifier,
                visibility: .all
            ) { completion in
                completion(fileURLData, nil)
                return nil
            }
        }
        return provider
    }
}
