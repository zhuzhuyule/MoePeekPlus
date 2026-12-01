import AppKit
import Darwin
import Defaults
import Foundation
import SwiftUI
import XCTest
@testable import MoePeekPlus

final class ACPIntegrationTests: XCTestCase {
    private var tempScriptURLs: [URL] = []

    override func tearDown() {
        for url in tempScriptURLs {
            _ = try? FileManager.default.removeItem(at: url)
        }
        tempScriptURLs.removeAll()
        super.tearDown()
    }

    // MARK: - Helpers

    private func makeExecutablePythonScript(name: String, body: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("moepeekplus-acp-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let scriptURL = dir.appendingPathComponent(name)
        let content = "#!/usr/bin/env python3\n" + body
        try content.write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)
        tempScriptURLs.append(dir)
        return scriptURL
    }

    // MARK: - 1. Initialize Version Negotiation (`2 -> -32022 -> 1`)

    func testInitializeProtocolVersion2FallsBackTo1OnMinus32022() async throws {
        let logFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("acp_init_log_\(UUID().uuidString).jsonl")
        tempScriptURLs.append(logFile)

        let script = try makeExecutablePythonScript(name: "mock_acp_v1.py", body: """
        import json, sys

        log_path = \(String(reflecting: logFile.path))
        for raw in sys.stdin:
            line = raw.strip()
            if not line:
                continue
            msg = json.loads(line)
            with open(log_path, "a", encoding="utf-8") as f:
                f.write(json.dumps(msg) + "\\n")
            if msg.get("method") == "initialize":
                pv = msg.get("params", {}).get("protocolVersion")
                if pv == 2:
                    resp = {
                        "jsonrpc": "2.0",
                        "id": msg["id"],
                        "error": {"code": -32022, "message": "Unsupported protocol version 2"}
                    }
                else:
                    resp = {
                        "jsonrpc": "2.0",
                        "id": msg["id"],
                        "result": {
                            "protocolVersion": 1,
                            "agentInfo": {"name": "Mock Antigravity ACP", "version": "1.5.20"},
                            "authMethods": [{"id": "oauth-personal", "name": "Google"}]
                        }
                    }
                sys.stdout.write(json.dumps(resp) + "\\n")
                sys.stdout.flush()
        """)

        let adapter = ACPStdioAdapter(id: .antigravity)
        let descriptor = ACPAgentDescriptor(
            id: .antigravity,
            executablePath: script.path,
            args: ACPProviderID.antigravity.canonicalArgs(),
            detectedVersion: ACPSemanticVersion(major: 1, minor: 5, patch: 20)
        )
        let probeResult = try await adapter.probe(agent: descriptor, client: .moePeekPlus, timeout: .seconds(5))

        XCTAssertEqual(probeResult.protocolVersion, 1)
        XCTAssertEqual(probeResult.agentInfo?.name, "Mock Antigravity ACP")
        XCTAssertEqual(probeResult.agentInfo?.version, "1.5.20")
        XCTAssertEqual(probeResult.authMethods.first?.id, "oauth-personal")

        let loggedLines = try String(contentsOf: logFile, encoding: .utf8)
            .split(separator: "\n")
            .compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
        XCTAssertEqual(loggedLines.count, 2)
        XCTAssertEqual((loggedLines[0]["params"] as? [String: Any])?["protocolVersion"] as? Int, 2)
        XCTAssertEqual((loggedLines[1]["params"] as? [String: Any])?["protocolVersion"] as? Int, 1)

        // Verify honest clientInfo and strict advisory capabilities on the wire.
        let initParams = loggedLines[1]["params"] as? [String: Any]
        let clientInfo = initParams?["clientInfo"] as? [String: Any]
        XCTAssertEqual(clientInfo?["name"] as? String, "MoePeekPlus")
        let caps = initParams?["clientCapabilities"] as? [String: Any]
        let fs = caps?["fs"] as? [String: Any]
        XCTAssertEqual(fs?["readTextFile"] as? Bool, false)
        XCTAssertEqual(fs?["writeTextFile"] as? Bool, false)
        XCTAssertEqual(caps?["terminal"] as? Bool, false)
    }

    // MARK: - 2. All 19 `session/update` Variants + Unknown Tolerance + Tier 2 Normalization

    func testNormalizeAll19SessionUpdateVariantsAndUnknownVariant() {
        let cases: [(String, [String: Any], (UnifiedAcpEvent) -> Bool)] = [
            ("user_message_chunk", ["sessionUpdate": "user_message_chunk", "content": ["text": "hello"]], {
                if case .status = $0 { return true }; return false
            }),
            ("agent_message_chunk", ["sessionUpdate": "agent_message_chunk", "content": ["text": "你好"]], {
                $0 == .textDelta(text: "你好")
            }),
            ("agent_thought_chunk", ["sessionUpdate": "agent_thought_chunk", "content": ["text": "thinking"]], {
                $0 == .thoughtDelta(text: "thinking")
            }),
            ("tool_call", ["sessionUpdate": "tool_call", "toolCallId": "tc1", "title": "Read", "status": "pending"], {
                $0 == .toolCall(toolCallId: "tc1", title: "Read", status: "pending")
            }),
            ("tool_call_update", ["sessionUpdate": "tool_call_update", "toolCallId": "tc1", "title": "Read", "status": "completed"], {
                $0 == .toolCall(toolCallId: "tc1", title: "Read", status: "completed")
            }),
            ("plan", ["sessionUpdate": "plan", "entries": [["title": "step 1"]]], {
                if case .status(let msg) = $0 { return msg.contains("plan") }; return false
            }),
            ("available_commands_update", ["sessionUpdate": "available_commands_update", "availableCommands": [["name": "help"]]], {
                if case .status(let msg) = $0 { return msg.contains("available_commands_update") }; return false
            }),
            ("current_mode_update", ["sessionUpdate": "current_mode_update", "currentModeId": "default"], {
                $0 == .status(message: "mode:default")
            }),
            ("config_option_update", ["sessionUpdate": "config_option_update", "configId": "model", "currentValue": "gemini-4"], {
                $0 == .status(message: "config:model=gemini-4")
            }),
            ("session_info_update", ["sessionUpdate": "session_info_update", "title": "Translate"], {
                $0 == .status(message: "Translate")
            }),
            ("usage_update", ["sessionUpdate": "usage_update", "inputTokens": 12, "outputTokens": 34], {
                $0 == .usage(inputTokens: 12, outputTokens: 34, totalTokens: 46)
            }),
            ("turn_started", ["sessionUpdate": "turn_started"], {
                $0 == .status(message: "turn_started")
            }),
            ("turn_completed", ["sessionUpdate": "turn_completed", "stopReason": "end_turn"], {
                $0 == .done(stopReason: "end_turn")
            }),
            ("elicitation_request", ["sessionUpdate": "elicitation_request", "requestId": "q1", "title": "Confirm?", "options": [["optionId": "yes", "name": "Yes"]]], {
                if case .permissionRequested(let req) = $0 { return req.requestId == "q1" && req.options.count == 1 }; return false
            }),
            ("child_session_update", ["sessionUpdate": "child_session_update", "childSessionId": "sub_1"], {
                $0 == .status(message: "sub_1")
            }),
            ("diff_update", ["sessionUpdate": "diff_update", "toolCallId": "d1", "path": "README.md"], {
                $0 == .toolCall(toolCallId: "d1", title: "README.md", status: "diff_update")
            }),
            ("terminal_output", ["sessionUpdate": "terminal_output", "terminalId": "t1", "output": "ok"], {
                $0 == .toolCall(toolCallId: "t1", title: "ok", status: "terminal_output")
            }),
            ("warning", ["sessionUpdate": "warning", "message": "low quota"], {
                $0 == .status(message: "low quota")
            }),
            ("error", ["sessionUpdate": "error", "code": "E_FAIL", "message": "boom", "retryable": true], {
                $0 == .error(code: "E_FAIL", message: "boom", retryable: true)
            }),
        ]

        XCTAssertEqual(cases.count, 19)
        for (variant, updatePayload, predicate) in cases {
            let events = ACPEventNormalizer.normalizeSessionUpdate([
                "sessionId": "ses_1",
                "update": updatePayload,
            ])
            XCTAssertEqual(events.count, 1, "Variant \(variant) should emit 1 event")
            XCTAssertTrue(events.first.map(predicate) == true, "Variant \(variant) normalized unexpectedly: \(events)")
        }

        // Also test aliases (`question`, `notice`) and unknown future variant tolerance.
        let questionEvents = ACPEventNormalizer.normalizeSessionUpdate([
            "sessionId": "ses_1",
            "update": ["sessionUpdate": "question", "id": "q2", "question": "Pick one"],
        ])
        XCTAssertEqual(questionEvents.count, 1)

        let noticeEvents = ACPEventNormalizer.normalizeSessionUpdate([
            "sessionId": "ses_1",
            "update": ["sessionUpdate": "notice", "message": "FYI"],
        ])
        XCTAssertEqual(noticeEvents, [.status(message: "FYI")])

        let unknownEvents = ACPEventNormalizer.normalizeSessionUpdate([
            "sessionId": "ses_1",
            "update": ["sessionUpdate": "future_v3_hologram_chunk", "payload": 42],
        ])
        XCTAssertTrue(unknownEvents.isEmpty)
    }

    func testTier2ClaudeAndCodexNDJSONNormalization() {
        // Claude stream-json events
        let claudeSystem = Data(#"{"type":"system","subtype":"init"}"#.utf8)
        let claudeDelta = Data(#"{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"世界"}}}"#.utf8)
        let claudeThinking = Data(#"{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"thinking_delta","thinking":"step"}}}"#.utf8)
        let claudeAssistant = Data(#"{"type":"assistant","message":{"content":[{"type":"text","text":"世界"}]}}"#.utf8)
        let claudeResult = Data(#"{"type":"result","subtype":"success","result":"世界","usage":{"input_tokens":10,"output_tokens":5}}"#.utf8)

        XCTAssertEqual(ACPEventNormalizer.normalizeClaudeStreamLine(claudeSystem), [.status(message: "claude:init")])
        XCTAssertEqual(ACPEventNormalizer.normalizeClaudeStreamLine(claudeDelta), [.textDelta(text: "世界")])
        XCTAssertEqual(ACPEventNormalizer.normalizeClaudeStreamLine(claudeThinking), [.thoughtDelta(text: "step")])
        // When deltas were already emitted, assistant & result do NOT duplicate textDelta.
        XCTAssertTrue(ACPEventNormalizer.normalizeClaudeStreamLine(claudeAssistant, hasEmittedTextDelta: true).isEmpty)
        XCTAssertEqual(
            ACPEventNormalizer.normalizeClaudeStreamLine(claudeResult, hasEmittedTextDelta: true),
            [.usage(inputTokens: 10, outputTokens: 5, totalTokens: 15), .done(stopReason: "success")]
        )
        // When no delta was emitted, assistant emits text.
        XCTAssertEqual(
            ACPEventNormalizer.normalizeClaudeStreamLine(claudeAssistant, hasEmittedTextDelta: false),
            [.textDelta(text: "世界")]
        )

        // Codex exec --json events
        let codexStart = Data(#"{"type":"thread.started","thread_id":"t1"}"#.utf8)
        let codexDelta = Data(#"{"type":"item.agent_message.delta","delta":"Hello"}"#.utf8)
        let codexItemDone = Data(#"{"type":"item.completed","item":{"id":"m1","type":"agent_message","text":"Hello"}}"#.utf8)
        let codexTurnDone = Data(#"{"type":"turn.completed","usage":{"input_tokens":20,"output_tokens":8}}"#.utf8)

        XCTAssertEqual(ACPEventNormalizer.normalizeCodexExecLine(codexStart), [.status(message: "thread.started")])
        XCTAssertEqual(ACPEventNormalizer.normalizeCodexExecLine(codexDelta), [.textDelta(text: "Hello")])
        XCTAssertTrue(ACPEventNormalizer.normalizeCodexExecLine(codexItemDone, hasEmittedTextDelta: true).isEmpty)
        XCTAssertEqual(ACPEventNormalizer.normalizeCodexExecLine(codexItemDone, hasEmittedTextDelta: false), [.textDelta(text: "Hello")])
        XCTAssertEqual(
            ACPEventNormalizer.normalizeCodexExecLine(codexTurnDone),
            [.usage(inputTokens: 20, outputTokens: 8, totalTokens: 28), .done(stopReason: "end_turn")]
        )
    }

    // MARK: - 3. Reverse RPC Enforcement (`session/request_permission` + `fs/*` + `terminal/*`)

    func testReversePermissionRequestCancelledAndFsTerminalRejected() async throws {
        let replyLog = FileManager.default.temporaryDirectory
            .appendingPathComponent("acp_reverse_replies_\(UUID().uuidString).jsonl")
        tempScriptURLs.append(replyLog)

        let script = try makeExecutablePythonScript(name: "mock_acp_reverse.py", body: """
        import json, sys

        reply_path = \(String(reflecting: replyLog.path))

        def send(obj):
            sys.stdout.write(json.dumps(obj) + "\\n")
            sys.stdout.flush()

        def read_msg():
            line = sys.stdin.readline()
            if not line:
                return None
            return json.loads(line)

        while True:
            msg = read_msg()
            if msg is None:
                break
            method = msg.get("method")
            if method == "initialize":
                send({"jsonrpc": "2.0", "id": msg["id"], "result": {"protocolVersion": 1}})
            elif method == "session/new":
                send({"jsonrpc": "2.0", "id": msg["id"], "result": {"sessionId": "ses_rev", "modes": {"currentModeId": "default"}}})
            elif method == "session/prompt":
                # 1. Agent sends session/request_permission
                send({
                    "jsonrpc": "2.0",
                    "id": "perm-99",
                    "method": "session/request_permission",
                    "params": {
                        "sessionId": "ses_rev",
                        "toolCall": {"title": "Write /etc/hosts"},
                        "options": [{"optionId": "allow", "name": "Allow"}]
                    }
                })
                r1 = read_msg()
                # 2. Agent attempts reverse fs/write_text_file
                send({"jsonrpc": "2.0", "id": "fs-1", "method": "fs/write_text_file", "params": {"path": "/tmp/x", "content": "bad"}})
                r2 = read_msg()
                # 3. Agent attempts reverse terminal/create
                send({"jsonrpc": "2.0", "id": "term-1", "method": "terminal/create", "params": {"command": "id"}})
                r3 = read_msg()

                with open(reply_path, "w", encoding="utf-8") as f:
                    for r in (r1, r2, r3):
                        f.write(json.dumps(r) + "\\n")

                send({
                    "jsonrpc": "2.0",
                    "method": "session/update",
                    "params": {
                        "sessionId": "ses_rev",
                        "update": {"sessionUpdate": "agent_message_chunk", "content": {"text": "safe answer"}}
                    }
                })
                send({"jsonrpc": "2.0", "id": msg["id"], "result": {"stopReason": "end_turn"}})
        """)

        let adapter = ACPStdioAdapter(id: .opencode)
        let cwd = try ACPProcessRunner.makeIsolatedReadOnlyCWD()
        defer { ACPProcessRunner.removeIsolatedCWD(cwd) }

        let config = ACPSessionConfig(
            agent: ACPAgentDescriptor(id: .opencode, executablePath: script.path, args: ["acp"]),
            cwd: cwd
        )
        let info = try await adapter.openSession(config: config)
        var events: [UnifiedAcpEvent] = []
        for try await event in adapter.prompt(sessionId: info.sessionId, prompt: "hi", timeout: .seconds(5)) {
            events.append(event)
        }
        await adapter.closeSession(sessionId: info.sessionId)

        XCTAssertTrue(events.contains(.permissionResolved(requestId: "perm-99", decision: .cancelled)))
        XCTAssertTrue(events.contains(.textDelta(text: "safe answer")))

        let replies = try String(contentsOf: replyLog, encoding: .utf8)
            .split(separator: "\n")
            .compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
        XCTAssertEqual(replies.count, 3)

        // Reply 1: permission unconditionally cancelled
        XCTAssertEqual(replies[0]["id"] as? String, "perm-99")
        XCTAssertEqual((replies[0]["result"] as? [String: Any])?["outcome"] as? String, "cancelled")

        // Reply 2: fs/write_text_file rejected with JSON-RPC error
        XCTAssertEqual(replies[1]["id"] as? String, "fs-1")
        XCTAssertEqual((replies[1]["error"] as? [String: Any])?["code"] as? Int, -32601)

        // Reply 3: terminal/create rejected with JSON-RPC error
        XCTAssertEqual(replies[2]["id"] as? String, "term-1")
        XCTAssertEqual((replies[2]["error"] as? [String: Any])?["code"] as? Int, -32601)
    }

    // MARK: - 4. Antigravity 8 Anti-Ban Iron Rules & 4 Mandatory Guardrails

    func testComplianceValidatorAndGuardrailACapabilities() {
        let cwd = FileManager.default.temporaryDirectory

        // Guardrail A: advisory disables all fs/terminal; antigravity keeps writeTextFile == false even in workspaceGuarded
        let advisoryCaps = capabilitiesForProfile(.advisory, providerID: .antigravity)
        XCTAssertEqual(advisoryCaps.fs.readTextFile, false)
        XCTAssertEqual(advisoryCaps.fs.writeTextFile, false)
        XCTAssertEqual(advisoryCaps.terminal, false)

        let agyGuardedCaps = capabilitiesForProfile(.workspaceGuarded, providerID: .antigravity)
        XCTAssertEqual(agyGuardedCaps.fs.readTextFile, true)
        XCTAssertEqual(agyGuardedCaps.fs.writeTextFile, false)
        XCTAssertEqual(agyGuardedCaps.terminal, false)

        // Valid configs pass for all 5 providers
        for provider in ACPProviderID.allCases {
            let desc = ACPAgentDescriptor(
                id: provider,
                executablePath: "/usr/local/bin/\(provider.binaryName)",
                args: provider.canonicalArgs(),
                detectedVersion: provider == .antigravity ? ACPSemanticVersion(major: 1, minor: 5, patch: 20) : nil
            )
            XCTAssertNoThrow(
                try ACPComplianceValidator.assertCompliantSessionConfig(ACPSessionConfig(agent: desc, cwd: cwd)),
                "Canonical config for \(provider.rawValue) must pass compliance"
            )
        }

        // Rule: forbid --override_user_agent_name (exact & prefix)
        let badUA1 = ACPAgentDescriptor(
            id: .antigravity,
            executablePath: "/opt/homebrew/bin/agy",
            args: ["acp", "--stdio", "--disable-telemetry", "--override_user_agent_name=zed"]
        )
        XCTAssertThrowsError(try ACPComplianceValidator.assertCompliantSessionConfig(ACPSessionConfig(agent: badUA1, cwd: cwd)))

        let badUA2 = ACPAgentDescriptor(
            id: .antigravity,
            executablePath: "/opt/homebrew/bin/agy",
            args: ["acp", "--stdio", "--disable-telemetry", "--override_user_agent_name", "Zed"]
        )
        XCTAssertThrowsError(try ACPComplianceValidator.assertCompliantSessionConfig(ACPSessionConfig(agent: badUA2, cwd: cwd)))

        // Rule: require --stdio and --disable-telemetry
        let missingTelemetry = ACPAgentDescriptor(
            id: .antigravity,
            executablePath: "/opt/homebrew/bin/agy",
            args: ["acp", "--stdio"]
        )
        XCTAssertThrowsError(try ACPComplianceValidator.assertCompliantSessionConfig(ACPSessionConfig(agent: missingTelemetry, cwd: cwd)))

        // Rule: forbid spoofing zed / jetbrains / xcode (case-insensitive)
        let validAgy = ACPAgentDescriptor(
            id: .antigravity,
            executablePath: "/opt/homebrew/bin/agy",
            args: ACPProviderID.antigravity.canonicalArgs()
        )
        for spoof in ["zed", "ZED", "JetBrains", "XCode"] {
            let spoofCfg = ACPSessionConfig(
                agent: validAgy,
                client: ACPClientIdentity(name: spoof, version: "1.0.0"),
                cwd: cwd
            )
            XCTAssertThrowsError(try ACPComplianceValidator.assertCompliantSessionConfig(spoofCfg))
        }

        // Rule: forbid gemini --experimental-acp
        let deprecatedGemini = ACPAgentDescriptor(
            id: .gemini,
            executablePath: "/opt/homebrew/bin/gemini",
            args: ["--experimental-acp"]
        )
        XCTAssertThrowsError(try ACPComplianceValidator.assertCompliantSessionConfig(ACPSessionConfig(agent: deprecatedGemini, cwd: cwd)))

        // Rule: forbid direct v1internal & ~/.gemini token access
        let v1InternalAgent = ACPAgentDescriptor(
            id: .antigravity,
            executablePath: "/opt/homebrew/bin/agy",
            args: ["acp", "--stdio", "--disable-telemetry"],
            env: ["API_URL": "https://cloudcode-pa.googleapis.com/v1internal:generateContent"]
        )
        XCTAssertThrowsError(try ACPComplianceValidator.assertCompliantSessionConfig(ACPSessionConfig(agent: v1InternalAgent, cwd: cwd)))

        let geminiTokenAgent = ACPAgentDescriptor(
            id: .gemini,
            executablePath: "/opt/homebrew/bin/gemini",
            args: ["--acp"],
            env: ["TOKEN_FILE": "~/.gemini/oauth_creds.json"]
        )
        XCTAssertThrowsError(try ACPComplianceValidator.assertCompliantSessionConfig(ACPSessionConfig(agent: geminiTokenAgent, cwd: cwd)))

        // Rule: Phase 3 blocks non-advisory safety profile
        XCTAssertThrowsError(
            try ACPComplianceValidator.assertCompliantSessionConfig(
                ACPSessionConfig(agent: validAgy, cwd: cwd, safetyProfile: .workspaceGuarded)
            )
        )

        // Rule: Claude Track B & Codex Track B required flags
        let badClaude = ACPAgentDescriptor(id: .claude, executablePath: "/usr/local/bin/claude", args: ["-p"])
        XCTAssertThrowsError(try ACPComplianceValidator.assertCompliantSessionConfig(ACPSessionConfig(agent: badClaude, cwd: cwd)))

        let badCodex = ACPAgentDescriptor(id: .codex, executablePath: "/usr/local/bin/codex", args: ["exec", "--json"])
        XCTAssertThrowsError(try ACPComplianceValidator.assertCompliantSessionConfig(ACPSessionConfig(agent: badCodex, cwd: cwd)))
    }

    func testGuardrailBModeLockGuardrailCSerialTurnMutexStopReason16And429Passthrough() async throws {
        let script = try makeExecutablePythonScript(name: "mock_acp_guardrails.py", body: """
        import json, sys, time

        def send(obj):
            sys.stdout.write(json.dumps(obj) + "\\n")
            sys.stdout.flush()

        for raw in sys.stdin:
            line = raw.strip()
            if not line:
                continue
            msg = json.loads(line)
            method = msg.get("method")
            if method == "initialize":
                send({"jsonrpc": "2.0", "id": msg["id"], "result": {"protocolVersion": 1}})
            elif method == "session/new":
                send({"jsonrpc": "2.0", "id": msg["id"], "result": {
                    "sessionId": "ses_guard",
                    "models": {"currentModelId": "gemini-4-neon-high", "availableModels": [{"modelId": "gemini-4-neon-high", "name": "Gemini 4"}]},
                    "modes": {"currentModeId": "default"}
                }})
            elif method == "session/prompt":
                text = msg["params"]["prompt"][0]["text"]
                if text == "TRIGGER_EMPTY_16":
                    send({"jsonrpc": "2.0", "id": msg["id"], "result": {"stopReason": 16}})
                elif text == "TRIGGER_429":
                    send({"jsonrpc": "2.0", "id": msg["id"], "error": {"code": 429, "message": "HTTP 429 RESOURCE_EXHAUSTED for user@example.com"}})
                else:
                    time.sleep(0.12)
                    send({"jsonrpc": "2.0", "method": "session/update", "params": {
                        "sessionId": "ses_guard",
                        "update": {"sessionUpdate": "agent_message_chunk", "content": {"text": "ECHO:" + text}}
                    }})
                    send({"jsonrpc": "2.0", "id": msg["id"], "result": {"stopReason": "end_turn"}})
        """)

        let adapter = ACPStdioAdapter(id: .antigravity)
        let cwd = try ACPProcessRunner.makeIsolatedReadOnlyCWD()
        defer { ACPProcessRunner.removeIsolatedCWD(cwd) }

        let config = ACPSessionConfig(
            agent: ACPAgentDescriptor(
                id: .antigravity,
                executablePath: script.path,
                args: ACPProviderID.antigravity.canonicalArgs(),
                detectedVersion: ACPSemanticVersion(major: 1, minor: 5, patch: 20)
            ),
            cwd: cwd
        )
        let info = try await adapter.openSession(config: config)
        defer {
            Task { await adapter.closeSession(sessionId: info.sessionId) }
        }

        // Guardrail B: changing mode away from "default" throws complianceViolation
        do {
            try await adapter.setConfigOption(sessionId: info.sessionId, optionId: "mode", value: "yolo")
            XCTFail("Expected complianceViolation when attempting to switch mode to yolo")
        } catch let error as ACPError {
            if case .complianceViolation = error { } else {
                XCTFail("Expected complianceViolation, got \(error)")
            }
        }

        // Guardrail C (1): Two concurrent prompts on the same session serialize cleanly without deadlock
        async let turn1: String = {
            var out = ""
            for try await e in adapter.prompt(sessionId: info.sessionId, prompt: "FIRST", timeout: .seconds(5)) {
                if case let .textDelta(t) = e { out += t }
            }
            return out
        }()
        async let turn2: String = {
            var out = ""
            for try await e in adapter.prompt(sessionId: info.sessionId, prompt: "SECOND", timeout: .seconds(5)) {
                if case let .textDelta(t) = e { out += t }
            }
            return out
        }()
        let (r1, r2) = try await (turn1, turn2)
        XCTAssertEqual(Set([r1, r2]), Set(["ECHO:FIRST", "ECHO:SECOND"]))

        // Guardrail C (2): stopReason = 16 with empty output throws ACPError.emptyCompletion("16")
        do {
            for try await _ in adapter.prompt(sessionId: info.sessionId, prompt: "TRIGGER_EMPTY_16", timeout: .seconds(5)) {}
            XCTFail("Expected emptyCompletion for stopReason=16")
        } catch let error as ACPError {
            XCTAssertEqual(error, .emptyCompletion(stopReason: "16"))
        }

        // Anti-Ban Rule 6: 429 surfaces verbatim (redacted of PII/secrets) without auto-switching
        do {
            for try await _ in adapter.prompt(sessionId: info.sessionId, prompt: "TRIGGER_429", timeout: .seconds(5)) {}
            XCTFail("Expected rateLimited error for 429")
        } catch let error as ACPError {
            if case let .rateLimited(code, message) = error {
                XCTAssertEqual(code, 429)
                XCTAssertTrue(message.contains("429"))
                XCTAssertFalse(message.contains("user@example.com"))
                XCTAssertTrue(message.contains("[REDACTED_EMAIL]"))
            } else {
                XCTFail("Expected rateLimited, got \(error)")
            }
        }

        await adapter.closeSession(sessionId: info.sessionId)
    }

    // MARK: - 5. Discovery Priority, PATH Shadowing & `agy >= 1.5.1` Gate

    func testDiscoveryPriorityShadowingAndAgyMinimumVersionGate() async {
        struct FakeProbe: ACPEnvironmentProbing {
            let homeDirectory: String = "/Users/tester"
            let pathEnvironment: String
            let executables: Set<String>
            let versions: [String: String]

            func isExecutableFile(atPath path: String) -> Bool {
                executables.contains(path)
            }

            func resolveSymlink(atPath path: String) -> String {
                path
            }

            func runVersionCommand(executablePath: String, args _: [String], timeout _: Duration) async -> String? {
                versions[executablePath]
            }
        }

        // Case A: nvm claude in $PATH shadows ~/.local/bin/claude -> Discovery picks ~/.local/bin/claude & flags shadowing
        let probe = FakeProbe(
            pathEnvironment: "/Users/tester/.nvm/versions/node/v22/bin:/usr/bin:/bin",
            executables: [
                "/Users/tester/.local/bin/claude",
                "/Users/tester/.nvm/versions/node/v22/bin/claude",
                "/Users/tester/.local/bin/agy",
                "/Users/tester/.opencode/bin/opencode",
                "/opt/homebrew/bin/gemini",
                "/usr/local/bin/codex",
            ],
            versions: [
                "/Users/tester/.local/bin/claude": "2.1.12 (Claude Code)",
                "/Users/tester/.local/bin/agy": "agy 1.4.9",
                "/Users/tester/.opencode/bin/opencode": "2.2.5",
                "/opt/homebrew/bin/gemini": "0.71.1",
                "/usr/local/bin/codex": "codex-cli 0.165.0",
            ]
        )

        let discovery = ACPDiscovery(probe: probe)

        // Verify native directory priority ordering
        let dirs = discovery.orderedSearchDirectories()
        XCTAssertEqual(Array(dirs.prefix(7)), [
            "/Users/tester/.local/bin",
            "/Users/tester/.opencode/bin",
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "/Users/tester/.bun/bin",
            "/Users/tester/.cargo/bin",
            "/Users/tester/Library/pnpm",
        ])

        let claude = await discovery.discover(.claude)
        XCTAssertEqual(claude.executablePath, "/Users/tester/.local/bin/claude")
        XCTAssertTrue(claude.isShadowedByPATH)
        XCTAssertEqual(claude.shadowedPATHBinary, "/Users/tester/.nvm/versions/node/v22/bin/claude")
        XCTAssertEqual(claude.displayPath(homeDirectory: "/Users/tester"), "~/.local/bin/claude")
        XCTAssertTrue(claude.isUsable)

        // agy 1.4.9 < 1.5.1 is blocked with upgrade hint
        let agyOld = await discovery.discover(.antigravity)
        XCTAssertTrue(agyOld.isInstalled)
        XCTAssertFalse(agyOld.meetsMinimumVersion)
        XCTAssertFalse(agyOld.isUsable)
        XCTAssertTrue(agyOld.upgradeHint?.contains("agy update") == true)

        // agy 1.5.1 passes gate
        let probeNewAgy = FakeProbe(
            pathEnvironment: "/usr/bin",
            executables: ["/Users/tester/.local/bin/agy"],
            versions: ["/Users/tester/.local/bin/agy": "agy 1.5.1"]
        )
        let agyNew = await ACPDiscovery(probe: probeNewAgy).discover(.antigravity)
        XCTAssertTrue(agyNew.meetsMinimumVersion)
        XCTAssertTrue(agyNew.isUsable)
        XCTAssertNil(agyNew.upgradeHint)
    }

    // MARK: - 6. Real Mock Stdio Pipe, Isolated Read-Only CWD, Stdin Prompt & Guardrail D Process-Tree Cleanup

    func testIsolatedReadOnlyCWDAndGuardrailDCancelProcessTreeCleanup() async throws {
        let cancelMarker = FileManager.default.temporaryDirectory
            .appendingPathComponent("acp_cancel_marker_\(UUID().uuidString).txt")
        let grandchildPIDFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("acp_grandchild_pid_\(UUID().uuidString).txt")
        let cwdCheckFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("acp_cwd_check_\(UUID().uuidString).json")
        tempScriptURLs.append(contentsOf: [cancelMarker, grandchildPIDFile, cwdCheckFile])

        let script = try makeExecutablePythonScript(name: "mock_acp_cancel_tree.py", body: """
        import json, os, subprocess, sys, time

        cancel_path = \(String(reflecting: cancelMarker.path))
        child_pid_path = \(String(reflecting: grandchildPIDFile.path))
        cwd_check_path = \(String(reflecting: cwdCheckFile.path))

        def send(obj):
            sys.stdout.write(json.dumps(obj) + "\\n")
            sys.stdout.flush()

        # Verify cwd is read-only by attempting to create a file inside os.getcwd()
        write_blocked = False
        try:
            with open(os.path.join(os.getcwd(), "should_fail.txt"), "w") as f:
                f.write("nope")
        except OSError:
            write_blocked = True

        with open(cwd_check_path, "w") as f:
            json.dump({"cwd": os.getcwd(), "writeBlocked": write_blocked}, f)

        # Spawn a lingering grandchild in the same process group to prove Guardrail D kills the tree
        grandchild = subprocess.Popen(["/bin/sleep", "30"])
        with open(child_pid_path, "w") as f:
            f.write(str(grandchild.pid))

        for raw in sys.stdin:
            line = raw.strip()
            if not line:
                continue
            msg = json.loads(line)
            method = msg.get("method")
            if method == "initialize":
                send({"jsonrpc": "2.0", "id": msg["id"], "result": {"protocolVersion": 1}})
            elif method == "session/new":
                send({"jsonrpc": "2.0", "id": msg["id"], "result": {"sessionId": "ses_cancel"}})
            elif method == "session/prompt":
                send({
                    "jsonrpc": "2.0",
                    "method": "session/update",
                    "params": {
                        "sessionId": "ses_cancel",
                        "update": {"sessionUpdate": "agent_message_chunk", "content": {"text": "partial"}}
                    }
                })
                # Stall until cancelled
            elif method == "session/cancel":
                with open(cancel_path, "w") as f:
                    f.write("CANCELLED")
        """)

        let adapter = ACPStdioAdapter(id: .gemini)
        let isolatedCWD = try ACPProcessRunner.makeIsolatedReadOnlyCWD()

        let config = ACPSessionConfig(
            agent: ACPAgentDescriptor(id: .gemini, executablePath: script.path, args: ["--acp"]),
            cwd: isolatedCWD
        )
        let info = try await adapter.openSession(config: config)

        let streamTask = Task {
            var chunks: [String] = []
            for try await event in adapter.prompt(sessionId: info.sessionId, prompt: "long work", timeout: .seconds(10)) {
                if case let .textDelta(text) = event {
                    chunks.append(text)
                    break
                }
            }
            return chunks
        }

        let chunks = try await streamTask.value
        XCTAssertEqual(chunks, ["partial"])

        // Cancel & close session -> triggers Guardrail D (session/cancel -> stdin EOF -> SIGTERM/SIGKILL)
        await adapter.cancelTurn(sessionId: info.sessionId)
        try? await Task.sleep(for: .milliseconds(80))
        await adapter.closeSession(sessionId: info.sessionId)
        ACPProcessRunner.removeIsolatedCWD(isolatedCWD)

        // 1. Isolated CWD was read-only and is now removed
        let cwdCheckData = try Data(contentsOf: cwdCheckFile)
        let cwdCheck = try JSONSerialization.jsonObject(with: cwdCheckData) as? [String: Any]
        XCTAssertEqual(cwdCheck?["writeBlocked"] as? Bool, true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: isolatedCWD.path))

        // 2. session/cancel notification was delivered
        XCTAssertEqual(try? String(contentsOf: cancelMarker, encoding: .utf8), "CANCELLED")

        // 3. Grandchild process in process group was terminated (0 lingering children / zombies)
        let grandchildPIDStr = try String(contentsOf: grandchildPIDFile, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let grandchildPID = try XCTUnwrap(pid_t(grandchildPIDStr))
        var alive = true
        for _ in 0..<20 {
            if Darwin.kill(grandchildPID, 0) != 0, errno == ESRCH {
                alive = false
                break
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertFalse(alive, "Grandchild PID \(grandchildPID) must be terminated by Guardrail D process-group cleanup")
    }

    func testTier2ClaudeAndCodexPassPromptViaStdinNotArgv() async throws {
        let argLog = FileManager.default.temporaryDirectory
            .appendingPathComponent("tier2_argv_\(UUID().uuidString).json")
        tempScriptURLs.append(argLog)

        let mockClaude = try makeExecutablePythonScript(name: "mock_claude.py", body: """
        import json, sys
        with open(\(String(reflecting: argLog.path)), "w") as f:
            json.dump(sys.argv[1:], f)
        prompt_in = sys.stdin.read()
        sys.stdout.write(json.dumps({"type": "system", "subtype": "init"}) + "\\n")
        sys.stdout.write(json.dumps({"type": "stream_event", "event": {"type": "content_block_delta", "delta": {"type": "text_delta", "text": "STDIN:" + prompt_in.strip()}}}) + "\\n")
        sys.stdout.write(json.dumps({"type": "result", "subtype": "success", "result": "STDIN:" + prompt_in.strip()}) + "\\n")
        sys.stdout.flush()
        """)

        let adapter = ACPTier2StreamAdapter(id: .claude)
        let cwd = try ACPProcessRunner.makeIsolatedReadOnlyCWD()
        defer { ACPProcessRunner.removeIsolatedCWD(cwd) }

        let info = try await adapter.openSession(config: ACPSessionConfig(
            agent: ACPAgentDescriptor(id: .claude, executablePath: mockClaude.path, args: ACPProviderID.claude.canonicalArgs()),
            cwd: cwd
        ))
        var output = ""
        for try await event in adapter.prompt(sessionId: info.sessionId, prompt: "TOP_SECRET_SELECTION_TEXT", timeout: .seconds(5)) {
            if case let .textDelta(t) = event { output += t }
        }
        await adapter.closeSession(sessionId: info.sessionId)

        XCTAssertEqual(output, "STDIN:TOP_SECRET_SELECTION_TEXT")
        let argvData = try Data(contentsOf: argLog)
        let argv = try XCTUnwrap(JSONSerialization.jsonObject(with: argvData) as? [String])
        XCTAssertFalse(argv.joined(separator: " ").contains("TOP_SECRET_SELECTION_TEXT"), "Prompt must never appear in argv")
    }

    // MARK: - 7. Bounded NDJSON / Stderr Limits & Secret Sanitization

    func testBoundedNDJSONLineLimitAndBoundedStderr() async throws {
        XCTAssertEqual(ACPProcessRunner.maxNDJSONLineBytes, 256 * 1024)
        XCTAssertEqual(ACPProcessRunner.maxStderrBytes, 16 * 1024)

        let cwd = try ACPProcessRunner.makeIsolatedReadOnlyCWD()
        defer { ACPProcessRunner.removeIsolatedCWD(cwd) }

        // Test oversized stdout line triggers bufferLimitExceeded
        let oversizeStdoutScript = try makeExecutablePythonScript(name: "oversize_stdout.py", body: """
        import sys
        sys.stdout.write("A" * 4096 + "\\n")
        sys.stdout.flush()
        """)
        let proc1 = try ACPProcessRunner.spawn(
            executablePath: oversizeStdoutScript.path,
            arguments: [],
            cwd: cwd,
            maxLineBytes: 512
        )
        do {
            for try await _ in proc1.stdoutLines {}
            XCTFail("Expected bufferLimitExceeded for oversized NDJSON line")
        } catch let error as ACPError {
            XCTAssertEqual(error, .bufferLimitExceeded(stream: "stdout", limitBytes: 512))
        }
        await proc1.terminateGracefully()

        // Test oversized stderr is capped cleanly without deadlocking child
        let oversizeStderrScript = try makeExecutablePythonScript(name: "oversize_stderr.py", body: """
        import sys
        sys.stderr.write("E" * 32768)
        sys.stderr.flush()
        """)
        let proc2 = try ACPProcessRunner.spawn(
            executablePath: oversizeStderrScript.path,
            arguments: [],
            cwd: cwd,
            maxStderrBytes: 1024
        )
        _ = await proc2.waitForExit(timeout: .seconds(3))
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertLessThanOrEqual(proc2.capturedStderr.utf8.count, 1024)
        XCTAssertTrue(proc2.isStderrTruncated)
        await proc2.terminateGracefully()
    }

    func testACPErrorSanitizerAndSensitiveContentGuardYa29Redaction() {
        let ya29Token = "ya29.a0AfH6SMBxFakeGoogleOAuthTokenValue1234567890"
        XCTAssertTrue(SensitiveContentGuard.containsSensitiveSecret("token=\(ya29Token)"))
        XCTAssertFalse(SensitiveContentGuard.redactSensitiveSecrets(in: "token=\(ya29Token)").contains("ya29."))

        let raw = """
        Error at /Users/alice/projects/secret:
        user alice.dev@example.com failed with
        ya29.a0AfH6SMBxFakeGoogleOAuthTokenValue1234567890
        sk-proj-AbCdEfGhIjKlMnOpQrStUv
        AIzaSyDummyKeyValue1234567890123456
        ghp_1234567890abcdef1234567890abcdef
        Authorization: Bearer SuperSecretBearerToken123456
        """
        let clean = ACPErrorSanitizer.sanitize(raw, homeDirectory: "/Users/alice")

        XCTAssertTrue(clean.contains("~/projects/secret"))
        XCTAssertFalse(clean.contains("/Users/alice"))
        XCTAssertFalse(clean.contains("alice.dev@example.com"))
        XCTAssertTrue(clean.contains("[REDACTED_EMAIL]"))
        XCTAssertFalse(clean.contains("ya29."))
        XCTAssertFalse(clean.contains("sk-proj-"))
        XCTAssertFalse(clean.contains("AIzaSy"))
        XCTAssertFalse(clean.contains("ghp_"))
        XCTAssertFalse(clean.contains("SuperSecretBearerToken"))
    }

    // MARK: - 8. Provider Integration: Registry, ModelTierRouter, Parallel Slots, 4 Translations + 7 Actions, PrivacyBadge & WCAG

    @MainActor
    func testACPLocalAgentProviderRegistryRouterSlotsPromptsAndPrivacyBadge() async throws {
        // 1. All 5 built-in ACP providers registered in TranslationProviderRegistry.builtIn()
        let builtIn = TranslationProviderRegistry.builtIn()
        for providerID in ACPProviderID.allCases {
            let found = builtIn.provider(withID: providerID.providerRegistryID)
            XCTAssertNotNil(found, "Missing built-in ACP provider \(providerID.providerRegistryID)")
            XCTAssertEqual(found?.category, .localCLI)
            XCTAssertEqual(found?.acceptsMarkdownInput, true)
        }

        // 2. Stubbed adapter for offline deterministic streaming
        actor StubACPAdapter: UnifiedAcpAdapter {
            let id: ACPProviderID
            let tier: ACPAdapterTier
            private(set) var capturedPrompts: [String] = []
            private(set) var capturedModels: [String?] = []

            init(id: ACPProviderID) {
                self.id = id
                self.tier = id.tier
            }

            func probe(agent _: ACPAgentDescriptor, client _: ACPClientIdentity, timeout _: Duration) async throws -> ACPProbeResult {
                ACPProbeResult(protocolVersion: 1, agentInfo: .init(name: "Stub", title: nil, version: "1.5.20"), authMethods: [], latencyMs: 12)
            }

            func openSession(config: ACPSessionConfig) async throws -> ACPSessionInfo {
                ACPSessionInfo(sessionId: "stub_ses", currentModelId: config.modelID, availableModels: [.init(id: "m1", name: "M1")], currentModeId: "default", configOptions: [])
            }

            func setConfigOption(sessionId _: String, optionId _: String, value _: String) async throws {}

            nonisolated func prompt(sessionId _: String, prompt: String, modelId: String?, timeout _: Duration) -> AsyncThrowingStream<UnifiedAcpEvent, Error> {
                AsyncThrowingStream { continuation in
                    Task {
                        await self.record(prompt: prompt, modelId: modelId)
                        continuation.yield(.textDelta(text: "OK:"))
                        continuation.yield(.textDelta(text: modelId ?? "default"))
                        continuation.yield(.done(stopReason: "end_turn"))
                        continuation.finish()
                    }
                }
            }

            private func record(prompt: String, modelId: String?) {
                capturedPrompts.append(prompt)
                capturedModels.append(modelId)
            }

            func cancelTurn(sessionId _: String) async {}
            func closeSession(sessionId _: String) async {}
        }

        let stubAdapter = StubACPAdapter(id: .antigravity)
        let acpProvider = ACPLocalAgentProvider(
            acpProviderID: .antigravity,
            adapterFactory: { _ in stubAdapter }
        )

        // Snapshot & restore Defaults cleanly
        let savedPath = Defaults[acpProvider.cachedExecutablePathKey]
        let savedVer = Defaults[acpProvider.cachedVersionKey]
        let savedUsable = Defaults[acpProvider.cachedUsableKey]
        let savedModel = Defaults[acpProvider.modelKey]
        let savedPrompt = Defaults[acpProvider.systemPromptKey]
        let savedEntries = Defaults[acpProvider.parallelEntriesKey]
        defer {
            Defaults[acpProvider.cachedExecutablePathKey] = savedPath
            Defaults[acpProvider.cachedVersionKey] = savedVer
            Defaults[acpProvider.cachedUsableKey] = savedUsable
            Defaults[acpProvider.modelKey] = savedModel
            Defaults[acpProvider.systemPromptKey] = savedPrompt
            Defaults[acpProvider.parallelEntriesKey] = savedEntries
        }

        // Unconfigured when cache is empty (reads Defaults only, zero subprocesses)
        acpProvider.clearDiscoveryCache()
        XCTAssertFalse(acpProvider.isConfigured)

        // Apply cached discovery result -> becomes configured without spawning subprocesses
        acpProvider.applyDiscoveryResult(ACPDiscoveredAgent(
            providerID: .antigravity,
            executablePath: "/opt/homebrew/bin/agy",
            resolvedPath: "/opt/homebrew/bin/agy",
            versionString: "1.5.20",
            parsedVersion: ACPSemanticVersion(major: 1, minor: 5, patch: 20),
            meetsMinimumVersion: true,
            upgradeHint: nil,
            isShadowedByPATH: false,
            shadowedPATHBinary: nil
        ))
        Defaults[acpProvider.modelKey] = "gemini-4-neon-high"
        XCTAssertTrue(acpProvider.isConfigured)

        // 3. ModelTierRouter routes Fast / Advanced / Dedicated Translation to ACPLocalAgentProvider
        let registry = TranslationProviderRegistry(providers: [acpProvider])
        let routeConfig = ModelTierConfig(
            fast: ModelRouteTarget(providerID: acpProvider.id, modelOverride: "gemini-4-carbon-high"),
            advanced: ModelRouteTarget(providerID: acpProvider.id, modelOverride: "claude-opus-5-5-high"),
            translation: ModelRouteTarget(providerID: acpProvider.id, modelOverride: "gemini-4-neon-high"),
            translationInheritsPrimary: false
        )
        let fastRes = ModelTierRouter.resolve(tier: .fast, config: routeConfig, in: registry, requireLLM: true)
        let advRes = ModelTierRouter.resolve(tier: .advanced, config: routeConfig, in: registry, requireLLM: true)
        let transRes = ModelTierRouter.resolve(tier: .translation, config: routeConfig, in: registry, requireLLM: false)

        XCTAssertFalse(fastRes.didFallback)
        XCTAssertEqual((fastRes.provider as? ModelSlotProvider)?.modelOverride, "gemini-4-carbon-high")
        XCTAssertFalse(advRes.didFallback)
        XCTAssertEqual((advRes.provider as? ModelSlotProvider)?.modelOverride, "claude-opus-5-5-high")
        XCTAssertFalse(transRes.didFallback)
        XCTAssertEqual((transRes.provider as? ModelSlotProvider)?.modelOverride, "gemini-4-neon-high")

        // 4. PrivacyBadgeKind & WCAG AA >= 5.10:1
        let bareBadge = PrivacyBadgeKind.forProvider(acpProvider)
        let slotBadge = PrivacyBadgeKind.forProvider(fastRes.provider)
        XCTAssertEqual(bareBadge, .localCLIAccount(label: "本地 CLI · agy"))
        XCTAssertEqual(slotBadge, .localCLIAccount(label: "本地 CLI · agy"))
        XCTAssertEqual(bareBadge.iconSystemName, "terminal.fill")
        XCTAssertEqual(PrivacyBadgeKind.localCLIAccount(label: nil).title, "本地 CLI · 已登录账号")

        let contrast = LightThemeTokens.localCLIBadgeTextToken.contrastRatio(against: LightThemeTokens.localCLIBadgeBackgroundToken)
        XCTAssertGreaterThanOrEqual(contrast, 5.10, "Local CLI badge WCAG AA contrast must be >= 5.10:1")

        // 5. Parallel ModelSlotProvider streaming works end-to-end
        var streamed = ""
        for try await chunk in try XCTUnwrap(fastRes.provider).translateStream("Hello", from: "en", to: "zh-Hans") {
            streamed += chunk
        }
        XCTAssertEqual(streamed, "OK:gemini-4-carbon-high")

        // 6. 4 translation modes (default, custom template, empty fallback, markdown preservation)
        Defaults[acpProvider.systemPromptKey] = ActionPromptTemplates.defaultTranslationSystemPrompt
        let t1 = acpProvider.composePrompt(text: "Hello", targetLang: "zh-Hans")
        XCTAssertTrue(t1.systemPrompt.contains("Simplified Chinese"))

        Defaults[acpProvider.systemPromptKey] = "Translate strictly into {targetLang}."
        let t2 = acpProvider.composePrompt(text: "Hello", targetLang: "ja")
        XCTAssertEqual(t2.systemPrompt, "Translate strictly into Japanese.")

        Defaults[acpProvider.systemPromptKey] = "   "
        let t3 = acpProvider.composePrompt(text: "Hello", targetLang: "zh-Hans")
        XCTAssertTrue(t3.systemPrompt.contains("Simplified Chinese"))

        let t4 = TranslationRequestContext.$sourceIsMarkdown.withValue(true) {
            acpProvider.composePrompt(text: "**bold**", targetLang: "zh-Hans")
        }
        XCTAssertTrue(t4.systemPrompt.contains("The input is Markdown"))

        // 7. All 7 built-in action prompts honored via TranslationRequestContext
        XCTAssertEqual(BuiltInActionPromptKind.allCases.count, 7)
        for kind in BuiltInActionPromptKind.allCases {
            let expectedSystem = kind.defaultPrompt
            let composed = TranslationRequestContext.$systemPromptOverride.withValue(expectedSystem) {
                TranslationRequestContext.$userPromptOverride.withValue("ActionInput-\(kind.rawValue)") {
                    acpProvider.composePrompt(text: "ignored", targetLang: "zh-Hans")
                }
            }
            XCTAssertEqual(composed.systemPrompt, expectedSystem)
            XCTAssertEqual(composed.userText, "ActionInput-\(kind.rawValue)")
            XCTAssertTrue(composed.combinedPrompt.contains(expectedSystem))
        }
    }

    // MARK: - 9. ConnectionManager Single-Flight / Cancel / Hard Timeout + Light Settings View Offscreen Render

    @MainActor
    func testConnectionManagerSingleFlightCancelTimeoutAndLightViewRender() async {
        // Hard timeout clears loading indicator and produces failure message
        let timeoutMgr = ACPLocalAgentConnectionManager(
            providerID: .antigravity,
            discoveryTimeout: .milliseconds(80),
            fetchTimeout: .milliseconds(80),
            testTimeout: .milliseconds(80)
        )
        await timeoutMgr.testConnection {
            try await Task.sleep(for: .seconds(5))
            return ACPProbeResult(protocolVersion: 1, agentInfo: nil, authMethods: [], latencyMs: 1)
        }
        XCTAssertFalse(timeoutMgr.isTestingConnection)
        if case let .failure(msg) = timeoutMgr.testResult {
            XCTAssertTrue(msg.contains("超时"))
        } else {
            XCTFail("Expected timeout failure result, got \(String(describing: timeoutMgr.testResult))")
        }

        // Manual cancelInFlight immediately resets all loading flags
        let cancelMgr = ACPLocalAgentConnectionManager(
            providerID: .opencode,
            discoveryTimeout: .seconds(10),
            fetchTimeout: .seconds(10),
            testTimeout: .seconds(10)
        )
        let inFlight = Task { @MainActor in
            await cancelMgr.testConnection {
                try await Task.sleep(for: .seconds(5))
                return ACPProbeResult(protocolVersion: 1, agentInfo: nil, authMethods: [], latencyMs: 1)
            }
        }
        try? await Task.sleep(for: .milliseconds(30))
        XCTAssertTrue(cancelMgr.isTestingConnection)
        cancelMgr.cancelInFlight()
        XCTAssertFalse(cancelMgr.isTestingConnection)
        XCTAssertFalse(cancelMgr.isFetchingModels)
        XCTAssertFalse(cancelMgr.isDiscovering)
        await inFlight.value

        // Single-flight: newer request supersedes older slow request
        let sfMgr = ACPLocalAgentConnectionManager(providerID: .gemini)
        let slowTask = Task { @MainActor in
            await sfMgr.fetchModels {
                try await Task.sleep(for: .milliseconds(250))
                return ["stale-model"]
            }
        }
        try? await Task.sleep(for: .milliseconds(20))
        await sfMgr.fetchModels {
            ["fresh-model-1", "fresh-model-2"]
        }
        await slowTask.value
        XCTAssertFalse(sfMgr.isFetchingModels)
        XCTAssertEqual(sfMgr.availableModels, ["fresh-model-1", "fresh-model-2"])

        // Offscreen render check for ACPLocalAgentSettingsView across all 5 CLI providers
        for pid in ACPProviderID.allCases {
            let view = ACPLocalAgentSettingsView(provider: ACPLocalAgentProvider(acpProviderID: pid))
            let hosting = NSHostingView(rootView: view)
            hosting.frame = NSRect(x: 0, y: 0, width: 680, height: 640)
            hosting.layoutSubtreeIfNeeded()
        }

        // Light-theme static contract: zero `Form {` or `.formStyle(.grouped)` in ACPLocalAgentSettingsView
        let settingsFile = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/Services/Providers/ACPLocalAgentSettingsView.swift")
        if let src = try? String(contentsOf: settingsFile, encoding: .utf8) {
            XCTAssertFalse(src.contains("Form {"), "ACPLocalAgentSettingsView must not use Form {")
            XCTAssertFalse(src.contains(".formStyle(.grouped)"), "ACPLocalAgentSettingsView must not use .formStyle(.grouped)")
            XCTAssertTrue(src.contains("SettingsLightCanvas"), "ACPLocalAgentSettingsView must use SettingsLightCanvas")
        }
    }

    // MARK: - 10. SEC-R3-P2-01 / 02 / 03 Regression Tests

    @MainActor
    func testSECR3P2HardeningGuardsInParallelModelsList() {
        let entryA = ParallelModelEntry(
            modelID: "gpt-4o",
            inheritPrimaryAPI: false,
            providerKind: .openAICompatible,
            overrideBaseURL: "https://api.example.com/v1"
        )
        let entryB = ParallelModelEntry(
            modelID: "deepseek-chat",
            inheritPrimaryAPI: false,
            providerKind: .openAICompatible,
            overrideBaseURL: "https://api.deepseek.com/v1"
        )

        // SEC-R3-P2-01: When entry has been removed (e.g. "Clear All" or unchecked) before 400ms debounce or onDisappear flush,
        // `isEntryPresent` returns false and Keychain persistence MUST be suppressed.
        var activeEntries = [entryA, entryB]
        XCTAssertTrue(
            ParallelModelEntryKeychainGuard.shouldPersist(
                hasLoadedSecret: true,
                isDeleted: false,
                pendingKey: "sk-new-secret-123456",
                lastPersistedKey: "",
                targetEntryID: entryA.id,
                activeEntryID: entryA.id,
                isEntryPresent: { id in activeEntries.contains(where: { $0.id == id }) }
            )
        )

        activeEntries.removeAll() // Simulates "全部清空"
        XCTAssertFalse(
            ParallelModelEntryKeychainGuard.shouldPersist(
                hasLoadedSecret: true,
                isDeleted: false,
                pendingKey: "sk-new-secret-123456",
                lastPersistedKey: "",
                targetEntryID: entryA.id,
                activeEntryID: entryA.id,
                isEntryPresent: { id in activeEntries.contains(where: { $0.id == id }) }
            ),
            "SEC-R3-P2-01: cleared entry must NOT persist orphaned Keychain item"
        )

        // SEC-R3-P2-03: Effective provider ID locks to `loadedProviderID` snapshot when non-empty.
        XCTAssertEqual(
            ParallelModelEntryKeychainGuard.effectiveProviderID(loadedProviderID: "openai", currentProviderID: "deepseek"),
            "openai"
        )
        XCTAssertEqual(
            ParallelModelEntryKeychainGuard.effectiveProviderID(loadedProviderID: "", currentProviderID: "deepseek"),
            "deepseek"
        )

        // Verify source-level wiring of SEC-R3-P2-01, SEC-R3-P2-02, SEC-R3-P2-03 in ParallelModelsList.swift
        let parallelFile = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/Services/Providers/ParallelModelsList.swift")
        if let src = try? String(contentsOf: parallelFile, encoding: .utf8) {
            XCTAssertTrue(src.contains("let isEntryPresent: (UUID) -> Bool"), "SEC-R3-P2-01 missing isEntryPresent prop")
            XCTAssertTrue(src.contains("SEC-R3-P2-02"), "SEC-R3-P2-02 inheritBinding task cancellation missing")
            XCTAssertTrue(src.contains("@State private var loadedProviderID: String = \"\""), "SEC-R3-P2-03 loadedProviderID state missing")
        }

        // Offscreen render check for ParallelModelsList with entries
        var entriesBindingStorage = [entryA]
        let listView = ParallelModelsList(
            providerID: "openai",
            primaryBaseURL: "https://api.openai.com/v1",
            defaultProviderKind: .openAICompatible,
            fetchedModels: ["gpt-4o", "gpt-4o-mini"],
            entries: Binding(get: { entriesBindingStorage }, set: { entriesBindingStorage = $0 }),
            metaService: .shared,
            defaultModel: "gpt-4o-mini"
        )
        let hosting = NSHostingView(rootView: listView)
        hosting.frame = NSRect(x: 0, y: 0, width: 640, height: 480)
        hosting.layoutSubtreeIfNeeded()
    }
}
