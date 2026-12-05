import Foundation

/// Anonymous install-scale telemetry (`MPP-DEV-TELEMETRY-APP-01`, self-hosted ping, Plan A).
///
/// Contract:
/// - First launch mints a purely random `UUID()` — never derived from any hardware
///   identifier — and persists it under `telemetryInstallID`; reused across restarts.
/// - At most one `GET` ping per 20h window (throttled on the last *attempt*, success or
///   failure) to the self-hosted endpoint with `iid` / `v` / `os` query parameters.
/// - Single attempt with a 5s timeout; failures are fully silent — no retry queue, no
///   alert, no user-visible impact.
/// - Fully decoupled from the Sparkle "automatically checks for updates" toggle:
///   telemetry still fires when update checks are off.
/// - Hard-disabled in unit-test/CI runs via the same `XCTestConfigurationFilePath`
///   isolation signal as `UpdaterController`.
@MainActor
final class TelemetryController {
    static let endpointURLString = "https://support.ause.cc/api/telemetry/ping"
    static let installIDDefaultsKey = "telemetryInstallID"
    static let lastPingAtDefaultsKey = "telemetryLastPingAt"
    static let throttleInterval: TimeInterval = 20 * 60 * 60
    static let requestTimeout: TimeInterval = 5

    /// Same headless isolation signal as `UpdaterController.isRunningUnitTests`.
    static var isRunningUnitTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    static let shared = TelemetryController()

    private let userDefaults: UserDefaults
    private let session: URLSession
    private let bundle: Bundle
    private let now: @MainActor () -> Date
    private let osVersionString: @MainActor () -> String

    init(
        userDefaults: UserDefaults = .standard,
        session: URLSession = TelemetryController.makeSession(),
        bundle: Bundle = .main,
        now: @escaping @MainActor () -> Date = { Date() },
        osVersionString: @escaping @MainActor () -> String = {
            let version = ProcessInfo.processInfo.operatingSystemVersion
            return "\(version.majorVersion).\(version.minorVersion)"
        }
    ) {
        self.userDefaults = userDefaults
        self.session = session
        self.bundle = bundle
        self.now = now
        self.osVersionString = osVersionString
    }

    /// Ephemeral session so the ping neither caches nor inherits shared cookie state.
    static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = requestTimeout
        configuration.timeoutIntervalForResource = requestTimeout
        configuration.waitsForConnectivity = false
        return URLSession(configuration: configuration)
    }

    /// Returns the stable per-install identifier, minting a purely random `UUID()` on
    /// first use. Never derived from hardware, serial numbers, or MAC addresses.
    func installID() -> String {
        if let existing = userDefaults.string(forKey: Self.installIDDefaultsKey),
           UUID(uuidString: existing) != nil {
            return existing
        }
        let fresh = UUID().uuidString
        userDefaults.set(fresh, forKey: Self.installIDDefaultsKey)
        return fresh
    }

    /// Builds `…/api/telemetry/ping?iid=<uuid>&v=<marketing version>&os=<macOS major.minor>`.
    static func makePingURL(iid: String, version: String, os: String) -> URL? {
        var components = URLComponents(string: endpointURLString)
        components?.queryItems = [
            URLQueryItem(name: "iid", value: iid),
            URLQueryItem(name: "v", value: version),
            URLQueryItem(name: "os", value: os),
        ]
        return components?.url
    }

    /// `true` when no ping has been attempted within the last 20h (or ever).
    func shouldPing(at date: Date) -> Bool {
        guard let last = userDefaults.object(forKey: Self.lastPingAtDefaultsKey) as? Date else {
            return true
        }
        return date.timeIntervalSince(last) >= Self.throttleInterval
    }

    /// Fires the daily ping when due; hard-disabled in unit-test runs.
    func pingIfDue() {
        guard !Self.isRunningUnitTests else { return }
        performPingIfDue()
    }

    /// Ungated ping logic shared by `pingIfDue()` in production and by unit tests
    /// (which run inside the disabled test environment and call this directly).
    /// The attempt time is persisted *before* the request so a failed dial never
    /// enters a retry loop; the response is ignored entirely.
    func performPingIfDue() {
        let current = now()
        guard shouldPing(at: current) else { return }

        userDefaults.set(current, forKey: Self.lastPingAtDefaultsKey)
        guard let url = Self.makePingURL(
            iid: installID(),
            version: bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown",
            os: osVersionString()
        ) else { return }

        var request = URLRequest(url: url)
        request.timeoutInterval = Self.requestTimeout
        request.cachePolicy = .reloadIgnoringLocalCacheData
        // Fire-and-forget: single attempt, response ignored, silent on any failure.
        session.dataTask(with: request).resume()
    }
}
