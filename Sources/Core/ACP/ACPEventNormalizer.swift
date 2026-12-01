import Foundation

/// Pure, stateless normalizer converting:
/// 1. All 19 ACP `session/update` variants (with silent tolerance for unknown future variants)
/// 2. Tier 2 Claude Code `stream-json` NDJSON lines
/// 3. Tier 2 Codex `exec --json` JSONL lines
/// into the unified 9-state `UnifiedAcpEvent` model.
enum ACPEventNormalizer: Sendable {
    // MARK: - Tier 1: ACP `session/update` (19 Variants)

    static func normalizeSessionUpdate(_ params: [String: Any]) -> [UnifiedAcpEvent] {
        let sessionId = (params["sessionId"] as? String) ?? ""
        let update = (params["update"] as? [String: Any]) ?? params
        guard let variant = (update["sessionUpdate"] as? String) ?? (update["type"] as? String) else {
            return []
        }

        switch variant {
        // 1. user_message_chunk
        case "user_message_chunk":
            let text = extractText(from: update) ?? ""
            return [.status(message: text.isEmpty ? "user_message_chunk" : "user: \(ACPErrorSanitizer.sanitize(text, maxLength: 120))")]

        // 2. agent_message_chunk
        case "agent_message_chunk":
            guard let text = extractText(from: update), !text.isEmpty else { return [] }
            return [.textDelta(text: text)]

        // 3. agent_thought_chunk
        case "agent_thought_chunk":
            guard let text = extractText(from: update), !text.isEmpty else { return [] }
            return [.thoughtDelta(text: text)]

        // 4. tool_call
        case "tool_call":
            let callId = stringValue(update["toolCallId"]) ?? stringValue(update["id"]) ?? "tool"
            let title = stringValue(update["title"]) ?? stringValue(update["name"]) ?? "tool_call"
            let status = stringValue(update["status"]) ?? "in_progress"
            return [.toolCall(toolCallId: callId, title: ACPErrorSanitizer.sanitize(title, maxLength: 160), status: status)]

        // 5. tool_call_update
        case "tool_call_update":
            let callId = stringValue(update["toolCallId"]) ?? stringValue(update["id"]) ?? "tool"
            let title = stringValue(update["title"]) ?? stringValue(update["name"]) ?? "tool_call_update"
            let status = stringValue(update["status"]) ?? "completed"
            return [.toolCall(toolCallId: callId, title: ACPErrorSanitizer.sanitize(title, maxLength: 160), status: status)]

        // 6. plan
        case "plan":
            let entriesCount = (update["entries"] as? [Any])?.count ?? (update["steps"] as? [Any])?.count ?? 0
            return [.status(message: entriesCount > 0 ? "plan (\(entriesCount) steps)" : "plan")]

        // 7. available_commands_update
        case "available_commands_update":
            let count = (update["availableCommands"] as? [Any])?.count ?? 0
            return [.status(message: "available_commands_update (\(count))")]

        // 8. current_mode_update
        case "current_mode_update":
            let mode = stringValue(update["currentModeId"]) ?? stringValue(update["modeId"]) ?? "default"
            return [.status(message: "mode:\(mode)")]

        // 9. config_option_update
        case "config_option_update":
            let configId = stringValue(update["configId"]) ?? stringValue(update["id"]) ?? "config"
            let currentVal = stringValue(update["currentValue"]) ?? stringValue(update["value"]) ?? ""
            return [.status(message: currentVal.isEmpty ? "config:\(configId)" : "config:\(configId)=\(currentVal)")]

        // 10. session_info_update
        case "session_info_update":
            let title = stringValue(update["title"]) ?? "session_info_update"
            return [.status(message: ACPErrorSanitizer.sanitize(title, maxLength: 160))]

        // 11. usage_update
        case "usage_update":
            let usageObj = (update["usage"] as? [String: Any]) ?? update
            let input = intValue(usageObj["inputTokens"]) ?? intValue(usageObj["input_tokens"])
            let output = intValue(usageObj["outputTokens"]) ?? intValue(usageObj["output_tokens"])
            let total = intValue(usageObj["totalTokens"]) ?? intValue(usageObj["total_tokens"])
                ?? (input != nil && output != nil ? (input! + output!) : nil)
            return [.usage(inputTokens: input, outputTokens: output, totalTokens: total)]

        // 12. turn_started
        case "turn_started":
            return [.status(message: "turn_started")]

        // 13. turn_completed
        case "turn_completed":
            let stopReason = stringValue(update["stopReason"])
                ?? intValue(update["stopReason"]).map(String.init)
                ?? "end_turn"
            return [.done(stopReason: stopReason)]

        // 14. elicitation_request / question
        case "elicitation_request", "question":
            let requestId = stringValue(update["requestId"]) ?? stringValue(update["id"]) ?? UUID().uuidString
            let title = stringValue(update["title"]) ?? stringValue(update["prompt"]) ?? stringValue(update["question"]) ?? variant
            let options = parsePermissionOptions(update["options"])
            return [.permissionRequested(ACPPermissionRequest(
                requestId: requestId,
                sessionId: sessionId,
                toolTitle: ACPErrorSanitizer.sanitize(title, maxLength: 160),
                kind: variant,
                options: options
            ))]

        // 15. child_session_update
        case "child_session_update":
            if let callId = stringValue(update["toolCallId"]) {
                let title = stringValue(update["title"]) ?? "child_session"
                let status = stringValue(update["status"]) ?? "in_progress"
                return [.toolCall(toolCallId: callId, title: ACPErrorSanitizer.sanitize(title, maxLength: 160), status: status)]
            }
            let msg = stringValue(update["message"]) ?? stringValue(update["childSessionId"]) ?? "child_session_update"
            return [.status(message: ACPErrorSanitizer.sanitize(msg, maxLength: 160))]

        // 16. diff_update
        case "diff_update":
            let callId = stringValue(update["toolCallId"]) ?? stringValue(update["id"]) ?? "diff"
            let path = stringValue(update["path"]) ?? stringValue(update["title"]) ?? "diff_update"
            return [.toolCall(toolCallId: callId, title: ACPErrorSanitizer.sanitize(path, maxLength: 160), status: "diff_update")]

        // 17. terminal_output
        case "terminal_output":
            let callId = stringValue(update["terminalId"]) ?? stringValue(update["toolCallId"]) ?? "terminal"
            let rawOut = stringValue(update["output"]) ?? stringValue(update["data"]) ?? "terminal_output"
            return [.toolCall(toolCallId: callId, title: ACPErrorSanitizer.sanitize(rawOut, maxLength: 160), status: "terminal_output")]

        // 18. warning / notice
        case "warning", "notice":
            let message = stringValue(update["message"]) ?? extractText(from: update) ?? variant
            return [.status(message: ACPErrorSanitizer.sanitize(message, maxLength: 240))]

        // 19. error
        case "error":
            let code = stringValue(update["code"])
                ?? intValue(update["code"]).map(String.init)
                ?? "stream_error"
            let rawMessage = stringValue(update["message"])
                ?? (update["error"] as? [String: Any]).flatMap { stringValue($0["message"]) }
                ?? "Stream error"
            let retryable = (update["retryable"] as? Bool) ?? false
            return [.error(code: code, message: ACPErrorSanitizer.sanitize(rawMessage), retryable: retryable)]

        // Unknown future ACP variants: tolerate silently for forward compatibility.
        default:
            return []
        }
    }

    // MARK: - Tier 2: Claude Code (`stream-json`)

    /// Normalizes one NDJSON line emitted by `claude -p --output-format stream-json --verbose`.
    /// Also returns `isFinalSummaryText` semantics via `.textDelta` when `assistant`/`result`
    /// carries text; callers track whether streaming deltas were already emitted to prevent duplicates.
    static func normalizeClaudeStreamLine(
        _ data: Data,
        hasEmittedTextDelta: Bool = false
    ) -> [UnifiedAcpEvent] {
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let type = json["type"] as? String
        else {
            return []
        }

        switch type {
        case "system":
            let subtype = stringValue(json["subtype"]) ?? "init"
            return [.status(message: "claude:\(subtype)")]

        case "stream_event":
            guard let event = json["event"] as? [String: Any],
                  let eventType = event["type"] as? String
            else {
                return []
            }
            if eventType == "content_block_delta", let delta = event["delta"] as? [String: Any] {
                let deltaType = stringValue(delta["type"])
                if deltaType == "text_delta", let text = stringValue(delta["text"]), !text.isEmpty {
                    return [.textDelta(text: text)]
                }
                if deltaType == "thinking_delta", let thinking = stringValue(delta["thinking"]), !thinking.isEmpty {
                    return [.thoughtDelta(text: thinking)]
                }
            }
            return []

        case "assistant":
            guard let message = json["message"] as? [String: Any],
                  let contentBlocks = message["content"] as? [[String: Any]]
            else {
                return []
            }
            var events: [UnifiedAcpEvent] = []
            for block in contentBlocks {
                let blockType = stringValue(block["type"])
                if blockType == "text", !hasEmittedTextDelta, let text = stringValue(block["text"]), !text.isEmpty {
                    events.append(.textDelta(text: text))
                } else if blockType == "thinking", let text = stringValue(block["thinking"]), !text.isEmpty {
                    events.append(.thoughtDelta(text: text))
                } else if blockType == "tool_use" {
                    let id = stringValue(block["id"]) ?? "tool"
                    let name = stringValue(block["name"]) ?? "tool_use"
                    events.append(.toolCall(toolCallId: id, title: name, status: "in_progress"))
                }
            }
            return events

        case "result":
            var events: [UnifiedAcpEvent] = []
            let isError = (json["is_error"] as? Bool) ?? false
            if isError {
                let rawMsg = stringValue(json["result"]) ?? stringValue(json["error"]) ?? "Claude CLI error"
                events.append(.error(
                    code: stringValue(json["subtype"]) ?? "claude_error",
                    message: ACPErrorSanitizer.sanitize(rawMsg),
                    retryable: false
                ))
                return events
            }
            if !hasEmittedTextDelta, let resultText = stringValue(json["result"]), !resultText.isEmpty {
                events.append(.textDelta(text: resultText))
            }
            if let usage = json["usage"] as? [String: Any] {
                let input = intValue(usage["input_tokens"])
                let output = intValue(usage["output_tokens"])
                let total = (input != nil && output != nil) ? (input! + output!) : nil
                events.append(.usage(inputTokens: input, outputTokens: output, totalTokens: total))
            }
            let stopReason = stringValue(json["subtype"]) ?? "end_turn"
            events.append(.done(stopReason: stopReason))
            return events

        case "error":
            let rawMsg = (json["error"] as? [String: Any]).flatMap { stringValue($0["message"]) }
                ?? stringValue(json["message"])
                ?? "Claude stream error"
            return [.error(code: "claude_error", message: ACPErrorSanitizer.sanitize(rawMsg), retryable: false)]

        default:
            return []
        }
    }

    // MARK: - Tier 2: Codex (`exec --json`)

    static func normalizeCodexExecLine(
        _ data: Data,
        hasEmittedTextDelta: Bool = false
    ) -> [UnifiedAcpEvent] {
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let type = json["type"] as? String
        else {
            return []
        }

        switch type {
        case "thread.started", "turn.started":
            return [.status(message: type)]

        case "item.agent_message.delta", "agent_message.delta", "response.output_text.delta":
            if let text = stringValue(json["delta"]) ?? stringValue(json["text"]), !text.isEmpty {
                return [.textDelta(text: text)]
            }
            return []

        case "item.reasoning.delta", "reasoning.delta":
            if let text = stringValue(json["delta"]) ?? stringValue(json["text"]), !text.isEmpty {
                return [.thoughtDelta(text: text)]
            }
            return []

        case "item.started", "item.updated", "item.completed":
            guard let item = json["item"] as? [String: Any] else { return [] }
            let itemType = stringValue(item["type"]) ?? ""
            if itemType == "agent_message" || itemType == "message" {
                // Only emit complete item text if no incremental delta was already emitted.
                if type == "item.completed", !hasEmittedTextDelta,
                   let text = extractCodexItemText(item), !text.isEmpty
                {
                    return [.textDelta(text: text)]
                }
                return []
            }
            if itemType == "reasoning" {
                if let text = extractCodexItemText(item), !text.isEmpty {
                    return [.thoughtDelta(text: text)]
                }
                return []
            }
            if itemType == "command_execution" || itemType == "tool_call" || itemType == "mcp_tool_call" {
                let id = stringValue(item["id"]) ?? "codex_tool"
                let title = stringValue(item["command"]) ?? stringValue(item["name"]) ?? itemType
                let status = stringValue(item["status"]) ?? (type == "item.completed" ? "completed" : "in_progress")
                return [.toolCall(toolCallId: id, title: ACPErrorSanitizer.sanitize(title, maxLength: 160), status: status)]
            }
            return []

        case "turn.completed":
            var events: [UnifiedAcpEvent] = []
            if let usage = json["usage"] as? [String: Any] {
                let input = intValue(usage["input_tokens"])
                let output = intValue(usage["output_tokens"])
                let total = (input != nil && output != nil) ? (input! + output!) : nil
                events.append(.usage(inputTokens: input, outputTokens: output, totalTokens: total))
            }
            events.append(.done(stopReason: "end_turn"))
            return events

        case "turn.failed", "error":
            let rawMsg = (json["error"] as? [String: Any]).flatMap { stringValue($0["message"]) }
                ?? stringValue(json["message"])
                ?? "Codex turn failed"
            return [.error(code: type, message: ACPErrorSanitizer.sanitize(rawMsg), retryable: false)]

        default:
            return []
        }
    }

    // MARK: - Helpers

    static func parsePermissionOptions(_ raw: Any?) -> [ACPPermissionOption] {
        guard let list = raw as? [[String: Any]] else { return [] }
        return list.compactMap { item in
            guard let id = stringValue(item["optionId"]) ?? stringValue(item["id"]),
                  let name = stringValue(item["name"]) ?? stringValue(item["label"])
            else { return nil }
            return ACPPermissionOption(optionId: id, name: name, kind: stringValue(item["kind"]))
        }
    }

    private static func extractText(from dict: [String: Any]) -> String? {
        if let content = dict["content"] as? [String: Any],
           let text = stringValue(content["text"])
        {
            return text
        }
        if let contentArray = dict["content"] as? [[String: Any]] {
            let joined = contentArray.compactMap { stringValue($0["text"]) }.joined()
            if !joined.isEmpty { return joined }
        }
        if let delta = dict["delta"] as? [String: Any],
           let text = stringValue(delta["text"])
        {
            return text
        }
        return stringValue(dict["text"])
    }

    private static func extractCodexItemText(_ item: [String: Any]) -> String? {
        if let text = stringValue(item["text"]), !text.isEmpty {
            return text
        }
        if let contentArray = item["content"] as? [[String: Any]] {
            let joined = contentArray.compactMap { stringValue($0["text"]) }.joined()
            if !joined.isEmpty { return joined }
        }
        return nil
    }

    private static func stringValue(_ raw: Any?) -> String? {
        raw as? String
    }

    private static func intValue(_ raw: Any?) -> Int? {
        if let v = raw as? Int { return v }
        if let v = raw as? NSNumber { return v.intValue }
        return nil
    }
}
