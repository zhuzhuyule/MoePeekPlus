import Defaults
import Foundation
import Observation

/// Global single-flight background discovery coordinator for local AI CLIs (agy / opencode / gemini / claude / codex).
///
/// SECURITY & ANTI-RISK INVARIANT:
/// - Background silent discovery ONLY runs `ACPDiscovery.discoverAll()` (executable path + `--version`).
/// - It NEVER starts Tier 1 ACP sessions (`initialize` / `session/new`) on app launch or tab switch.
/// - Shared discovery uses per-generation waiter reference counting so cancelling one caller never kills
///   a coalesced peer waiter; the underlying task cancels only when all waiters for that generation leave
///   or when `force: true` / `cancelDiscovery()` explicitly supersedes it.
@MainActor @Observable
final class ACPDiscoveryCoordinator {
    static let shared = ACPDiscoveryCoordinator()

    private struct DiscoveryWaiter {
        let generation: UInt64
        let continuation: CheckedContinuation<[ACPDiscoveredAgent], Never>
    }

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

    @ObservationIgnored private var inFlightTask: Task<Void, Never>?
    @ObservationIgnored private var generation: UInt64 = 0
    @ObservationIgnored private var waiters: [UUID: DiscoveryWaiter] = [:]
    @ObservationIgnored private var preCancelledWaiterIDs: Set<UUID> = []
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
    /// - When `force == false`: coalesces onto any in-flight discovery via reference-counted waiter tracking,
    ///   or returns cached session results if already discovered and global discovery state is present.
    /// - When `force == true`: cancels any older in-flight probe, drains old waiters, and executes a fresh scan.
    @discardableResult
    func discoverIfNeeded(force: Bool = false) async -> [ACPDiscoveredAgent] {
        guard !Task.isCancelled else {
            return discoveredAgents
        }

        if !force {
            if inFlightTask != nil {
                return await attachWaiter(forGeneration: generation)
            }
            let hasGlobalStamp = !persistToGlobalDefaults || Defaults[.acpLastDiscoveryAt] != nil
            if hasCompletedDiscoveryInSession && !discoveredAgents.isEmpty && hasGlobalStamp {
                return discoveredAgents
            }
        } else {
            // Supersede any existing run and drain old waiters without leaking continuations.
            inFlightTask?.cancel()
            inFlightTask = nil
            drainAllWaiters(returning: discoveredAgents)
        }

        generation &+= 1
        let token = generation
        isDiscovering = true
        lastDiscoveryError = nil

        let discoveryEngine = self.discovery
        let hardTimeout = self.timeout

        inFlightTask = Task<Void, Never> { @MainActor [weak self] in
            do {
                let results = try await runWithHardTimeout(hardTimeout) {
                    await discoveryEngine.discoverAll()
                }
                try Task.checkCancellation()
                guard let self, self.generation == token else { return }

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
                self.finishDiscoveryRun(token: token, results: results)
            } catch is CancellationError {
                self?.finishDiscoveryRun(token: token, results: self?.discoveredAgents ?? [])
            } catch let urlError as URLError where urlError.code == .cancelled {
                self?.finishDiscoveryRun(token: token, results: self?.discoveredAgents ?? [])
            } catch let urlError as URLError where urlError.code == .timedOut {
                guard let self, self.generation == token else { return }
                self.lastDiscoveryError = "本机 CLI 探测超时，请稍后重试"
                self.finishDiscoveryRun(token: token, results: self.discoveredAgents)
            } catch {
                guard let self, self.generation == token else { return }
                self.lastDiscoveryError = ACPErrorSanitizer.sanitize(error.localizedDescription)
                self.finishDiscoveryRun(token: token, results: self.discoveredAgents)
            }
        }

        return await attachWaiter(forGeneration: token)
    }

    func cancelDiscovery() {
        inFlightTask?.cancel()
        inFlightTask = nil
        generation &+= 1
        isDiscovering = false
        drainAllWaiters(returning: discoveredAgents)
    }

    // MARK: - Waiter Reference Counting

    private func attachWaiter(forGeneration expectedGeneration: UInt64) async -> [ACPDiscoveredAgent] {
        guard !Task.isCancelled else {
            cancelUnderlyingIfNoWaiters(forGeneration: expectedGeneration)
            return discoveredAgents
        }
        let waiterID = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if self.preCancelledWaiterIDs.remove(waiterID) != nil
                    || Task.isCancelled
                    || self.generation != expectedGeneration
                    || self.inFlightTask == nil
                {
                    continuation.resume(returning: self.discoveredAgents)
                    self.cancelUnderlyingIfNoWaiters(forGeneration: expectedGeneration)
                    return
                }
                self.waiters[waiterID] = DiscoveryWaiter(
                    generation: expectedGeneration,
                    continuation: continuation
                )
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.cancelWaiter(id: waiterID, expectedGeneration: expectedGeneration)
            }
        }
    }

    private func cancelWaiter(id waiterID: UUID, expectedGeneration: UInt64) {
        if let removed = waiters.removeValue(forKey: waiterID) {
            removed.continuation.resume(returning: discoveredAgents)
            cancelUnderlyingIfNoWaiters(forGeneration: removed.generation)
        } else {
            preCancelledWaiterIDs.insert(waiterID)
            cancelUnderlyingIfNoWaiters(forGeneration: expectedGeneration)
        }
    }

    private func cancelUnderlyingIfNoWaiters(forGeneration targetGeneration: UInt64) {
        guard generation == targetGeneration, inFlightTask != nil else { return }
        let hasRemainingWaiters = waiters.values.contains { $0.generation == targetGeneration }
        if !hasRemainingWaiters {
            inFlightTask?.cancel()
            inFlightTask = nil
            isDiscovering = false
        }
    }

    private func finishDiscoveryRun(token: UInt64, results: [ACPDiscoveredAgent]) {
        guard generation == token else { return }
        isDiscovering = false
        inFlightTask = nil
        drainWaiters(forGeneration: token, returning: results)
    }

    private func drainWaiters(forGeneration targetGeneration: UInt64, returning results: [ACPDiscoveredAgent]) {
        let matchingIDs = waiters.compactMap { key, value in
            value.generation == targetGeneration ? key : nil
        }
        var continuations: [CheckedContinuation<[ACPDiscoveredAgent], Never>] = []
        continuations.reserveCapacity(matchingIDs.count)
        for id in matchingIDs {
            if let removed = waiters.removeValue(forKey: id) {
                continuations.append(removed.continuation)
            }
        }
        for continuation in continuations {
            continuation.resume(returning: results)
        }
    }

    private func drainAllWaiters(returning results: [ACPDiscoveredAgent]) {
        let all = Array(waiters.values)
        waiters.removeAll()
        preCancelledWaiterIDs.removeAll()
        for entry in all {
            entry.continuation.resume(returning: results)
        }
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
