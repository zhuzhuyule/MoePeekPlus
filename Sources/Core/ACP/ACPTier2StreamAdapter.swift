import Foundation
import os

/// Tier 2 Lightweight Native CLI Stream Adapter for `claude` (`stream-json`) and `codex` (`exec --json`).
/// - Strictly enforces read-only Track B compliance flags (`ACPComplianceValidator`)
/// - Passes prompts via `stdin` (never via CLI args, preventing sensitive text leakage in `ps`)
/// - Runs inside an isolated empty read-only temp `cwd` (`0o500`)
/// - Enforces bounded NDJSON line size (256 KiB), bounded stderr (16 KiB), hard timeout, and Guardrail D teardown
actor ACPTier2StreamAdapter: UnifiedAcpAdapter {
    let id: ACPProviderID
    let tier: ACPAdapterTier = .tier2CLIStream

    private final class SessionRecord {
        let sessionId: String
        let config: ACPSessionConfig
        let ownsCWD: Bool
        var selectedModelId: String?
        var activeProcess: ACPManagedProcess?
        var isClosed: Bool = false

        init(sessionId: String, config: ACPSessionConfig, ownsCWD: Bool) {
            self.sessionId = sessionId
            self.config = config
            self.ownsCWD = ownsCWD
            self.selectedModelId = config.modelID
        }
    }

    private var sessions: [String: SessionRecord] = [:]

    init(id: ACPProviderID) {
        self.id = id
    }

    // MARK: - Zero-Token Probe (Binary + Compliance + Version Only)

    func probe(
        agent: ACPAgentDescriptor,
        client: ACPClientIdentity = .moePeekPlus,
        timeout: Duration = .seconds(8)
    ) async throws -> ACPProbeResult {
        let start = ContinuousClock.now
        let isolatedCWD = try ACPProcessRunner.makeIsolatedReadOnlyCWD()
        defer { ACPProcessRunner.removeIsolatedCWD(isolatedCWD) }

        let config = ACPSessionConfig(
            agent: agent,
            client: client,
            cwd: isolatedCWD,
            safetyProfile: .advisory,
            handshakeTimeout: timeout
        )
        try ACPComplianceValidator.assertCompliantSessionConfig(config)

        guard FileManager.default.isExecutableFile(atPath: agent.executablePath) else {
            throw ACPError.binaryNotFound(provider: agent.id)
        }

        let versionOutput = await ACPProcessRunner.runQuickOutput(
            executablePath: agent.executablePath,
            arguments: ["--version"],
            timeout: timeout
        )
        let parsed = versionOutput.flatMap { ACPSemanticVersion.parse(from: $0) }
        let latencyMs = max(0, Int((ContinuousClock.now - start) / .milliseconds(1)))

        return ACPProbeResult(
            protocolVersion: 0,
            agentInfo: ACPAgentInfo(
                name: agent.displayName,
                title: agent.displayName,
                version: parsed?.description ?? versionOutput.map { ACPErrorSanitizer.sanitize($0, maxLength: 64) }
            ),
            authMethods: [],
            latencyMs: latencyMs
        )
    }

    // MARK: - Session Lifecycle

    func openSession(config: ACPSessionConfig) async throws -> ACPSessionInfo {
        try await openSessionInternal(config: config, ownsCWD: false)
    }

    func openSessionWithIsolatedCWD(
        agent: ACPAgentDescriptor,
        client: ACPClientIdentity = .moePeekPlus,
        modelID: String? = nil,
        timeout: Duration = .seconds(900)
    ) async throws -> ACPSessionInfo {
        let isolatedCWD = try ACPProcessRunner.makeIsolatedReadOnlyCWD()
        let config = ACPSessionConfig(
            agent: agent,
            client: client,
            cwd: isolatedCWD,
            safetyProfile: .advisory,
            turnTimeout: timeout,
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

        let sessionId = "tier2_\(config.agent.id.rawValue)_\(UUID().uuidString)"
        let record = SessionRecord(sessionId: sessionId, config: config, ownsCWD: ownsCWD)
        sessions[sessionId] = record

        return ACPSessionInfo(
            sessionId: sessionId,
            currentModelId: config.modelID,
            availableModels: [],
            currentModeId: "default",
            configOptions: []
        )
    }

    func setConfigOption(sessionId: String, optionId: String, value: String) async throws {
        if optionId.lowercased() == "mode", value.lowercased() != "default" {
            throw ACPError.complianceViolation(
                reason: "Read-only advisory mode forbids switching mode to \"\(value)\"."
            )
        }
        if optionId.lowercased() == "model" {
            _ = try ACPModelIDValidator.validate(value)
        }
        guard let record = sessions[sessionId], !record.isClosed else {
            throw ACPError.sessionNotFound(sessionId: sessionId)
        }
        if optionId.lowercased() == "model" {
            record.selectedModelId = value
        }
    }

    // MARK: - Streaming Prompt Execution via Stdin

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
                        try await self.executeTurn(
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

    private func executeTurn(
        sessionId: String,
        prompt: String,
        modelId: String?,
        timeout: Duration,
        continuation: AsyncThrowingStream<UnifiedAcpEvent, Error>.Continuation
    ) async throws {
        guard let record = sessions[sessionId], !record.isClosed else {
            throw ACPError.sessionNotFound(sessionId: sessionId)
        }

        // Cancel any previously running turn on this session cleanly.
        if let existing = record.activeProcess {
            await existing.terminateGracefully()
            record.activeProcess = nil
        }

        let rawEffectiveModel: String?
        if let modelId, !modelId.isEmpty {
            rawEffectiveModel = modelId
        } else if let selected = record.selectedModelId, !selected.isEmpty {
            rawEffectiveModel = selected
        } else {
            rawEffectiveModel = nil
        }

        let effectiveModel: String?
        if let rawEffectiveModel {
            effectiveModel = try ACPModelIDValidator.validate(rawEffectiveModel)
        } else {
            effectiveModel = nil
        }

        let args = Self.resolvedArguments(baseArgs: record.config.agent.args, provider: record.config.agent.id, modelID: effectiveModel)
        let validatedAgent = ACPAgentDescriptor(
            id: record.config.agent.id,
            displayName: record.config.agent.displayName,
            tier: record.config.agent.tier,
            executablePath: record.config.agent.executablePath,
            args: args,
            env: record.config.agent.env,
            nativeACP: false,
            minVersion: record.config.agent.minVersion,
            detectedVersion: record.config.agent.detectedVersion
        )
        let validatedConfig = ACPSessionConfig(
            agent: validatedAgent,
            client: record.config.client,
            cwd: record.config.cwd,
            safetyProfile: record.config.safetyProfile,
            handshakeTimeout: record.config.handshakeTimeout,
            turnTimeout: timeout,
            modelID: effectiveModel
        )
        try ACPComplianceValidator.assertCompliantSessionConfig(validatedConfig)

        let process = try ACPProcessRunner.spawn(
            executablePath: validatedAgent.executablePath,
            arguments: validatedAgent.args,
            cwd: record.config.cwd,
            ownsCWD: false,
            environment: ACPProcessRunner.buildChildEnvironment(extra: validatedAgent.env)
        )
        record.activeProcess = process

        // Pipe prompt via stdin and close stdin immediately (never expose prompt text in argv).
        if let promptData = prompt.data(using: .utf8) {
            _ = process.writeData(promptData)
        }
        process.closeStdin()

        let didTimeout = OSAllocatedUnfairLock(initialState: false)
        let timeoutTask = Task {
            try? await Task.sleep(for: timeout)
            guard !Task.isCancelled else { return }
            didTimeout.withLock { $0 = true }
            await process.terminateGracefully()
        }
        defer {
            timeoutTask.cancel()
        }

        var hasEmittedTextDelta = false
        var sawDoneEvent = false
        let provider = record.config.agent.id

        do {
            for try await lineData in process.stdoutLines {
                try Task.checkCancellation()
                let events: [UnifiedAcpEvent]
                switch provider {
                case .claude:
                    events = ACPEventNormalizer.normalizeClaudeStreamLine(
                        lineData,
                        hasEmittedTextDelta: hasEmittedTextDelta
                    )
                case .codex:
                    events = ACPEventNormalizer.normalizeCodexExecLine(
                        lineData,
                        hasEmittedTextDelta: hasEmittedTextDelta
                    )
                default:
                    events = []
                }

                for event in events {
                    switch event {
                    case .textDelta:
                        hasEmittedTextDelta = true
                        continuation.yield(event)
                    case .done:
                        sawDoneEvent = true
                        continuation.yield(event)
                    case let .error(code, message, _):
                        let clean = ACPErrorSanitizer.sanitize(message)
                        if isRateLimitText(clean) {
                            await process.terminateGracefully()
                            record.activeProcess = nil
                            throw ACPError.rateLimited(statusCode: 429, message: clean)
                        }
                        if ACPError.isAuthenticationRequired(codeString: code, message: clean) {
                            await process.terminateGracefully()
                            record.activeProcess = nil
                            throw ACPError.authenticationRequired(provider: id, message: clean)
                        }
                        continuation.yield(event)
                    default:
                        continuation.yield(event)
                    }
                }
            }
        } catch {
            await process.terminateGracefully()
            record.activeProcess = nil
            if didTimeout.withLock({ $0 }) {
                throw ACPError.timeout(operation: "session/prompt")
            }
            throw error
        }

        let exitStatus = await process.waitForExit(timeout: .seconds(2))
        await process.terminateGracefully()
        record.activeProcess = nil

        if didTimeout.withLock({ $0 }) {
            throw ACPError.timeout(operation: "session/prompt")
        }

        if Task.isCancelled {
            throw ACPError.cancelled
        }

        let sanitizedStderr = ACPErrorSanitizer.sanitize(process.capturedStderr)
        if let exitStatus, exitStatus.code != 0 {
            if isRateLimitText(sanitizedStderr) {
                throw ACPError.rateLimited(statusCode: 429, message: sanitizedStderr)
            }
            if ACPError.isAuthenticationRequiredText(sanitizedStderr) {
                throw ACPError.authenticationRequired(provider: id, message: sanitizedStderr)
            }
            throw ACPError.processExited(code: exitStatus.code, stderr: sanitizedStderr)
        }

        if !sawDoneEvent {
            continuation.yield(.done(stopReason: "end_turn"))
        }
    }

    func cancelTurn(sessionId: String) async {
        guard let record = sessions[sessionId] else { return }
        if let proc = record.activeProcess {
            await proc.terminateGracefully()
            record.activeProcess = nil
        }
    }

    func closeSession(sessionId: String) async {
        guard let record = sessions.removeValue(forKey: sessionId) else { return }
        record.isClosed = true
        if let proc = record.activeProcess {
            await proc.terminateGracefully()
            record.activeProcess = nil
        }
        if record.ownsCWD {
            ACPProcessRunner.removeIsolatedCWD(record.config.cwd)
        }
    }

    // MARK: - Helpers

    static func resolvedArguments(
        baseArgs: [String],
        provider: ACPProviderID,
        modelID: String?
    ) -> [String] {
        guard let modelID, !modelID.isEmpty, ACPModelIDValidator.isValid(modelID) else { return baseArgs }

        // Strip any pre-existing model flags (`--model <v>`, `--model=<v>`, `-m <v>`, `-m=<v>`)
        // so per-turn model switches override cleanly without duplicating or keeping stale values.
        var args: [String] = []
        args.reserveCapacity(baseArgs.count + 2)
        var i = 0
        while i < baseArgs.count {
            let token = baseArgs[i]
            if token == "--model" || (provider == .codex && token == "-m") {
                i += 2
                continue
            }
            if token.hasPrefix("--model=") || (provider == .codex && token.hasPrefix("-m=")) {
                i += 1
                continue
            }
            args.append(token)
            i += 1
        }

        switch provider {
        case .claude:
            args.append(contentsOf: ["--model", modelID])
        case .codex:
            if args.last == "-" {
                args.insert(contentsOf: ["-m", modelID], at: args.count - 1)
            } else {
                args.append(contentsOf: ["-m", modelID])
            }
        default:
            break
        }
        return args
    }

    private func isRateLimitText(_ text: String) -> Bool {
        let lower = text.lowercased()
        return lower.contains("429")
            || lower.contains("resource_exhausted")
            || lower.contains("rate limit")
            || lower.contains("too many requests")
    }
}
