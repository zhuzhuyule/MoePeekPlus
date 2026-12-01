import Foundation

/// Single-flight discovery, model-fetch, and read-only handshake manager for `ACPLocalAgentProvider`.
/// Follows MoePeekPlus's anti-stuck-loading pattern: tracked tasks, monotonic generation tokens,
/// structured hard timeouts, manual cancellation, and `.onDisappear` cleanup.
@MainActor @Observable
final class ACPLocalAgentConnectionManager {
    typealias DiscoverAllRunner = @Sendable () async -> [ACPDiscoveredAgent]
    typealias FetchModelsRunner = @Sendable () async throws -> [String]
    typealias FetchModelCatalogRunner = @Sendable () async throws -> ACPModelCatalogCache
    typealias ProbeRunner = @Sendable () async throws -> ACPProbeResult

    enum TestResult: Equatable {
        case success(protocolVersion: Int, agentName: String?, latencyMs: Int)
        case failure(message: String)
    }

    private let providerID: ACPProviderID
    private let discoveryTimeout: Duration
    private let fetchTimeout: Duration
    private let testTimeout: Duration

    private var discoveryTask: Task<Void, Never>?
    private var fetchTask: Task<Void, Never>?
    private var testTask: Task<Void, Never>?
    private var discoveryToken: UInt64 = 0
    private var fetchToken: UInt64 = 0
    private var testToken: UInt64 = 0

    // MARK: - Observable State

    var discoveredAgents: [ACPDiscoveredAgent] = []
    var isDiscovering: Bool = false
    var discoveryError: String?

    var availableModels: [String] = []
    var modelCatalog: ACPModelCatalogCache = .empty
    var isFetchingModels: Bool = false
    var modelFetchError: String?

    var isTestingConnection: Bool = false
    var testResult: TestResult?

    var currentDiscovery: ACPDiscoveredAgent? {
        discoveredAgents.first { $0.providerID == providerID }
    }

    init(
        providerID: ACPProviderID,
        discoveryTimeout: Duration = .seconds(8),
        fetchTimeout: Duration = .seconds(15),
        testTimeout: Duration = .seconds(12)
    ) {
        self.providerID = providerID
        self.discoveryTimeout = discoveryTimeout
        self.fetchTimeout = fetchTimeout
        self.testTimeout = testTimeout
    }

    // MARK: - Actions

    func refreshDiscovery(
        runner: @escaping DiscoverAllRunner,
        onDiscovered: (([ACPDiscoveredAgent]) -> Void)? = nil
    ) async {
        discoveryTask?.cancel()
        discoveryTask = nil
        discoveryToken &+= 1
        let token = discoveryToken

        isDiscovering = true
        discoveryError = nil

        let timeout = discoveryTimeout
        let task = Task { @MainActor [weak self] in
            defer {
                if let self, self.discoveryToken == token {
                    self.isDiscovering = false
                    self.discoveryTask = nil
                }
            }

            do {
                let results = try await runWithHardTimeout(timeout) {
                    await runner()
                }
                try Task.checkCancellation()
                guard let self, self.discoveryToken == token else { return }

                self.discoveredAgents = results
                onDiscovered?(results)
            } catch is CancellationError {
                return
            } catch let urlError as URLError where urlError.code == .cancelled {
                return
            } catch {
                guard let self, self.discoveryToken == token else { return }
                self.discoveryError = ACPErrorSanitizer.sanitize(error.localizedDescription)
            }
        }

        discoveryTask = task
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    func fetchModels(
        silent: Bool = false,
        runner: @escaping FetchModelsRunner,
        onAutoSelectFirst: ((String) -> Void)? = nil
    ) async {
        fetchTask?.cancel()
        fetchTask = nil
        fetchToken &+= 1
        let token = fetchToken

        isFetchingModels = true
        modelFetchError = nil

        let timeout = fetchTimeout
        let task = Task { @MainActor [weak self] in
            defer {
                if let self, self.fetchToken == token {
                    self.isFetchingModels = false
                    self.fetchTask = nil
                }
            }

            do {
                let models = try await runWithHardTimeout(timeout) {
                    try await runner()
                }
                try Task.checkCancellation()
                guard let self, self.fetchToken == token else { return }

                self.availableModels = models
                if let first = models.first {
                    onAutoSelectFirst?(first)
                }
            } catch is CancellationError {
                return
            } catch let urlError as URLError where urlError.code == .cancelled {
                return
            } catch {
                guard let self, self.fetchToken == token else { return }
                if !silent {
                    self.modelFetchError = ACPErrorSanitizer.sanitize(error.localizedDescription)
                }
            }
        }

        fetchTask = task
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    /// Single-flight model catalog fetch preserving `id`, `name`, `currentModelId`, and `updatedAt`.
    /// On error, existing `modelCatalog` / `availableModels` are intentionally preserved.
    func fetchModelCatalog(
        silent: Bool = false,
        runner: @escaping FetchModelCatalogRunner,
        onCatalogFetched: ((ACPModelCatalogCache) -> Void)? = nil
    ) async {
        fetchTask?.cancel()
        fetchTask = nil
        fetchToken &+= 1
        let token = fetchToken

        isFetchingModels = true
        modelFetchError = nil

        let timeout = fetchTimeout
        let task = Task { @MainActor [weak self] in
            defer {
                if let self, self.fetchToken == token {
                    self.isFetchingModels = false
                    self.fetchTask = nil
                }
            }

            do {
                let catalog = try await runWithHardTimeout(timeout) {
                    try await runner()
                }
                try Task.checkCancellation()
                guard let self, self.fetchToken == token else { return }

                let sanitized = catalog.sanitized()
                if sanitized.isEmpty {
                    // Never overwrite an existing non-empty catalog with an empty response.
                    if !self.modelCatalog.isEmpty {
                        self.modelFetchError = "CLI 未返回可用模型列表，已保留上次缓存"
                    } else if !silent {
                        self.modelFetchError = "CLI 未返回可用模型列表，可选择「自定义模型 ID…」手动输入"
                    }
                    return
                }

                self.modelCatalog = sanitized
                self.availableModels = sanitized.models.map(\.id)
                onCatalogFetched?(sanitized)
            } catch is CancellationError {
                return
            } catch let urlError as URLError where urlError.code == .cancelled {
                return
            } catch let urlError as URLError where urlError.code == .timedOut {
                guard let self, self.fetchToken == token else { return }
                if !silent {
                    self.modelFetchError = ACPErrorSanitizer.sanitize(
                        ACPError.timeout(operation: "拉取模型列表").localizedDescription
                    )
                }
            } catch {
                guard let self, self.fetchToken == token else { return }
                if !silent {
                    self.modelFetchError = ACPErrorSanitizer.sanitize(error.localizedDescription)
                }
            }
        }

        fetchTask = task
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    /// Cancels only the active model-list fetch without interrupting discovery or handshake checks.
    func cancelModelFetch(clearError: Bool = false) {
        fetchTask?.cancel()
        fetchTask = nil
        fetchToken &+= 1
        isFetchingModels = false
        if clearError {
            modelFetchError = nil
        }
    }

    func testConnection(runner: @escaping ProbeRunner) async {
        testTask?.cancel()
        testTask = nil
        testToken &+= 1
        let token = testToken

        isTestingConnection = true
        testResult = nil

        let timeout = testTimeout
        let task = Task { @MainActor [weak self] in
            defer {
                if let self, self.testToken == token {
                    self.isTestingConnection = false
                    self.testTask = nil
                }
            }

            do {
                let result = try await runWithHardTimeout(timeout) {
                    try await runner()
                }
                try Task.checkCancellation()
                guard let self, self.testToken == token else { return }

                self.testResult = .success(
                    protocolVersion: result.protocolVersion,
                    agentName: result.agentInfo.map { ACPErrorSanitizer.sanitize($0.name, maxLength: 120) },
                    latencyMs: result.latencyMs
                )
            } catch is CancellationError {
                return
            } catch let urlError as URLError where urlError.code == .cancelled {
                return
            } catch let urlError as URLError where urlError.code == .timedOut {
                guard let self, self.testToken == token else { return }
                self.testResult = .failure(message: ACPErrorSanitizer.sanitize(ACPError.timeout(operation: "只读握手").localizedDescription))
            } catch {
                guard let self, self.testToken == token else { return }
                self.testResult = .failure(message: ACPErrorSanitizer.sanitize(error.localizedDescription))
            }
        }

        testTask = task
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    /// Cancels all in-flight discovery, model-fetch, and handshake test tasks and immediately resets loading flags.
    func cancelInFlight() {
        discoveryTask?.cancel()
        discoveryTask = nil
        discoveryToken &+= 1
        isDiscovering = false

        fetchTask?.cancel()
        fetchTask = nil
        fetchToken &+= 1
        isFetchingModels = false

        testTask?.cancel()
        testTask = nil
        testToken &+= 1
        isTestingConnection = false
    }
}
