import Foundation
import Testing
@testable import MoePeekPlus

/// Records telemetry ping requests handed to a stubbed session and can simulate a
/// timeout failure without any real network traffic.
private final class TelemetryStubURLProtocol: URLProtocol {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var recorded: [URLRequest] = []
    nonisolated(unsafe) private static var failure: Error?

    static func reset(failure: Error? = nil) {
        lock.lock()
        defer { lock.unlock() }
        Self.failure = failure
        Self.recorded = []
    }

    static var requestCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return recorded.count
    }

    static var lastRequest: URLRequest? {
        lock.lock()
        defer { lock.unlock() }
        return recorded.last
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        Self.recorded.append(request)
        let failure = Self.failure
        Self.lock.unlock()

        if let failure {
            client?.urlProtocol(self, didFailWithError: failure)
            return
        }
        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
        else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data())
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@Suite("MPP-DEV-TELEMETRY-APP-01 Anonymous Install ID & Daily Ping")
@MainActor
struct TelemetryControllerTests {
    private let fixedNow = Date(timeIntervalSince1970: 1_800_000_000)

    private func makeIsolatedDefaults() -> (defaults: UserDefaults, suiteName: String) {
        let suiteName = "com.zac.MoePeekPlus.tests.telemetry.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        return (defaults, suiteName)
    }

    private func makeController(
        defaults: UserDefaults,
        now: @escaping @MainActor () -> Date,
        os: String = "15.4"
    ) -> TelemetryController {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [TelemetryStubURLProtocol.self]
        return TelemetryController(
            userDefaults: defaults,
            session: URLSession(configuration: configuration),
            bundle: .main,
            now: now,
            osVersionString: { os }
        )
    }

    /// Polls the stub until at least `count` requests are recorded; returns the final count.
    private func waitForRequests(_ count: Int, timeout: TimeInterval = 2) async -> Int {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if TelemetryStubURLProtocol.requestCount >= count { break }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        return TelemetryStubURLProtocol.requestCount
    }

    private func telemetryKeys(in defaults: UserDefaults) -> [String] {
        defaults.dictionaryRepresentation().keys
            .filter { $0.hasPrefix("telemetry") }
            .sorted()
    }

    @Test func installIDIsPureRandomUUIDStableAcrossRestarts() throws {
        let (defaults, suiteName) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let controller = makeController(defaults: defaults, now: { self.fixedNow })
        let first = controller.installID()

        // Purely random and a well-formed UUID (36 chars incl. dashes).
        try #require(UUID(uuidString: first) != nil)
        #expect(first.count == 36)

        // Repeat call and simulated relaunch (new controller, same store) reuse it.
        #expect(controller.installID() == first)
        let relaunched = makeController(defaults: defaults, now: { self.fixedNow })
        #expect(relaunched.installID() == first)

        // Persisted under the agreed key.
        #expect(defaults.string(forKey: TelemetryController.installIDDefaultsKey) == first)

        // A different install (fresh store) mints a different random ID — no hardware derivation.
        let (otherDefaults, otherSuite) = makeIsolatedDefaults()
        defer { otherDefaults.removePersistentDomain(forName: otherSuite) }
        #expect(makeController(defaults: otherDefaults, now: { self.fixedNow }).installID() != first)
    }

    @Test func pingURLMatchesSpecifiedEndpointAndQuery() throws {
        let url = try #require(TelemetryController.makePingURL(iid: "A1B2C3", version: "0.22.0", os: "15.4"))

        let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        #expect(components.scheme == "https")
        #expect(components.host == "support.ause.cc")
        #expect(components.path == "/api/telemetry/ping")
        let query = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(query.first(where: { $0.name == "iid" })?.value == "A1B2C3")
        #expect(query.first(where: { $0.name == "v" })?.value == "0.22.0")
        #expect(query.first(where: { $0.name == "os" })?.value == "15.4")

        // Reserved characters in query values are percent-encoded, never left raw.
        let encoded = try #require(TelemetryController.makePingURL(iid: "a b+c/d", version: "0.22.0", os: "15.4"))
        #expect(!encoded.absoluteString.contains(" "))
        let roundTrip = try #require(URLComponents(url: encoded, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(roundTrip.first(where: { $0.name == "iid" })?.value == "a b+c/d")
    }

    @Test func twentyHourThrottleWindowGatesPings() async throws {
        let (defaults, suiteName) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // No prior attempt → ping fires, attempt time recorded, request matches spec.
        TelemetryStubURLProtocol.reset()
        let controller = makeController(defaults: defaults, now: { self.fixedNow })
        #expect(controller.shouldPing(at: fixedNow))
        controller.performPingIfDue()
        let count = await waitForRequests(1)
        #expect(count == 1)
        #expect(defaults.object(forKey: TelemetryController.lastPingAtDefaultsKey) as? Date == fixedNow)
        let request = try #require(TelemetryStubURLProtocol.lastRequest)
        #expect(request.httpMethod == "GET")
        #expect(request.timeoutInterval == TelemetryController.requestTimeout)
        #expect(request.cachePolicy == .reloadIgnoringLocalCacheData)
        let sentURL = try #require(request.url)
        let sentQuery = try #require(URLComponents(url: sentURL, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(sentQuery.first(where: { $0.name == "iid" })?.value == controller.installID())
        #expect(sentQuery.first(where: { $0.name == "v" })?.value == "0.22.0")
        #expect(sentQuery.first(where: { $0.name == "os" })?.value == "15.4")

        // Second call well inside the 20h window stays silent.
        controller.pingIfDue()
        #expect(await waitForRequests(1) == 1)

        // 19h after the attempt → still throttled; fresh store mirroring the preset window.
        let (recentDefaults, recentSuite) = makeIsolatedDefaults()
        defer { recentDefaults.removePersistentDomain(forName: recentSuite) }
        recentDefaults.set(fixedNow.addingTimeInterval(-19 * 3600), forKey: TelemetryController.lastPingAtDefaultsKey)
        TelemetryStubURLProtocol.reset()
        #expect(!makeController(defaults: recentDefaults, now: { self.fixedNow }).shouldPing(at: fixedNow))
        makeController(defaults: recentDefaults, now: { self.fixedNow }).performPingIfDue()
        try await Task.sleep(nanoseconds: 300_000_000)
        #expect(TelemetryStubURLProtocol.requestCount == 0)

        // Exactly 20h and 20h+1s after the attempt → window releases, exactly one ping.
        for offset in [TelemetryController.throttleInterval, TelemetryController.throttleInterval + 1] {
            let (dueDefaults, dueSuite) = makeIsolatedDefaults()
            defer { dueDefaults.removePersistentDomain(forName: dueSuite) }
            dueDefaults.set(fixedNow.addingTimeInterval(-offset), forKey: TelemetryController.lastPingAtDefaultsKey)
            TelemetryStubURLProtocol.reset()
            makeController(defaults: dueDefaults, now: { self.fixedNow }).performPingIfDue()
            #expect(await waitForRequests(1) == 1)
        }
    }

    @Test func timeoutFailureIsSilentSingleAttemptWithoutRetry() async throws {
        let (defaults, suiteName) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        TelemetryStubURLProtocol.reset(failure: URLError(.timedOut))
        let controller = makeController(defaults: defaults, now: { self.fixedNow })
        controller.performPingIfDue()

        // Exactly one attempt goes out despite the simulated 5s-style timeout failure.
        #expect(await waitForRequests(1) == 1)
        try await Task.sleep(nanoseconds: 300_000_000)
        #expect(TelemetryStubURLProtocol.requestCount == 1) // no retry queue

        // The failure lands nowhere user-visible: only the two contract keys persist.
        #expect(telemetryKeys(in: defaults) == [
            TelemetryController.installIDDefaultsKey,
            TelemetryController.lastPingAtDefaultsKey,
        ].sorted())
        #expect(defaults.object(forKey: TelemetryController.lastPingAtDefaultsKey) as? Date == fixedNow)

        // A failed attempt also consumes the throttle window — no follow-up ping.
        controller.performPingIfDue()
        #expect(await waitForRequests(1) == 1)
    }

    @Test func testEnvironmentHardDisablesTelemetry() async throws {
        // This process *is* a unit-test run; the public gate must read true and suppress
        // everything (including ID minting and throttle stamping) with zero network traffic.
        #expect(TelemetryController.isRunningUnitTests)

        let (defaults, suiteName) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        TelemetryStubURLProtocol.reset()
        makeController(defaults: defaults, now: { self.fixedNow }).pingIfDue()
        try await Task.sleep(nanoseconds: 300_000_000)
        #expect(TelemetryStubURLProtocol.requestCount == 0)

        // No ID minted, no throttle stamp written — nothing lands in defaults either.
        #expect(telemetryKeys(in: defaults).isEmpty)

        // The ungated path stays available to tests and still fires exactly one ping.
        TelemetryStubURLProtocol.reset()
        makeController(defaults: defaults, now: { self.fixedNow }).performPingIfDue()
        #expect(await waitForRequests(1) == 1)
    }
}
