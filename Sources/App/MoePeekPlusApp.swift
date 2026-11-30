import AppKit

/// Pure AppKit entry point so MoePeekPlus owns a single native `NSStatusItem` via
/// `StatusBarController` (no duplicate SwiftUI `MenuBarExtra` and no SwiftUI `Settings`
/// scene resetting `NSApp` activation policy).
@main
enum MoePeekPlusApp {
    @MainActor
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) {
            app.run()
        }
    }
}
