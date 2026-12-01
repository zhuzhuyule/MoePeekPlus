import Defaults
import Foundation
import Observation

/// Global single-flight background discovery coordinator for local AI CLIs (agy / opencode / gemini / claude / codex).
///
/// SECURITY & ANTI-RISK INVARIANT:
/// - Background silent discovery ONLY runs `ACPDiscovery.discoverAll()` (executable path + `--version`).
/// - It NEVER starts Tier 1 ACP sessions (`initialize` / `session/new`) on app launch or tab switch.
/// - Results are persisted to `Defaults` via `ACPLocalAgentProvider.applyDiscoveryResult(_:)` and published
///   through `@Observable` stored properties + `Defaults[.acpDiscoveryRevision]` so Settings & Model Routing
///   refresh immediately without reopening the window.
@MainActor @Observable
final class ACPDiscoveryCoordinator {
    static let shared = ACPDiscoveryCoordinator()

    // MARK: - Observable Stored State

    private(set) var discoveredAgents: [ACPDiscoveredAgent] = []
    private(set) var isDiscovering: Bool = false
    private(set) var lastDiscoveryAt: Date?
    private(set) var discoveryRevision: Int
    private(set) var hasCompletedDiscoveryInSession: Bool = false
    private(set) var lastDiscoveryError: String?

    // MARK: - Configuration & Single-Flight State

    @ObservationIgnored private let discovery: ACPDiscovery
    @ObservationIgnored private let timeout: Duration
    @ObservationIgnored private let persistToGlobalDefaults: Bool
    @ObservationIgnored private let applyResults: @MainActor ([ACPDiscoveredAgent]) -> Void

    @ObservationIgnored private var inFlightTask: Task<[ACPDiscoveredAgent], Never>?
    @ObservationIgnored private var generation: UInt64 = 0
    @ObservationIgnored private var autoFetchedProviderIDsInSession: Set<ACPProviderID> = []

    init(
        discovery: ACPDiscovery = ACPDiscovery(),
        timeout: Duration = .seconds(8),
        persistToGlobalDefaults: Bool = true,
        applyResults: (@MainActor ([ACPDiscoveredAgent]) -> Void)? = nil
    ) {
        self.discovery = discovery
        self.timeout = timeout
        self.persistToGlobalDefaults = persistToGlobalDefaults
        self.lastDiscoveryAt = persistToGlobalDefaults ? Defaults[.acpLastDiscoveryAt] : nil
        self.discoveryRevision = persistToGlobalDefaults ? Defaults[.acpDiscoveryRevision] : 0
        self.applyResults = applyResults ?? { results in
            for result in results {
                ACPLocalAgentProvider(acpProviderID: result.providerID).applyDiscoveryResult(result)
            }
        }
    }

    func agent(for providerID: ACPProviderID) -> ACPDiscoveredAgent? {
        discoveredAgents.first { $0.providerID == providerID }
    }

    /// Fire-and-forget non-blocking trigger suitable for `AppDelegate` and SwiftUI `.onAppear`.
    func triggerBackgroundDiscoveryIfNeeded(force: Bool = false) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            _ = await self.discoverIfNeeded(force: force)
        }
    }

    /// Runs single-flight binary + `--version` discovery off `@MainActor`.
    /// - When `force == false`: joins any in-flight discovery or returns cached session results if already discovered
    ///   and global discovery state is present.
    /// - When `force == true`: cancels any older in-flight probe and executes a fresh scan.
    @discardableResult
    func discoverIfNeeded(force: Bool = false) async -> [ACPDiscoveredAgent] {
        if !force {
            if let existing = inFlightTask {
                return await existing.value
            }
            let hasGlobalStamp = !persistToGlobalDefaults || Defaults[.acpLastDiscoveryAt] != nil
            if hasCompletedDiscoveryInSession && !discoveredAgents.isEmpty && hasGlobalStamp {
                return discoveredAgents
            }
        } else {
            inFlightTask?.cancel()
            inFlightTask = nil
        }

        generation &+= 1
        let token = generation
        isDiscovering = true
        lastDiscoveryError = nil

        let discoveryEngine = self.discovery
        let hardTimeout = self.timeout

        let task = Task<[ACPDiscoveredAgent], Never> { @MainActor [weak self] in
            defer {
                if let self, self.generation == token {
                    self.isDiscovering = false
                    self.inFlightTask = nil
                }
            }

            do {
                let results = try await runWithHardTimeout(hardTimeout) {
                    await discoveryEngine.discoverAll()
                }
                try Task.checkCancellation()
                guard let self, self.generation == token else { return [] }

                self.applyResults(results)
                self.discoveredAgents = results
                let now = Date()
                self.lastDiscoveryAt = now
                self.hasCompletedDiscoveryInSession = true
                self.discoveryRevision &+= 1
                if self.persistToGlobalDefaults {
                    Defaults[.acpLastDiscoveryAt] = now
                    Defaults[.acpDiscoveryRevision] = self.discoveryRevision
                }
                return results
            } catch is CancellationError {
                return self?.discoveredAgents ?? []
            } catch let urlError as URLError where urlError.code == .cancelled {
                return self?.discoveredAgents ?? []
            } catch {
                guard let self, self.generation == token else { return [] }
                self.lastDiscoveryError = ACPErrorSanitizer.sanitize(error.localizedDescription)
                return self.discoveredAgents
            }
        }

        inFlightTask = task
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            Task { @MainActor [weak self] in
                guard let self, self.generation == token else { return }
                task.cancel()
            }
        }
    }

    func cancelDiscovery() {
        inFlightTask?.cancel()
        inFlightTask = nil
        generation &+= 1
        isDiscovering = false
    }

    // MARK: - Tier 1 Once-Per-Session On-Demand Catalog Auto-Fetch Guard

    /// Returns `true` only when a Tier 1 provider is usable, its persisted model catalog is empty,
    /// and this process lifecycle has not yet attempted an automatic first-fetch for that provider.
    func shouldAutoFetchCatalog(
        for providerID: ACPProviderID,
        isConfigured: Bool,
        cachedCatalog: ACPModelCatalogCache
    ) -> Bool {
        guard providerID.isNativeACP else { return false }
        guard isConfigured else { return false }
        guard cachedCatalog.isEmpty else { return false }
        return !autoFetchedProviderIDsInSession.contains(providerID)
    }

    func markAutoFetchAttempted(for providerID: ACPProviderID) {
        autoFetchedProviderIDsInSession.insert(providerID)
    }

    func resetAutoFetchTracking() {
        autoFetchedProviderIDsInSession.removeAll()
    }
}
