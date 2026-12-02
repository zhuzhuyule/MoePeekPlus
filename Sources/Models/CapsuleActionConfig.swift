import Defaults
import Foundation

/// Trigger mode for customizable floating capsule action sets.
enum CapsuleActionMode: String, CaseIterable, Codable, Equatable, Hashable, Identifiable, Sendable {
    case selection
    case screenshot

    var id: String { rawValue }
}

/// Available actions inside the floating capsule.
enum CapsuleActionKind: String, CaseIterable, Codable, Equatable, Hashable, Identifiable, Sendable {
    case translate
    case explain
    case explainELI5
    case explainKISS
    case ask
    case copy
    case search
    case pureOCR

    var id: String { rawValue }

    var displayTitle: String {
        switch self {
        case .translate: "翻译"
        case .explain: "解释"
        case .explainELI5: "ELI5 解释（5岁听懂）"
        case .explainKISS: "KISS 解释（极简核心）"
        case .ask: "问 AI"
        case .copy: "复制"
        case .search: "搜索"
        case .pureOCR: "纯 OCR"
        }
    }

    var iconSystemName: String {
        switch self {
        case .translate: "character.bubble"
        case .explain: "text.magnifyingglass"
        case .explainELI5: "face.smiling"
        case .explainKISS: "bolt"
        case .ask: "sparkles"
        case .copy: "doc.on.doc"
        case .search: "magnifyingglass"
        case .pureOCR: "doc.text.viewfinder"
        }
    }
}

/// Ordered toggleable action entry inside a capsule action list.
struct CapsuleActionItem: Codable, Equatable, Hashable, Identifiable, Sendable {
    let kind: CapsuleActionKind
    var isEnabled: Bool

    var id: CapsuleActionKind { kind }

    init(kind: CapsuleActionKind, isEnabled: Bool = true) {
        self.kind = kind
        self.isEnabled = isEnabled
    }
}

/// Persistent configuration for selection and screenshot floating capsule action lists.
/// Enforces uniqueness across all 6 action kinds and guarantees at least 1 enabled action per mode.
struct CapsuleActionConfig: Codable, Equatable, Hashable, Sendable, Defaults.Serializable {
    static let `default` = CapsuleActionConfig()

    private(set) var selectionActions: [CapsuleActionItem]
    private(set) var screenshotActions: [CapsuleActionItem]

    init(
        selectionActions: [CapsuleActionItem] = CapsuleActionConfig.defaultActions(for: .selection),
        screenshotActions: [CapsuleActionItem] = CapsuleActionConfig.defaultActions(for: .screenshot)
    ) {
        self.selectionActions = Self.normalized(selectionActions, for: .selection)
        self.screenshotActions = Self.normalized(screenshotActions, for: .screenshot)
    }

    static func defaultActions(for mode: CapsuleActionMode) -> [CapsuleActionItem] {
        switch mode {
        case .selection:
            [
                CapsuleActionItem(kind: .translate, isEnabled: true),
                CapsuleActionItem(kind: .explain, isEnabled: true),
                CapsuleActionItem(kind: .ask, isEnabled: true),
                CapsuleActionItem(kind: .copy, isEnabled: true),
                CapsuleActionItem(kind: .explainELI5, isEnabled: false),
                CapsuleActionItem(kind: .explainKISS, isEnabled: false),
                CapsuleActionItem(kind: .search, isEnabled: false),
                CapsuleActionItem(kind: .pureOCR, isEnabled: false),
            ]
        case .screenshot:
            [
                CapsuleActionItem(kind: .translate, isEnabled: true),
                CapsuleActionItem(kind: .explain, isEnabled: true),
                CapsuleActionItem(kind: .ask, isEnabled: true),
                CapsuleActionItem(kind: .pureOCR, isEnabled: true),
                CapsuleActionItem(kind: .explainELI5, isEnabled: false),
                CapsuleActionItem(kind: .explainKISS, isEnabled: false),
                CapsuleActionItem(kind: .copy, isEnabled: false),
                CapsuleActionItem(kind: .search, isEnabled: false),
            ]
        }
    }

    /// Normalize an arbitrary list of action items:
    /// 1. Empty input restores full mode defaults.
    /// 2. Duplicates are removed (keeping the first occurrence).
    /// 3. Any missing `CapsuleActionKind` is appended as disabled in canonical default order.
    /// 4. If 0 items are enabled, the first item is forcibly enabled to uphold the minimum-1 invariant.
    static func normalized(_ items: [CapsuleActionItem], for mode: CapsuleActionMode) -> [CapsuleActionItem] {
        guard !items.isEmpty else {
            return defaultActions(for: mode)
        }

        var seen = Set<CapsuleActionKind>()
        var result: [CapsuleActionItem] = []
        result.reserveCapacity(CapsuleActionKind.allCases.count)

        for item in items where seen.insert(item.kind).inserted {
            result.append(item)
        }

        for fallback in defaultActions(for: mode) where seen.insert(fallback.kind).inserted {
            result.append(CapsuleActionItem(kind: fallback.kind, isEnabled: false))
        }

        if !result.contains(where: \.isEnabled), !result.isEmpty {
            result[0].isEnabled = true
        }

        return result
    }

    func actions(for mode: CapsuleActionMode) -> [CapsuleActionItem] {
        switch mode {
        case .selection: selectionActions
        case .screenshot: screenshotActions
        }
    }

    func enabledActions(for mode: CapsuleActionMode) -> [CapsuleActionItem] {
        actions(for: mode).filter(\.isEnabled)
    }

    func enabledKinds(for mode: CapsuleActionMode) -> [CapsuleActionKind] {
        enabledActions(for: mode).map(\.kind)
    }

    func isEnabled(_ kind: CapsuleActionKind, in mode: CapsuleActionMode) -> Bool {
        actions(for: mode).first(where: { $0.kind == kind })?.isEnabled ?? false
    }

    /// Returns `false` when `kind` is currently the only enabled action in `mode`.
    func canDisable(_ kind: CapsuleActionKind, in mode: CapsuleActionMode) -> Bool {
        let enabled = enabledActions(for: mode)
        guard enabled.contains(where: { $0.kind == kind }) else { return true }
        return enabled.count > 1
    }

    /// Enable or disable `kind` in `mode`.
    /// Returns `false` and leaves state unchanged if disabling would leave 0 enabled actions.
    @discardableResult
    mutating func setEnabled(_ isEnabled: Bool, for kind: CapsuleActionKind, in mode: CapsuleActionMode) -> Bool {
        var list = actions(for: mode)
        guard let index = list.firstIndex(where: { $0.kind == kind }) else { return false }

        if !isEnabled && list[index].isEnabled {
            let enabledCount = list.reduce(into: 0) { count, item in
                if item.isEnabled { count += 1 }
            }
            guard enabledCount > 1 else { return false }
        }

        list[index].isEnabled = isEnabled
        setActions(list, for: mode)
        return true
    }

    /// Toggle `kind` in `mode`. Returns `false` when minimum-1 guard prevents disabling.
    @discardableResult
    mutating func toggle(_ kind: CapsuleActionKind, in mode: CapsuleActionMode) -> Bool {
        let current = isEnabled(kind, in: mode)
        return setEnabled(!current, for: kind, in: mode)
    }

    /// Reorder items using SwiftUI `onMove(fromOffsets:toOffset:)` semantics in pure Foundation.
    mutating func move(in mode: CapsuleActionMode, fromOffsets source: IndexSet, toOffset destination: Int) {
        var list = actions(for: mode)
        let validSource = IndexSet(source.filter { list.indices.contains($0) })
        guard !validSource.isEmpty else { return }

        let clampedDestination = min(max(0, destination), list.count)
        let movingItems = validSource.map { list[$0] }
        let removedBeforeDestination = validSource.count(where: { $0 < clampedDestination })
        let adjustedDestination = clampedDestination - removedBeforeDestination

        for index in validSource.reversed() {
            list.remove(at: index)
        }
        list.insert(contentsOf: movingItems, at: adjustedDestination)
        setActions(list, for: mode)
    }

    /// Move a single item from `sourceIndex` to final index `destinationIndex`.
    @discardableResult
    mutating func move(in mode: CapsuleActionMode, from sourceIndex: Int, to destinationIndex: Int) -> Bool {
        var list = actions(for: mode)
        guard list.indices.contains(sourceIndex), list.indices.contains(destinationIndex) else {
            return false
        }
        guard sourceIndex != destinationIndex else { return true }
        let item = list.remove(at: sourceIndex)
        list.insert(item, at: destinationIndex)
        setActions(list, for: mode)
        return true
    }

    mutating func reset(mode: CapsuleActionMode) {
        setActions(Self.defaultActions(for: mode), for: mode)
    }

    mutating func resetAll() {
        selectionActions = Self.defaultActions(for: .selection)
        screenshotActions = Self.defaultActions(for: .screenshot)
    }

    // MARK: - Defensive Codable

    private enum CodingKeys: String, CodingKey {
        case selectionActions
        case screenshotActions
    }

    private struct LossyActionItem: Decodable {
        let item: CapsuleActionItem?

        private enum CodingKeys: String, CodingKey {
            case kind
            case isEnabled
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            guard let rawKind = try? container.decode(String.self, forKey: .kind),
                  let kind = CapsuleActionKind(rawValue: rawKind)
            else {
                item = nil
                return
            }
            let enabled = (try? container.decode(Bool.self, forKey: .isEnabled)) ?? false
            item = CapsuleActionItem(kind: kind, isEnabled: enabled)
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedSelection = (try? container.decode([LossyActionItem].self, forKey: .selectionActions))?
            .compactMap(\.item) ?? []
        let decodedScreenshot = (try? container.decode([LossyActionItem].self, forKey: .screenshotActions))?
            .compactMap(\.item) ?? []

        self.selectionActions = Self.normalized(decodedSelection, for: .selection)
        self.screenshotActions = Self.normalized(decodedScreenshot, for: .screenshot)
    }

    private mutating func setActions(_ list: [CapsuleActionItem], for mode: CapsuleActionMode) {
        switch mode {
        case .selection: selectionActions = Self.normalized(list, for: .selection)
        case .screenshot: screenshotActions = Self.normalized(list, for: .screenshot)
        }
    }
}
