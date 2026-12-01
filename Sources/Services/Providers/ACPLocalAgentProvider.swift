import Defaults
import Foundation
import SwiftUI

/// Local AI CLI translation & action provider backed by `ACPCore` in strict read-only (`advisory`) mode.
/// Integrates seamlessly with `TranslationProviderRegistry`, `ModelTierRouter`, `ModelSlotProvider`,
/// 4 translation modes, and all 7 built-in action prompts without reading or storing account credentials.
struct ACPLocalAgentProvider: ParallelModelProvider {
    typealias AdapterFactory = @Sendable (ACPProviderID) -> any UnifiedAcpAdapter

    let acpProviderID: ACPProviderID
    let discovery: ACPDiscovery
    let adapterFactory: AdapterFactory

    var id: String { acpProviderID.providerRegistryID }
    var displayName: String { acpProviderID.displayName }
    let iconSystemName: String = "terminal.fill"
    let category: ProviderCategory = .localCLI
    let supportsStreaming: Bool = true
    let supportsVisionImageInput: Bool = false
    let isAvailable: Bool = true

    let cachedExecutablePathKey: Defaults.Key<String>
    let cachedVersionKey: Defaults.Key<String>
    let cachedUsableKey: Defaults.Key<Bool>
    let cachedModelCatalogKey: Defaults.Key<ACPModelCatalogCache>
    let modelKey: Defaults.Key<String>
    let enabledModelsKey: Defaults.Key<Set<String>>
    let parallelEntriesKey: Defaults.Key<[ParallelModelEntry]>
    let systemPromptKey: Defaults.Key<String>

    init(
        acpProviderID: ACPProviderID,
        discovery: ACPDiscovery = ACPDiscovery(),
        adapterFactory: @escaping AdapterFactory = { ACPLocalAgentProvider.defaultAdapter(for: $0) }
    ) {
        self.acpProviderID = acpProviderID
        self.discovery = discovery
        self.adapterFactory = adapterFactory

        let registryID = acpProviderID.providerRegistryID
        self.cachedExecutablePathKey = Defaults.Key<String>("provider_\(registryID)_cachedExecutablePath", default: "")
        self.cachedVersionKey = Defaults.Key<String>("provider_\(registryID)_cachedVersion", default: "")
        self.cachedUsableKey = Defaults.Key<Bool>("provider_\(registryID)_cachedUsable", default: false)
        self.cachedModelCatalogKey = Defaults.Key<ACPModelCatalogCache>(
            "provider_\(registryID)_modelCatalogCache",
            default: .empty
        )
        self.modelKey = Defaults.Key<String>("provider_\(registryID)_model", default: "")
        self.enabledModelsKey = Defaults.Key<Set<String>>("provider_\(registryID)_enabledModels", default: [])
        self.parallelEntriesKey = Defaults.Key<[ParallelModelEntry]>("provider_\(registryID)_parallelEntries", default: [])
        self.systemPromptKey = Defaults.Key<String>(
            "provider_\(registryID)_systemPrompt",
            default: ActionPromptTemplates.defaultTranslationSystemPrompt
        )
    }

    static func defaultAdapter(for providerID: ACPProviderID) -> any UnifiedAcpAdapter {
        switch providerID.tier {
        case .tier1NativeACP:
            return ACPStdioAdapter(id: providerID)
        case .tier2CLIStream:
            return ACPTier2StreamAdapter(id: providerID)
        }
    }

    /// Reads ONLY cached `Defaults` discovery state — never spawns a subprocess on `@MainActor`.
    @MainActor
    var isConfigured: Bool {
        let cachedPath = Defaults[cachedExecutablePathKey].trimmingCharacters(in: .whitespacesAndNewlines)
        return !cachedPath.isEmpty && Defaults[cachedUsableKey]
    }

    @MainActor
    func applyDiscoveryResult(_ result: ACPDiscoveredAgent) {
        guard result.providerID == acpProviderID else { return }
        Defaults[cachedExecutablePathKey] = result.executablePath ?? ""
        Defaults[cachedVersionKey] = result.versionString ?? ""
        Defaults[cachedUsableKey] = result.isUsable
    }

    @MainActor
    func clearDiscoveryCache() {
        Defaults[cachedExecutablePathKey] = ""
        Defaults[cachedVersionKey] = ""
        Defaults[cachedUsableKey] = false
    }

    @MainActor
    var cachedModelCatalog: ACPModelCatalogCache {
        Defaults[cachedModelCatalogKey].sanitized()
    }

    /// Persists a sanitized model catalog. Refuses to overwrite an existing non-empty cache with an empty catalog.
    @MainActor
    @discardableResult
    func saveModelCatalog(_ catalog: ACPModelCatalogCache) -> Bool {
        let sanitized = catalog.sanitized()
        if sanitized.isEmpty, !Defaults[cachedModelCatalogKey].sanitized().isEmpty {
            return false
        }
        Defaults[cachedModelCatalogKey] = sanitized
        return true
    }

    @MainActor
    func clearModelCatalog() {
        Defaults[cachedModelCatalogKey] = .empty
    }

    /// Effective selectable models: Tier 1 uses persisted `session/new` catalog; Tier 2 uses official zero-token presets.
    @MainActor
    var effectiveModels: [ACPModelInfo] {
        if acpProviderID.isNativeACP {
            return cachedModelCatalog.models
        }
        return acpProviderID.presetModels
    }

    @MainActor
    var effectiveModelIDs: [String] {
        effectiveModels.map(\.id)
    }

    /// Composes system + user prompts honoring `TranslationRequestContext` overrides (7 built-in actions,
    /// Markdown preservation, and 4 translation modes).
    func composePrompt(
        text: String,
        targetLang: String
    ) -> (systemPrompt: String, userText: String, combinedPrompt: String) {
        let systemPrompt = resolveSystemPrompt(template: Defaults[systemPromptKey], targetLang: targetLang)
        let userText = resolveUserText(text)
        let combined = """
        [System Instructions]
        \(systemPrompt)

        [User Input]
        \(userText)
        """
        return (systemPrompt, userText, combined)
    }

    // MARK: - TranslationProvider Streaming

    func translateStream(
        _ text: String,
        from sourceLang: String?,
        to targetLang: String
    ) -> AsyncThrowingStream<String, Error> {
        translateStream(text, from: sourceLang, to: targetLang, model: Defaults[modelKey])
    }

    func translateStream(
        _ text: String,
        from _: String?,
        to targetLang: String,
        model: String
    ) -> AsyncThrowingStream<String, Error> {
        let composed = composePrompt(text: text, targetLang: targetLang)
        let rawRequestedModel = model
        let timeoutSeconds = TranslationRequestContext.timeoutIntervalOverride
        let turnTimeout: Duration = timeoutSeconds.map { .seconds($0) } ?? .seconds(900)
        let providerID = acpProviderID
        let cachedPath = Defaults[cachedExecutablePathKey].trimmingCharacters(in: .whitespacesAndNewlines)
        let cachedVersion = Defaults[cachedVersionKey].trimmingCharacters(in: .whitespacesAndNewlines)
        let cachedUsable = Defaults[cachedUsableKey]
        let discovery = self.discovery
        let adapterFactory = self.adapterFactory

        return AsyncThrowingStream { continuation in
            let task = Task {
                var isolatedCWD: URL?
                var openedSessionId: String?
                let adapter = adapterFactory(providerID)

                defer {
                    let cwdToClean = isolatedCWD
                    let sessionToClose = openedSessionId
                    if let sessionToClose {
                        Task {
                            await adapter.closeSession(sessionId: sessionToClose)
                            if let cwdToClean {
                                ACPProcessRunner.removeIsolatedCWD(cwdToClean)
                            }
                        }
                    } else if let cwdToClean {
                        ACPProcessRunner.removeIsolatedCWD(cwdToClean)
                    }
                }

                do {
                    let validatedModelID: String?
                    if rawRequestedModel.isEmpty {
                        validatedModelID = nil
                    } else {
                        // Fail-closed CWE-88 validation on raw model string before resolving or spawning any CLI.
                        validatedModelID = try ACPModelIDValidator.validate(rawRequestedModel)
                    }

                    let descriptor = try await Self.resolveDescriptor(
                        providerID: providerID,
                        cachedPath: cachedPath,
                        cachedVersion: cachedVersion,
                        cachedUsable: cachedUsable,
                        modelID: validatedModelID,
                        discovery: discovery
                    )

                    let cwd = try ACPProcessRunner.makeIsolatedReadOnlyCWD()
                    isolatedCWD = cwd

                    let config = ACPSessionConfig(
                        agent: descriptor,
                        client: .moePeekPlus,
                        cwd: cwd,
                        safetyProfile: .advisory,
                        turnTimeout: turnTimeout,
                        modelID: validatedModelID
                    )
                    try ACPComplianceValidator.assertCompliantSessionConfig(config)

                    let sessionInfo = try await adapter.openSession(config: config)
                    openedSessionId = sessionInfo.sessionId

                    let eventStream = adapter.prompt(
                        sessionId: sessionInfo.sessionId,
                        prompt: composed.combinedPrompt,
                        modelId: validatedModelID,
                        timeout: turnTimeout
                    )

                    var receivedAnyText = false
                    for try await event in eventStream {
                        try Task.checkCancellation()
                        switch event {
                        case let .textDelta(chunk):
                            if !chunk.isEmpty {
                                receivedAnyText = true
                                continuation.yield(chunk)
                            }
                        case let .error(code, message, _):
                            let clean = ACPErrorSanitizer.sanitize(message)
                            if code == "429" || clean.lowercased().contains("429") || clean.lowercased().contains("rate limit") {
                                throw ACPError.rateLimited(statusCode: 429, message: clean)
                            }
                            if ACPError.isAuthenticationRequired(codeString: code, message: clean) {
                                throw ACPError.authenticationRequired(provider: providerID, message: clean)
                            }
                            throw TranslationError.apiError(statusCode: 0, message: clean)
                        case .done:
                            break
                        case .status, .thoughtDelta, .toolCall, .permissionRequested, .permissionResolved, .usage:
                            break
                        }
                    }

                    await adapter.closeSession(sessionId: sessionInfo.sessionId)
                    openedSessionId = nil
                    ACPProcessRunner.removeIsolatedCWD(cwd)
                    isolatedCWD = nil

                    if !receivedAnyText {
                        throw TranslationError.emptyResult
                    }
                    continuation.finish()
                } catch is CancellationError {
                    if let sid = openedSessionId {
                        await adapter.cancelTurn(sessionId: sid)
                        await adapter.closeSession(sessionId: sid)
                        openedSessionId = nil
                    }
                    if let cwd = isolatedCWD {
                        ACPProcessRunner.removeIsolatedCWD(cwd)
                        isolatedCWD = nil
                    }
                    continuation.finish()
                } catch {
                    if let sid = openedSessionId {
                        await adapter.closeSession(sessionId: sid)
                        openedSessionId = nil
                    }
                    if let cwd = isolatedCWD {
                        ACPProcessRunner.removeIsolatedCWD(cwd)
                        isolatedCWD = nil
                    }
                    continuation.finish(throwing: error)
                }
            }

            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    // MARK: - Zero-Token Probe & Model Discovery

    func probeReadOnly(timeout: Duration = .seconds(12)) async throws -> ACPProbeResult {
        let discovered = await discovery.discover(acpProviderID)
        await MainActor.run {
            applyDiscoveryResult(discovered)
        }
        guard let descriptor = discovered.descriptor() else {
            throw ACPError.binaryNotFound(provider: acpProviderID)
        }
        if !discovered.meetsMinimumVersion, let minVer = acpProviderID.minimumVersion {
            throw ACPError.versionBelowMinimum(
                provider: acpProviderID,
                detected: discovered.versionString ?? "unknown",
                required: minVer.description
            )
        }
        let adapter = adapterFactory(acpProviderID)
        return try await adapter.probe(agent: descriptor, client: .moePeekPlus, timeout: timeout)
    }

    /// Fetches the model catalog for this ACP CLI provider.
    /// - Tier 1 (Native ACP): performs read-only `session/new`, closes the session immediately,
    ///   and persists `[ACPModelInfo]` + `currentModelId` + `updatedAt` to `Defaults` on `@MainActor`.
    ///   Existing cached catalog is preserved if an error is thrown.
    /// - Tier 2 (`claude` / `codex`): returns official zero-token presets directly without spawning
    ///   any subprocess or consuming tokens.
    func fetchModelCatalog(
        timeout: Duration = .seconds(15),
        persistToDefaults: Bool = true
    ) async throws -> ACPModelCatalogCache {
        guard acpProviderID.isNativeACP else {
            return ACPModelCatalogCache(
                models: acpProviderID.presetModels,
                currentModelId: nil,
                updatedAt: nil
            )
        }

        try Task.checkCancellation()
        let discovered = await discovery.discover(acpProviderID)
        try Task.checkCancellation()

        if persistToDefaults {
            await MainActor.run {
                guard !Task.isCancelled else { return }
                applyDiscoveryResult(discovered)
            }
        }
        guard let descriptor = discovered.descriptor() else {
            throw ACPError.binaryNotFound(provider: acpProviderID)
        }
        if !discovered.meetsMinimumVersion, let minVer = acpProviderID.minimumVersion {
            throw ACPError.versionBelowMinimum(
                provider: acpProviderID,
                detected: discovered.versionString ?? "unknown",
                required: minVer.description
            )
        }

        try Task.checkCancellation()
        let adapter = adapterFactory(acpProviderID)
        let cwd = try ACPProcessRunner.makeIsolatedReadOnlyCWD()
        defer { ACPProcessRunner.removeIsolatedCWD(cwd) }

        let config = ACPSessionConfig(
            agent: descriptor,
            client: .moePeekPlus,
            cwd: cwd,
            safetyProfile: .advisory,
            handshakeTimeout: timeout
        )
        try ACPComplianceValidator.assertCompliantSessionConfig(config)

        let info = try await adapter.openSession(config: config)
        // Always close session cleanly to avoid leaking child processes even if cancelled mid-flight.
        await adapter.closeSession(sessionId: info.sessionId)

        // Strict cancellation gate after `closeSession`: cancelled/stale fetches MUST NOT touch `Defaults`.
        try Task.checkCancellation()

        let catalog = ACPModelCatalogCache(
            models: info.availableModels,
            currentModelId: info.currentModelId,
            updatedAt: Date()
        ).sanitized()

        if persistToDefaults, !catalog.isEmpty {
            try Task.checkCancellation()
            await MainActor.run {
                guard !Task.isCancelled else { return }
                saveModelCatalog(catalog)
            }
        }
        return catalog
    }

    func fetchAvailableModels(timeout: Duration = .seconds(15)) async throws -> [String] {
        let catalog = try await fetchModelCatalog(timeout: timeout)
        return catalog.models.map(\.id)
    }

    @MainActor
    func makeSettingsView() -> AnyView {
        AnyView(ACPLocalAgentSettingsView(provider: self))
    }

    // MARK: - Helpers

    /// Verifies a cached executable path is absolute, NUL-free, and matches the provider's exact binary name.
    static func isValidCachedExecutablePath(_ path: String, for providerID: ACPProviderID) -> Bool {
        guard !path.isEmpty, path.hasPrefix("/"), !path.contains("\0") else { return false }
        return URL(fileURLWithPath: path).lastPathComponent == providerID.binaryName
    }

    private static func resolveDescriptor(
        providerID: ACPProviderID,
        cachedPath: String,
        cachedVersion: String,
        cachedUsable: Bool,
        modelID: String?,
        discovery: ACPDiscovery
    ) async throws -> ACPAgentDescriptor {
        if Self.isValidCachedExecutablePath(cachedPath, for: providerID), cachedUsable {
            let parsed = ACPSemanticVersion.parse(from: cachedVersion)
            if let minVer = providerID.minimumVersion {
                if let parsed {
                    if parsed < minVer {
                        throw ACPError.versionBelowMinimum(
                            provider: providerID,
                            detected: parsed.description,
                            required: minVer.description
                        )
                    }
                    return ACPAgentDescriptor(
                        id: providerID,
                        executablePath: cachedPath,
                        args: providerID.canonicalArgs(modelID: modelID),
                        detectedVersion: parsed
                    )
                }
                // Fail closed when a minimum version is required but cachedVersion is empty/unparseable:
                // fall through to live discovery instead of trusting stale cache.
            } else {
                return ACPAgentDescriptor(
                    id: providerID,
                    executablePath: cachedPath,
                    args: providerID.canonicalArgs(modelID: modelID),
                    detectedVersion: parsed
                )
            }
        }

        let discovered = await discovery.discover(providerID)
        guard let descriptor = discovered.descriptor(modelID: modelID) else {
            throw ACPError.binaryNotFound(provider: providerID)
        }
        if !discovered.meetsMinimumVersion, let minVer = providerID.minimumVersion {
            throw ACPError.versionBelowMinimum(
                provider: providerID,
                detected: discovered.versionString ?? "unknown",
                required: minVer.description
            )
        }
        return descriptor
    }
}
