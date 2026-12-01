import Foundation

// MARK: - Free-First 4-Tier Dynamic Model Ranking Contract (acp-integration v1.2.0)

/// 4-tier recommendation cost classification for local ACP / CLI models.
/// Strictly derived via dynamic rule matching (never hardcoding volatile free model lists).
enum ACPModelCostTier: Int, CaseIterable, Codable, Sendable, Comparable, Hashable {
    /// Tier 1 · Free suffixes (`-free`, `:free`, `/free`) or zero-cost local runtimes (`ollama/`, `omlx/`, `lmstudio/`, `local/`).
    case free = 1
    /// Tier 2 · CLI-advertised default model or lightweight fast models (`flash`, `mini`, `haiku`, `low`, `fast`, `lite`, `nano`).
    case fastIncluded = 2
    /// Tier 3 · Standard workhorse models (`medium`, `sonnet`, `standard`, `pro`) and unrecognized fallback.
    case standard = 3
    /// Tier 4 · Deep reasoning / high-cost flagship models (`high`, `xhigh`, `opus`, `max`, `thinking`, `orchestrator`, `ultra`).
    case advanced = 4

    static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    var sectionTitle: String {
        switch self {
        case .free:
            return String(localized: "免费 / 本地推荐")
        case .fastIncluded:
            return String(localized: "轻量快速 / 默认")
        case .standard:
            return String(localized: "标准主力")
        case .advanced:
            return String(localized: "深度推理 / 旗舰")
        }
    }
}

/// Quick filter mode for the searchable ACP model picker popover.
enum ACPModelQuickFilter: String, CaseIterable, Equatable, Hashable, Sendable {
    case all
    case freeAndLocal
}

/// A model enriched with Free-First tier classification and UI badge metadata.
struct ACPRankedModel: Equatable, Hashable, Sendable, Identifiable {
    let model: ACPModelInfo
    let tier: ACPModelCostTier
    let isLocal: Bool
    let isCLIDefault: Bool
    let badgeText: String?

    var id: String { model.id }
}

// MARK: - Dynamic Classification Helpers

private enum ACPModelRankingRules {
    static let localPrefixes: [String] = ["ollama/", "omlx/", "lmstudio/", "local/"]
    static let freeSuffixes: [String] = ["-free", ":free", "/free"]

    static let fastTokens: Set<String> = ["flash", "mini", "haiku", "low", "fast", "lite", "nano"]
    static let advancedTokens: Set<String> = ["high", "xhigh", "opus", "max", "thinking", "orchestrator", "ultra"]
    static let standardTokens: Set<String> = ["medium", "sonnet", "standard", "pro"]

    static func isLocalModelID(_ modelID: String) -> Bool {
        let lower = modelID.lowercased()
        return localPrefixes.contains { lower.hasPrefix($0) }
    }

    static func isFreeSuffixModelID(_ modelID: String) -> Bool {
        let lower = modelID.lowercased()
        return freeSuffixes.contains { lower.hasSuffix($0) }
    }

    /// Splits a model's `id` and `name` into lowercase alphanumeric tokens along delimiter boundaries
    /// (avoiding false positives such as `"follow"` matching `"low"` or `"maxwell"` matching `"max"`).
    static func normalizedTokens(for model: ACPModelInfo) -> Set<String> {
        let combined = "\(model.id) \(model.name)".lowercased()
        var tokens = Set<String>()
        var current = ""
        for scalar in combined.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) {
                current.unicodeScalars.append(scalar)
            } else if !current.isEmpty {
                tokens.insert(current)
                current.removeAll(keepingCapacity: true)
            }
        }
        if !current.isEmpty {
            tokens.insert(current)
        }
        return tokens
    }
}

/// Dynamically classifies a model into one of the 4 `ACPModelCostTier` tiers.
/// Priority: `.free` (free suffixes & local runtime prefixes) > `.fastIncluded` (CLI default & fast tokens)
/// > `.advanced` (high/xhigh/opus/max/thinking/orchestrator/ultra) > `.standard` (medium/sonnet/standard/pro/fallback).
func classifyModelTier(_ model: ACPModelInfo, cliDefaultModelId: String?) -> ACPModelCostTier {
    if ACPModelRankingRules.isLocalModelID(model.id) || ACPModelRankingRules.isFreeSuffixModelID(model.id) {
        return .free
    }

    let trimmedDefault = cliDefaultModelId?.trimmingCharacters(in: .whitespacesAndNewlines)
    if let trimmedDefault, !trimmedDefault.isEmpty, model.id == trimmedDefault {
        return .fastIncluded
    }

    let tokens = ACPModelRankingRules.normalizedTokens(for: model)
    if !tokens.isDisjoint(with: ACPModelRankingRules.fastTokens) {
        return .fastIncluded
    }
    if !tokens.isDisjoint(with: ACPModelRankingRules.advancedTokens) {
        return .advanced
    }
    if !tokens.isDisjoint(with: ACPModelRankingRules.standardTokens) {
        return .standard
    }
    return .standard
}

/// Ranks discovered/preset models using Free-First 4-tier ordering (`free` -> `fastIncluded` -> `standard` -> `advanced`).
/// Within the same tier, `isCLIDefault` is pinned first, followed by stable original order (avoiding alphabetical burial of `opencode/*-free`).
func rankRecommendedModels(
    _ models: [ACPModelInfo],
    cliDefaultModelId: String? = nil
) -> [ACPRankedModel] {
    let trimmedDefault = cliDefaultModelId?.trimmingCharacters(in: .whitespacesAndNewlines)
    var seen = Set<String>()
    var indexed: [(index: Int, ranked: ACPRankedModel)] = []
    indexed.reserveCapacity(models.count)

    for (idx, model) in models.enumerated() {
        guard seen.insert(model.id).inserted else { continue }
        let isLocal = ACPModelRankingRules.isLocalModelID(model.id)
        let tier = classifyModelTier(model, cliDefaultModelId: trimmedDefault)
        let isCLIDefault = (trimmedDefault != nil && !trimmedDefault!.isEmpty && model.id == trimmedDefault)

        let badgeText: String?
        if isLocal {
            badgeText = "Local"
        } else if tier == .free {
            badgeText = "Free"
        } else if isCLIDefault {
            badgeText = "默认"
        } else {
            badgeText = nil
        }

        let ranked = ACPRankedModel(
            model: model,
            tier: tier,
            isLocal: isLocal,
            isCLIDefault: isCLIDefault,
            badgeText: badgeText
        )
        indexed.append((idx, ranked))
    }

    indexed.sort { lhs, rhs in
        if lhs.ranked.tier != rhs.ranked.tier {
            return lhs.ranked.tier < rhs.ranked.tier
        }
        if lhs.ranked.isCLIDefault != rhs.ranked.isCLIDefault {
            return lhs.ranked.isCLIDefault
        }
        return lhs.index < rhs.index
    }

    return indexed.map(\.ranked)
}

/// Resolves the effective model ID following strict `acp-integration` v1.2.0 priority:
/// 1. Explicit valid `userSelectedModelId` (never overwritten, even if temporarily absent from `models`)
/// 2. Top `.free` model when `preferFreeWhenUnset == true`
/// 3. Valid `cliDefaultModelId`
/// 4. `nil` ("Follow CLI Default")
func resolveEffectiveModelSelection(
    _ models: [ACPModelInfo],
    userSelectedModelId: String?,
    cliDefaultModelId: String?,
    preferFreeWhenUnset: Bool = false
) -> String? {
    if let userSelected = userSelectedModelId,
       !userSelected.isEmpty,
       ACPModelIDValidator.isValid(userSelected)
    {
        return userSelected
    }

    if preferFreeWhenUnset {
        let ranked = rankRecommendedModels(models, cliDefaultModelId: cliDefaultModelId)
        if let topFree = ranked.first(where: { $0.tier == .free }) {
            return topFree.model.id
        }
    }

    if let cliDefault = cliDefaultModelId?.trimmingCharacters(in: .whitespacesAndNewlines),
       !cliDefault.isEmpty,
       ACPModelIDValidator.isValid(cliDefault)
    {
        return cliDefault
    }

    return nil
}

/// Pure real-time search & quick-filter helper over ranked models.
/// Matches space-separated query terms (case-insensitive) across `model.id` (including provider prefix) and `model.name`.
func filterRankedModels(
    _ ranked: [ACPRankedModel],
    query: String,
    filter: ACPModelQuickFilter = .all
) -> [ACPRankedModel] {
    let stage1: [ACPRankedModel]
    switch filter {
    case .all:
        stage1 = ranked
    case .freeAndLocal:
        stage1 = ranked.filter { $0.tier == .free }
    }

    let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedQuery.isEmpty else {
        return stage1
    }

    let terms = trimmedQuery
        .lowercased()
        .split(whereSeparator: \.isWhitespace)
        .map(String.init)
    guard !terms.isEmpty else {
        return stage1
    }

    return stage1.filter { item in
        let idLower = item.model.id.lowercased()
        let nameLower = item.model.name.lowercased()
        let badgeLower = item.badgeText?.lowercased() ?? ""
        return terms.allSatisfy { term in
            idLower.contains(term) || nameLower.contains(term) || badgeLower.contains(term)
        }
    }
}
