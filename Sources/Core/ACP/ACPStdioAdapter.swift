import Foundation

/// Tier 1 Native ACP over Stdio NDJSON adapter supporting `agy` (Antigravity), `opencode`, and `gemini`.
/// Enforces:
/// - ACP v2 Preview -> v1 (`-32022`) version negotiation fallback
/// - Strict read-only `.advisory` capabilities (Guardrail A: `writeTextFile = false`)
/// - Guardrail B: `mode = "default"` invariant (blocks switching away from `default`)
/// - Guardrail C: per-session actor serial turn mutex + `stopReason = 16` graceful empty completion
/// - Guardrail D: deterministic process-tree teardown (`session/cancel` -> stdin EOF -> 400ms -> SIGTERM -> SIGKILL)
/// - Unconditional `{ "outcome": "cancelled" }` on `session/request_permission` and rejection of reverse `fs/*` / `terminal/*` RPCs
/// - Verbatim HTTP 429 passthrough without retry loops or multi-account switching
actor ACPStdioAdapter: UnifiedAcpAdapter {
    let id: ACPProviderID
    let tier: ACPAdapterTier = .tier1NativeACP

    private struct RPCResponse: Sendable {
        let resultData: Data?
        let errorCode: Int?
        let errorMessage: String?
    }

    private final class SessionState {
        let stateID: UUID = UUID()
        var sessionId: String
        let config: ACPSessionConfig
        let process: ACPManagedProcess
        var nextRequestId: Int = 1
        var pendingResponses: [String: CheckedContinuation<RPCResponse, Error>] = [:]
        var readerTask: Task<Void, Never>?

        // Guardrail C: serial turn mutex (FIFO queue).
        var isTurnActive: Bool = false
        var turnWaiters: [CheckedContinuation<Void, Error>] = []
        var activeEventContinuation: AsyncThrowingStream<UnifiedAcpEvent, Error>.Continuation?
        var activeTurnReceivedText: Bool = false
        var currentModelId: String?
        var isClosed: Bool = false

        init(sessionId: String, config: ACPSessionConfig, process: ACPManagedProcess) {
            self.sessionId = sessionId
            self.config = config
            self.process = process
        }
    }

    private var sessionsByStateID: [UUID: SessionState] = [:]
    private var stateIDBySessionID: [String: UUID] = [:]

    init(id: ACPProviderID) {
        self.id = id
    }

    // MARK: - Zero-Token Probe & Model Discovery

    func probe(
        agent: ACPAgentDescriptor,
        client: ACPClientIdentity = .moePeekPlus,
        timeout: Duration = .seconds(12)
    ) async throws -> ACPProbeResult {
        let isolatedCWD = try ACPProcessRunner.makeIsolatedReadOnlyCWD()
        let config = ACPSessionConfig(
            agent: agent,
            client: client,
            cwd: isolatedCWD,
            safetyProfile: .advisory,
            handshakeTimeout: timeout
        )
        do {
            try ACPComplianceValidator.assertCompliantSessionConfig(config)
        } catch {
            ACPProcessRunner.removeIsolatedCWD(isolatedCWD)
            throw error
        }

        let start = ContinuousClock.now
        let process: ACPManagedProcess
        do {
            process = try ACPProcessRunner.spawn(
                executablePath: agent.executablePath,
                arguments: agent.args,
                cwd: isolatedCWD,
                ownsCWD: true,
                environment: ACPProcessRunner.buildChildEnvironment(extra: agent.env)
            )
        } catch {
            ACPProcessRunner.removeIsolatedCWD(isolatedCWD)
            throw error
        }

        let tempSessionId = "__probe_\(UUID().uuidString)"
        let state = SessionState(sessionId: tempSessionId, config: config, process: process)
        sessionsByStateID[state.stateID] = state
        stateIDBySessionID[tempSessionId] = state.stateID
        startReaderLoop(for: state)

        do {
            let initResult = try await performInitializeHandshake(state: state, timeout: timeout)
            let latencyMs = max(0, Int((ContinuousClock.now - start) / .milliseconds(1)))
            await closeState(state, sendCancel: false)
            return ACPProbeResult(
                protocolVersion: initResult.protocolVersion,
                agentInfo: initResult.agentInfo,
                authMethods: initResult.authMethods,
                latencyMs: latencyMs
            )
        } catch {
            await closeState(state, sendCancel: false)
            throw error
        }
    }

    /// Zero-token model discovery via `initialize` + `session/new`, followed by immediate Guardrail D cleanup.
    func fetchAvailableModels(
        agent: ACPAgentDescriptor,
        client: ACPClientIdentity = .moePeekPlus,
        timeout: Duration = .seconds(15)
    ) async throws -> [ACPModelInfo] {
        let isolatedCWD = try ACPProcessRunner.makeIsolatedReadOnlyCWD()
        let config = ACPSessionConfig(
            agent: agent,
            client: client,
            cwd: isolatedCWD,
            safetyProfile: .advisory,
            handshakeTimeout: timeout
        )
        let info = try await openSessionInternal(config: config, ownsCWD: true)
        await closeSession(sessionId: info.sessionId)
        return info.availableModels
    }

    // MARK: - Session Lifecycle

    func openSession(config: ACPSessionConfig) async throws -> ACPSessionInfo {
        try await openSessionInternal(config: config, ownsCWD: false)
    }

    func openSessionWithIsolatedCWD(
        agent: ACPAgentDescriptor,
        client: ACPClientIdentity = .moePeekPlus,
        modelID: String? = nil,
        handshakeTimeout: Duration = .seconds(12),
        turnTimeout: Duration = .seconds(900)
    ) async throws -> ACPSessionInfo {
        let isolatedCWD = try ACPProcessRunner.makeIsolatedReadOnlyCWD()
        let config = ACPSessionConfig(
            agent: agent,
            client: client,
            cwd: isolatedCWD,
            safetyProfile: .advisory,
            handshakeTimeout: handshakeTimeout,
            turnTimeout: turnTimeout,
            modelID: modelID
        )
        return try await openSessionInternal(config: config, ownsCWD: true)
    }

    private func openSessionInternal(config: ACPSessionConfig, ownsCWD: Bool) async throws -> ACPSessionInfo {
        do {
            try ACPComplianceValidator.assertCompliantSessionConfig(config)
        } catch {
            if ownsCWD { ACPProcessRunner.removeIsolatedCWD(config.cwd) }
            throw error
        }

        let process: ACPManagedProcess
        do {
            process = try ACPProcessRunner.spawn(
                executablePath: config.agent.executablePath,
                arguments: config.agent.args,
                cwd: config.cwd,
                ownsCWD: ownsCWD,
                environment: ACPProcessRunner.buildChildEnvironment(extra: config.agent.env)
            )
        } catch {
            if ownsCWD { ACPProcessRunner.removeIsolatedCWD(config.cwd) }
            throw error
        }

        let bootstrapId = "__bootstrap_\(UUID().uuidString)"
        let state = SessionState(sessionId: bootstrapId, config: config, process: process)
        sessionsByStateID[state.stateID] = state
        stateIDBySessionID[bootstrapId] = state.stateID
        startReaderLoop(for: state)

        do {
            _ = try await performInitializeHandshake(state: state, timeout: config.handshakeTimeout)

            let newSessionParams: [String: Any] = [
                "cwd": config.cwd.path,
                "mcpServers": [],
            ]
            let response = try await sendRPCRequest(
                state: state,
                method: "session/new",
                params: newSessionParams,
                timeout: config.handshakeTimeout
            )
            if let errCode = response.errorCode {
                throw mapRPCError(code: errCode, message: response.errorMessage ?? "session/new failed")
            }
            guard let resultData = response.resultData,
                  let resultDict = (try? JSONSerialization.jsonObject(with: resultData)) as? [String: Any]
            else {
                throw ACPError.handshakeFailed(message: "Invalid session/new response payload")
            }

            let sessionInfo = parseSessionInfo(resultDict)
            guard !sessionInfo.sessionId.isEmpty else {
                throw ACPError.handshakeFailed(message: "session/new response missing sessionId")
            }

            // Re-index existing SessionState cleanly under the real sessionId without restarting stdout reader.
            stateIDBySessionID.removeValue(forKey: bootstrapId)
            state.sessionId = sessionInfo.sessionId
            state.currentModelId = sessionInfo.currentModelId
            stateIDBySessionID[sessionInfo.sessionId] = state.stateID

            // Apply model selection if requested; NEVER change `mode` away from `"default"` (Guardrail B).
            if let requestedModel = config.modelID, !requestedModel.isEmpty {
                let validatedModel = try ACPModelIDValidator.validate(requestedModel)
                if validatedModel != sessionInfo.currentModelId {
                    try await setConfigOption(
                        sessionId: sessionInfo.sessionId,
                        optionId: "model",
                        value: validatedModel
                    )
                }
            }

            return sessionInfo
        } catch {
            await closeState(state, sendCancel: false)
            throw error
        }
    }

    func setConfigOption(sessionId: String, optionId: String, value: String) async throws {
        // Guardrail B: never allow switching `mode` away from `"default"`.
        if optionId.lowercased() == "mode", value.lowercased() != "default" {
            throw ACPError.complianceViolation(
                reason: "Guardrail B forbids changing session mode to \"\(value)\"; mode must stay \"default\"."
            )
        }
        if optionId.lowercased() == "model" {
            _ = try ACPModelIDValidator.validate(value)
        }
        guard let state = sessionState(for: sessionId) else {
            throw ACPError.sessionNotFound(sessionId: sessionId)
        }
        let params: [String: Any] = [
            "sessionId": sessionId,
            "configId": optionId,
            "value": value,
        ]
        let response = try await sendRPCRequest(
            state: state,
            method: "session/set_config_option",
            params: params,
            timeout: state.config.handshakeTimeout
        )
        if let errCode = response.errorCode {
            throw mapRPCError(code: errCode, message: response.errorMessage ?? "session/set_config_option failed")
        }
        if optionId.lowercased() == "model" {
            state.currentModelId = value
        }
    }

    // MARK: - Prompt Streaming (Guardrail C Serial Turn Mutex)

    nonisolated func prompt(
        sessionId: String,
        prompt: String,
        modelId: String? = nil,
        timeout: Duration = .seconds(900)
    ) -> AsyncThrowingStream<UnifiedAcpEvent, Error> {
        AsyncThrowingStream { continuation in
            let driverTask = Task { [weak self] in
                guard let self else {
                    continuation.finish(throwing: ACPError.cancelled)
                    return
                }
                do {
                    try await withTaskCancellationHandler {
                        try await self.runSerializedTurn(
                            sessionId: sessionId,
                            prompt: prompt,
                            modelId: modelId,
                            timeout: timeout,
                            continuation: continuation
                        )
                    } onCancel: {
                        Task {
                            await self.cancelTurn(sessionId: sessionId)
                        }
                    }
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish(throwing: ACPError.cancelled)
                } catch {
                    continuation.finish(throwing: error)
                }
            }

            continuation.onTermination = { _ in
                driverTask.cancel()
            }
        }
    }

    private func runSerializedTurn(
        sessionId: String,
        prompt: String,
        modelId: String?,
        timeout: Duration,
        continuation: AsyncThrowingStream<UnifiedAcpEvent, Error>.Continuation
    ) async throws {
        guard let state = sessionState(for: sessionId) else {
            throw ACPError.sessionNotFound(sessionId: sessionId)
        }

        // Guardrail C: serialize turns per session to prevent `"A foreground turn is already active"`.
        try await acquireTurnLock(for: state)
        defer { releaseTurnLock(for: state) }

        try Task.checkCancellation()
        guard !state.isClosed else {
            throw ACPError.sessionNotFound(sessionId: sessionId)
        }

        if let requestedModel = modelId, !requestedModel.isEmpty {
            let validatedModel = try ACPModelIDValidator.validate(requestedModel)
            if validatedModel != state.currentModelId {
                try await setConfigOption(sessionId: sessionId, optionId: "model", value: validatedModel)
            }
        }

        state.activeEventContinuation = continuation
        state.activeTurnReceivedText = false
        defer {
            state.activeEventContinuation = nil
        }

        let params: [String: Any] = [
            "sessionId": sessionId,
            "prompt": [
                [
                    "type": "text",
                    "text": prompt,
                ],
            ],
        ]

        let response: RPCResponse
        do {
            response = try await sendRPCRequest(
                state: state,
                method: "session/prompt",
                params: params,
                timeout: timeout
            )
        } catch {
            if case ACPError.timeout = error {
                await cancelTurn(sessionId: sessionId)
            } else if error is CancellationError || Task.isCancelled {
                await cancelTurn(sessionId: sessionId)
            }
            throw error
        }

        try Task.checkCancellation()

        if let errCode = response.errorCode {
            throw mapRPCError(code: errCode, message: response.errorMessage ?? "session/prompt failed")
        }

        var stopReason = "end_turn"
        if let resultData = response.resultData,
           let resultDict = (try? JSONSerialization.jsonObject(with: resultData)) as? [String: Any]
        {
            if let strReason = resultDict["stopReason"] as? String {
                stopReason = strReason
            } else if let numReason = resultDict["stopReason"] as? NSNumber {
                stopReason = numReason.stringValue
            }
        }

        // Guardrail C: gracefully surface empty completion (`stopReason == 16`) with actionable retry error.
        if stopReason == "16", !state.activeTurnReceivedText {
            throw ACPError.emptyCompletion(stopReason: stopReason)
        }

        continuation.yield(.done(stopReason: stopReason))
    }

    func cancelTurn(sessionId: String) async {
        guard let state = sessionState(for: sessionId), !state.isClosed else { return }
        if let line = encodeJSONLine([
            "jsonrpc": "2.0",
            "method": "session/cancel",
            "params": ["sessionId": sessionId],
        ]) {
            _ = state.process.writeLine(line)
        }
    }

    func closeSession(sessionId: String) async {
        guard let state = sessionState(for: sessionId) else { return }
        await closeState(state, sendCancel: state.isTurnActive)
    }

    private func closeState(_ state: SessionState, sendCancel: Bool) async {
        state.isClosed = true
        sessionsByStateID.removeValue(forKey: state.stateID)
        stateIDBySessionID.removeValue(forKey: state.sessionId)

        let cancelLine: String? = sendCancel ? encodeJSONLine([
            "jsonrpc": "2.0",
            "method": "session/cancel",
            "params": ["sessionId": state.sessionId],
        ]) : nil

        let pending = state.pendingResponses
        state.pendingResponses.removeAll()
        for (_, cont) in pending {
            cont.resume(throwing: ACPError.cancelled)
        }

        let waiters = state.turnWaiters
        state.turnWaiters.removeAll()
        state.isTurnActive = false
        for waiter in waiters {
            waiter.resume(throwing: ACPError.cancelled)
        }

        state.activeEventContinuation?.finish()
        state.activeEventContinuation = nil

        await state.process.terminateGracefully(cancelLine: cancelLine)
        state.readerTask?.cancel()
        state.readerTask = nil
    }

    // MARK: - Handshake (`protocolVersion: 2 -> -32022 -> 1`)

    private struct InitializeOutput: Sendable {
        let protocolVersion: Int
        let agentInfo: ACPAgentInfo?
        let authMethods: [ACPAuthMethod]
    }

    private func performInitializeHandshake(
        state: SessionState,
        timeout: Duration
    ) async throws -> InitializeOutput {
        let caps = capabilitiesForProfile(state.config.safetyProfile, providerID: state.config.agent.id)

        func sendInit(version: Int) async throws -> RPCResponse {
            let params: [String: Any] = [
                "protocolVersion": version,
                "clientCapabilities": caps.wireDictionary,
                "clientInfo": state.config.client.wireDictionary,
            ]
            return try await sendRPCRequest(
                state: state,
                method: "initialize",
                params: params,
                timeout: timeout
            )
        }

        var response = try await sendInit(version: 2)
        if response.errorCode == -32022 {
            // ACP v2 Preview fallback to ACP v1.
            response = try await sendInit(version: 1)
        }

        if let errCode = response.errorCode {
            let safeMessage = ACPErrorSanitizer.sanitize(response.errorMessage ?? "unknown")
            if ACPError.isAuthenticationRequired(rpcCode: errCode, message: safeMessage) {
                throw ACPError.authenticationRequired(provider: id, message: safeMessage)
            }
            throw ACPError.handshakeFailed(
                message: "initialize error \(errCode): \(safeMessage)"
            )
        }

        guard let resultData = response.resultData,
              let dict = (try? JSONSerialization.jsonObject(with: resultData)) as? [String: Any]
        else {
            throw ACPError.handshakeFailed(message: "Missing initialize result")
        }

        let negotiatedVersion = (dict["protocolVersion"] as? NSNumber)?.intValue ?? 1
        var agentInfo: ACPAgentInfo?
        if let info = dict["agentInfo"] as? [String: Any],
           let name = info["name"] as? String
        {
            agentInfo = ACPAgentInfo(
                name: name,
                title: info["title"] as? String,
                version: info["version"] as? String
            )
        }

        // Runtime minimum-version enforcement on initialize handshake (fail closed).
        if let minVersion = state.config.agent.minVersion {
            let reportedRaw = agentInfo?.version?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard let parsedReported = ACPSemanticVersion.parse(from: reportedRaw) else {
                throw ACPError.versionBelowMinimum(
                    provider: state.config.agent.id,
                    detected: reportedRaw.isEmpty ? "unknown" : ACPErrorSanitizer.sanitize(reportedRaw, maxLength: 64),
                    required: minVersion.description
                )
            }
            if parsedReported < minVersion {
                throw ACPError.versionBelowMinimum(
                    provider: state.config.agent.id,
                    detected: parsedReported.description,
                    required: minVersion.description
                )
            }
        }

        var authMethods: [ACPAuthMethod] = []
        if let methods = dict["authMethods"] as? [[String: Any]] {
            for item in methods {
                if let id = item["id"] as? String, let name = item["name"] as? String {
                    authMethods.append(ACPAuthMethod(
                        id: id,
                        name: name,
                        description: item["description"] as? String
                    ))
                }
            }
        }

        return InitializeOutput(
            protocolVersion: negotiatedVersion,
            agentInfo: agentInfo,
            authMethods: authMethods
        )
    }

    // MARK: - JSON-RPC Framing & Dispatch

    private func startReaderLoop(for state: SessionState) {
        let stateID = state.stateID
        let lines = state.process.stdoutLines
        state.readerTask = Task { [weak self] in
            do {
                for try await lineData in lines {
                    guard let self else { break }
                    await self.handleIncomingLine(stateID: stateID, lineData: lineData)
                }
                await self?.handleStreamEnded(stateID: stateID, error: nil)
            } catch {
                await self?.handleStreamEnded(stateID: stateID, error: error)
            }
        }
    }

    private func handleIncomingLine(stateID: UUID, lineData: Data) {
        guard let state = sessionsByStateID[stateID], !state.isClosed else { return }
        guard let json = (try? JSONSerialization.jsonObject(with: lineData)) as? [String: Any] else {
            return
        }

        let method = json["method"] as? String
        let rawID = json["id"]

        // Case 1: Agent-to-Client JSON-RPC Request (has both `method` and `id`).
        if let method, let rawID {
            handleAgentReverseRequest(state: state, method: method, rawID: rawID, params: json["params"] as? [String: Any])
            return
        }

        // Case 2: JSON-RPC Response to our pending request (has `id`, no `method`).
        if let rawID, method == nil {
            let key = rpcIDKey(rawID)
            guard let continuation = state.pendingResponses.removeValue(forKey: key) else { return }

            if let errorObj = json["error"] as? [String: Any] {
                let code = (errorObj["code"] as? NSNumber)?.intValue ?? -1
                let msg = (errorObj["message"] as? String) ?? "JSON-RPC error"
                continuation.resume(returning: RPCResponse(resultData: nil, errorCode: code, errorMessage: msg))
            } else {
                let resultData: Data?
                if let resultObj = json["result"], JSONSerialization.isValidJSONObject(resultObj) {
                    resultData = try? JSONSerialization.data(withJSONObject: resultObj)
                } else {
                    resultData = nil
                }
                continuation.resume(returning: RPCResponse(resultData: resultData, errorCode: nil, errorMessage: nil))
            }
            return
        }

        // Case 3: Agent Notification (e.g., `session/update`).
        if method == "session/update", let params = json["params"] as? [String: Any] {
            let events = ACPEventNormalizer.normalizeSessionUpdate(params)
            for event in events {
                if case .textDelta = event {
                    state.activeTurnReceivedText = true
                }
                state.activeEventContinuation?.yield(event)
            }
        }
    }

    private func handleAgentReverseRequest(
        state: SessionState,
        method: String,
        rawID: Any,
        params: [String: Any]?
    ) {
        if method == "session/request_permission" {
            // Phase 3 `.advisory` profile: unconditionally cancel every permission request immediately.
            let responsePayload: [String: Any] = [
                "jsonrpc": "2.0",
                "id": rawID,
                "result": ACPPermissionDecision.cancelled.wireDictionary,
            ]
            if let line = encodeJSONLine(responsePayload) {
                _ = state.process.writeLine(line)
            }

            let reqId = rpcIDKey(rawID)
            let toolTitle = (params?["toolCall"] as? [String: Any])?["title"] as? String
                ?? (params?["title"] as? String)
                ?? "permission_request"
            let req = ACPPermissionRequest(
                requestId: reqId,
                sessionId: (params?["sessionId"] as? String) ?? state.sessionId,
                toolTitle: ACPErrorSanitizer.sanitize(toolTitle, maxLength: 160),
                kind: params?["kind"] as? String,
                options: ACPEventNormalizer.parsePermissionOptions(params?["options"])
            )
            state.activeEventContinuation?.yield(.permissionRequested(req))
            state.activeEventContinuation?.yield(.permissionResolved(requestId: reqId, decision: .cancelled))
            return
        }

        // Reject all reverse `fs/*`, `terminal/*`, or other unadvertised RPCs.
        let message = (method.hasPrefix("fs/") || method.hasPrefix("terminal/"))
            ? "Capability disabled in read-only advisory mode"
            : "Method not supported"
        let errorPayload: [String: Any] = [
            "jsonrpc": "2.0",
            "id": rawID,
            "error": [
                "code": -32601,
                "message": message,
            ],
        ]
        if let line = encodeJSONLine(errorPayload) {
            _ = state.process.writeLine(line)
        }
    }

    private func handleStreamEnded(stateID: UUID, error: Error?) async {
        guard let state = sessionsByStateID[stateID] else { return }
        let exitStatus = await state.process.waitForExit(timeout: .milliseconds(300))
        let stderrText = ACPErrorSanitizer.sanitize(state.process.capturedStderr)

        let terminalError: Error
        if let acpErr = error as? ACPError {
            terminalError = acpErr
        } else if Self.isRateLimitText(stderrText) {
            terminalError = ACPError.rateLimited(statusCode: 429, message: stderrText)
        } else if ACPError.isAuthenticationRequiredText(stderrText) {
            terminalError = ACPError.authenticationRequired(provider: id, message: stderrText)
        } else if let exitStatus {
            terminalError = ACPError.processExited(code: exitStatus.code, stderr: stderrText)
        } else {
            terminalError = ACPError.processExited(code: -1, stderr: stderrText)
        }

        let pending = state.pendingResponses
        state.pendingResponses.removeAll()
        for (_, cont) in pending {
            cont.resume(throwing: terminalError)
        }
    }

    private func sendRPCRequest(
        state: SessionState,
        method: String,
        params: [String: Any],
        timeout: Duration
    ) async throws -> RPCResponse {
        let reqID = state.nextRequestId
        state.nextRequestId += 1
        let idKey = String(reqID)

        guard let line = encodeJSONLine([
            "jsonrpc": "2.0",
            "id": reqID,
            "method": method,
            "params": params,
        ]) else {
            throw ACPError.handshakeFailed(message: "Failed to encode JSON-RPC request for \(method)")
        }

        let stateID = state.stateID
        let timeoutTask = Task { [weak self] in
            try? await Task.sleep(for: timeout)
            guard !Task.isCancelled else { return }
            await self?.failPendingRequest(stateID: stateID, idKey: idKey, error: ACPError.timeout(operation: method))
        }
        defer { timeoutTask.cancel() }

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard !state.isClosed else {
                    continuation.resume(throwing: ACPError.cancelled)
                    return
                }
                state.pendingResponses[idKey] = continuation
                if !state.process.writeLine(line) {
                    state.pendingResponses.removeValue(forKey: idKey)
                    continuation.resume(throwing: ACPError.processExited(
                        code: state.process.currentExitStatus?.code ?? -1,
                        stderr: ACPErrorSanitizer.sanitize(state.process.capturedStderr)
                    ))
                }
            }
        } onCancel: {
            Task { [weak self] in
                await self?.failPendingRequest(stateID: stateID, idKey: idKey, error: ACPError.cancelled)
            }
        }
    }

    private func failPendingRequest(stateID: UUID, idKey: String, error: Error) {
        guard let state = sessionsByStateID[stateID] else { return }
        if let cont = state.pendingResponses.removeValue(forKey: idKey) {
            cont.resume(throwing: error)
        }
    }

    // MARK: - Turn Mutex Helpers

    private func acquireTurnLock(for state: SessionState) async throws {
        if !state.isTurnActive {
            state.isTurnActive = true
            return
        }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            if state.isClosed {
                continuation.resume(throwing: ACPError.cancelled)
            } else {
                state.turnWaiters.append(continuation)
            }
        }
    }

    private func releaseTurnLock(for state: SessionState) {
        if !state.turnWaiters.isEmpty, !state.isClosed {
            let next = state.turnWaiters.removeFirst()
            next.resume(returning: ())
        } else {
            state.isTurnActive = false
        }
    }

    // MARK: - Parsing & Error Mapping

    private func sessionState(for sessionId: String) -> SessionState? {
        guard let stateID = stateIDBySessionID[sessionId] else { return nil }
        return sessionsByStateID[stateID]
    }

    private func parseSessionInfo(_ dict: [String: Any]) -> ACPSessionInfo {
        let sessionId = (dict["sessionId"] as? String) ?? ""

        var currentModelId: String?
        var models: [ACPModelInfo] = []
        var seenModelIDs = Set<String>()

        if let modelsDict = dict["models"] as? [String: Any] {
            currentModelId = modelsDict["currentModelId"] as? String
            if let available = modelsDict["availableModels"] as? [[String: Any]] {
                for item in available {
                    guard let id = (item["modelId"] as? String) ?? (item["id"] as? String),
                          !id.isEmpty,
                          seenModelIDs.insert(id).inserted
                    else { continue }
                    let name = (item["name"] as? String) ?? id
                    models.append(ACPModelInfo(id: id, name: name))
                }
            }
        }

        var currentModeId: String?
        if let modesDict = dict["modes"] as? [String: Any] {
            currentModeId = modesDict["currentModeId"] as? String
        }

        var configOptions: [ACPConfigOption] = []
        if let rawOptions = dict["configOptions"] as? [[String: Any]] {
            for item in rawOptions {
                guard let optID = item["id"] as? String else { continue }
                let optName = (item["name"] as? String) ?? optID
                let category = item["category"] as? String
                let currentValue = item["currentValue"] as? String

                var choices: [ACPModelInfo] = []
                if let rawChoices = item["options"] as? [[String: Any]] {
                    for choice in rawChoices {
                        guard let value = (choice["value"] as? String) ?? (choice["id"] as? String),
                              !value.isEmpty
                        else { continue }
                        let label = (choice["name"] as? String) ?? (choice["label"] as? String) ?? value
                        choices.append(ACPModelInfo(id: value, name: label))
                    }
                }

                configOptions.append(ACPConfigOption(
                    id: optID,
                    name: optName,
                    category: category,
                    currentValue: currentValue,
                    options: choices
                ))

                if optID == "model" || category == "model" {
                    if currentModelId == nil {
                        currentModelId = currentValue
                    }
                    for choice in choices where seenModelIDs.insert(choice.id).inserted {
                        models.append(choice)
                    }
                }
            }
        }

        let sanitizedCatalog = ACPModelCatalogCache(
            models: models,
            currentModelId: currentModelId,
            updatedAt: nil
        ).sanitized()

        return ACPSessionInfo(
            sessionId: sessionId,
            currentModelId: sanitizedCatalog.currentModelId,
            availableModels: sanitizedCatalog.models,
            currentModeId: currentModeId,
            configOptions: configOptions
        )
    }

    static func mapRPCError(provider: ACPProviderID, code: Int, message: String) -> ACPError {
        let sanitized = ACPErrorSanitizer.sanitize(message)
        if code == 429 || isRateLimitText(sanitized) {
            return .rateLimited(statusCode: 429, message: sanitized)
        }
        if ACPError.isAuthenticationRequired(rpcCode: code, message: sanitized) {
            return .authenticationRequired(provider: provider, message: sanitized)
        }
        return .protocolError(code: code, message: sanitized)
    }

    private func mapRPCError(code: Int, message: String) -> ACPError {
        Self.mapRPCError(provider: id, code: code, message: message)
    }

    private static func isRateLimitText(_ text: String) -> Bool {
        let lower = text.lowercased()
        return lower.contains("429")
            || lower.contains("resource_exhausted")
            || lower.contains("rate limit")
            || lower.contains("too many requests")
    }

    private func rpcIDKey(_ rawID: Any) -> String {
        if let num = rawID as? NSNumber {
            return num.stringValue
        }
        if let str = rawID as? String {
            return str
        }
        return String(describing: rawID)
    }

    private func encodeJSONLine(_ object: [String: Any]) -> String? {
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
              let str = String(data: data, encoding: .utf8)
        else {
            return nil
        }
        return str
    }
}
