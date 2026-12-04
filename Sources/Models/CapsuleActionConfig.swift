import Defaults
import Foundation

/// Trigger mode for customizable floating capsule action sets.
enum CapsuleActionMode: String, CaseIterable, Codable, Equatable, Hashable, Identifiable, Sendable {
    case selection
    case screenshot

    var id: String { rawValue }
}

/// Visual layout theme for the expanded floating trigger menu.
enum TriggerVisualTheme: String, CaseIterable, Codable, Equatable, Hashable, Identifiable, Sendable, Defaults.Serializable {
    case capsule
    case radialWheel

    var id: String { rawValue }

    var title: String {
        switch self {
        case .capsule: String(localized: "胶囊模式")
        case .radialWheel: String(localized: "转盘模式")
        }
    }

    var iconSystemName: String {
        switch self {
        case .capsule: "capsule"
        case .radialWheel: "circle.grid.cross"
        }
    }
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
        case .pureOCR: "OCR"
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

/// Persistent configuration for selection and screenshot floating trigger action lists
/// across both `.capsule` and `.radialWheel` visual themes.
/// Enforces uniqueness across all action kinds and guarantees at least 1 enabled action per mode/theme.
struct CapsuleActionConfig: Codable, Equatable, Hashable, Sendable, Defaults.Serializable {
    static let `default` = CapsuleActionConfig()
    /// Maximum number of user-configurable actions on the radial wheel outer ring
    /// (paired with 1 fixed trailing adaptive-sweep Smart/More sector = 8 sectors max).
    static let maxRadialUserActions = 7

    private(set) var selectionActions: [CapsuleActionItem]
    private(set) var screenshotActions: [CapsuleActionItem]
    private(set) var radialSelectionActions: [CapsuleActionItem]
    private(set) var radialScreenshotActions: [CapsuleActionItem]

    init(
        selectionActions: [CapsuleActionItem] = CapsuleActionConfig.defaultActions(for: .selection),
        screenshotActions: [CapsuleActionItem] = CapsuleActionConfig.defaultActions(for: .screenshot),
        radialSelectionActions: [CapsuleActionItem] = CapsuleActionConfig.defaultRadialActions(for: .selection),
        radialScreenshotActions: [CapsuleActionItem] = CapsuleActionConfig.defaultRadialActions(for: .screenshot)
    ) {
        self.selectionActions = Self.normalized(selectionActions, for: .selection, theme: .capsule)
        self.screenshotActions = Self.normalized(screenshotActions, for: .screenshot, theme: .capsule)
        self.radialSelectionActions = Self.normalized(radialSelectionActions, for: .selection, theme: .radialWheel)
        self.radialScreenshotActions = Self.normalized(radialScreenshotActions, for: .screenshot, theme: .radialWheel)
    }

    static func defaultActions(
        for mode: CapsuleActionMode,
        theme: TriggerVisualTheme = .capsule
    ) -> [CapsuleActionItem] {
        switch theme {
        case .capsule:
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
        case .radialWheel:
            defaultRadialActions(for: mode)
        }
    }

    /// Default 7-action radial wheel presets (`翻译 → 解释(KISS) → …`, max 7 user slots)
    /// paired with 1 fixed trailing adaptive-sweep Smart/More sector (exact 8-direction wheel).
    /// Item 0 (`.translate`) is anchored strictly at `+90°` (6 o'clock straight bottom).
    static func defaultRadialActions(for mode: CapsuleActionMode) -> [CapsuleActionItem] {
        switch mode {
        case .selection:
            [
                CapsuleActionItem(kind: .translate, isEnabled: true),
                CapsuleActionItem(kind: .explainKISS, isEnabled: true),
                CapsuleActionItem(kind: .ask, isEnabled: true),
                CapsuleActionItem(kind: .copy, isEnabled: true),
                CapsuleActionItem(kind: .search, isEnabled: true),
                CapsuleActionItem(kind: .explainELI5, isEnabled: true),
                CapsuleActionItem(kind: .pureOCR, isEnabled: true),
                CapsuleActionItem(kind: .explain, isEnabled: false),
            ]
        case .screenshot:
            [
                CapsuleActionItem(kind: .translate, isEnabled: true),
                CapsuleActionItem(kind: .explainKISS, isEnabled: true),
                CapsuleActionItem(kind: .pureOCR, isEnabled: true),
                CapsuleActionItem(kind: .ask, isEnabled: true),
                CapsuleActionItem(kind: .copy, isEnabled: true),
                CapsuleActionItem(kind: .search, isEnabled: true),
                CapsuleActionItem(kind: .explainELI5, isEnabled: true),
                CapsuleActionItem(kind: .explain, isEnabled: false),
            ]
        }
    }

    /// Normalize an arbitrary list of action items:
    /// 1. Empty input restores full mode/theme defaults.
    /// 2. Duplicates are removed (keeping the first occurrence).
    /// 3. Any missing `CapsuleActionKind` is appended as disabled in canonical default order.
    /// 4. If 0 items are enabled, the first item is forcibly enabled to uphold the minimum-1 invariant.
    /// 5. For `.radialWheel`, enabled count is strictly capped at `maxRadialUserActions` (7),
    ///    cleanly disabling any 8th+ enabled item for backward compatibility with legacy JSON.
    static func normalized(
        _ items: [CapsuleActionItem],
        for mode: CapsuleActionMode,
        theme: TriggerVisualTheme = .capsule
    ) -> [CapsuleActionItem] {
        guard !items.isEmpty else {
            return defaultActions(for: mode, theme: theme)
        }

        var seen = Set<CapsuleActionKind>()
        var result: [CapsuleActionItem] = []
        result.reserveCapacity(CapsuleActionKind.allCases.count)

        for item in items where seen.insert(item.kind).inserted {
            result.append(item)
        }

        for fallback in defaultActions(for: mode, theme: theme) where seen.insert(fallback.kind).inserted {
            result.append(CapsuleActionItem(kind: fallback.kind, isEnabled: false))
        }

        if !result.contains(where: \.isEnabled), !result.isEmpty {
            result[0].isEnabled = true
        }

        if theme == .radialWheel {
            var enabledSoFar = 0
            for idx in result.indices where result[idx].isEnabled {
                if enabledSoFar >= maxRadialUserActions {
                    result[idx].isEnabled = false
                } else {
                    enabledSoFar += 1
                }
            }
        }

        return result
    }

    func actions(for mode: CapsuleActionMode, theme: TriggerVisualTheme = .capsule) -> [CapsuleActionItem] {
        switch (theme, mode) {
        case (.capsule, .selection): selectionActions
        case (.capsule, .screenshot): screenshotActions
        case (.radialWheel, .selection): radialSelectionActions
        case (.radialWheel, .screenshot): radialScreenshotActions
        }
    }

    func enabledActions(for mode: CapsuleActionMode, theme: TriggerVisualTheme = .capsule) -> [CapsuleActionItem] {
        actions(for: mode, theme: theme).filter(\.isEnabled)
    }

    func enabledKinds(for mode: CapsuleActionMode, theme: TriggerVisualTheme = .capsule) -> [CapsuleActionKind] {
        enabledActions(for: mode, theme: theme).map(\.kind)
    }

    func isEnabled(
        _ kind: CapsuleActionKind,
        in mode: CapsuleActionMode,
        theme: TriggerVisualTheme = .capsule
    ) -> Bool {
        actions(for: mode, theme: theme).first(where: { $0.kind == kind })?.isEnabled ?? false
    }

    /// Returns `false` when `kind` is currently the only enabled action in `mode` for `theme`.
    func canDisable(
        _ kind: CapsuleActionKind,
        in mode: CapsuleActionMode,
        theme: TriggerVisualTheme = .capsule
    ) -> Bool {
        let enabled = enabledActions(for: mode, theme: theme)
        guard enabled.contains(where: { $0.kind == kind }) else { return true }
        return enabled.count > 1
    }

    /// Returns `false` for `.radialWheel` when `kind` is currently disabled and enabled count
    /// has already reached `maxRadialUserActions` (7).
    func canEnable(
        _ kind: CapsuleActionKind,
        in mode: CapsuleActionMode,
        theme: TriggerVisualTheme = .capsule
    ) -> Bool {
        if isEnabled(kind, in: mode, theme: theme) {
            return true
        }
        guard theme == .radialWheel else { return true }
        return enabledActions(for: mode, theme: .radialWheel).count < Self.maxRadialUserActions
    }

    /// Enable or disable `kind` in `mode` for `theme`.
    /// Returns `false` and leaves state unchanged if disabling would leave 0 enabled actions,
    /// or if enabling in `.radialWheel` would exceed `maxRadialUserActions` (7).
    @discardableResult
    mutating func setEnabled(
        _ isEnabled: Bool,
        for kind: CapsuleActionKind,
        in mode: CapsuleActionMode,
        theme: TriggerVisualTheme = .capsule
    ) -> Bool {
        var list = actions(for: mode, theme: theme)
        guard let index = list.firstIndex(where: { $0.kind == kind }) else { return false }

        if !isEnabled && list[index].isEnabled {
            let enabledCount = list.reduce(into: 0) { count, item in
                if item.isEnabled { count += 1 }
            }
            guard enabledCount > 1 else { return false }
        } else if isEnabled && !list[index].isEnabled && theme == .radialWheel {
            let enabledCount = list.reduce(into: 0) { count, item in
                if item.isEnabled { count += 1 }
            }
            guard enabledCount < Self.maxRadialUserActions else { return false }
        }

        list[index].isEnabled = isEnabled
        setActions(list, for: mode, theme: theme)
        return true
    }

    /// Toggle `kind` in `mode` for `theme`. Returns `false` when minimum-1 guard prevents disabling.
    @discardableResult
    mutating func toggle(
        _ kind: CapsuleActionKind,
        in mode: CapsuleActionMode,
        theme: TriggerVisualTheme = .capsule
    ) -> Bool {
        let current = isEnabled(kind, in: mode, theme: theme)
        return setEnabled(!current, for: kind, in: mode, theme: theme)
    }

    /// Reorder items using SwiftUI `onMove(fromOffsets:toOffset:)` semantics in pure Foundation.
    mutating func move(
        in mode: CapsuleActionMode,
        theme: TriggerVisualTheme = .capsule,
        fromOffsets source: IndexSet,
        toOffset destination: Int
    ) {
        var list = actions(for: mode, theme: theme)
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
        setActions(list, for: mode, theme: theme)
    }

    /// Move a single item from `sourceIndex` to final index `destinationIndex`.
    @discardableResult
    mutating func move(
        in mode: CapsuleActionMode,
        theme: TriggerVisualTheme = .capsule,
        from sourceIndex: Int,
        to destinationIndex: Int
    ) -> Bool {
        var list = actions(for: mode, theme: theme)
        guard list.indices.contains(sourceIndex), list.indices.contains(destinationIndex) else {
            return false
        }
        guard sourceIndex != destinationIndex else { return true }
        let item = list.remove(at: sourceIndex)
        list.insert(item, at: destinationIndex)
        setActions(list, for: mode, theme: theme)
        return true
    }

    mutating func reset(mode: CapsuleActionMode, theme: TriggerVisualTheme = .capsule) {
        setActions(Self.defaultActions(for: mode, theme: theme), for: mode, theme: theme)
    }

    mutating func resetAll() {
        selectionActions = Self.defaultActions(for: .selection, theme: .capsule)
        screenshotActions = Self.defaultActions(for: .screenshot, theme: .capsule)
        radialSelectionActions = Self.defaultRadialActions(for: .selection)
        radialScreenshotActions = Self.defaultRadialActions(for: .screenshot)
    }

    // MARK: - Defensive Codable

    private enum CodingKeys: String, CodingKey {
        case selectionActions
        case screenshotActions
        case radialSelectionActions
        case radialScreenshotActions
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
        let decodedRadialSelection = (try? container.decodeIfPresent([LossyActionItem].self, forKey: .radialSelectionActions))?
            .compactMap(\.item) ?? []
        let decodedRadialScreenshot = (try? container.decodeIfPresent([LossyActionItem].self, forKey: .radialScreenshotActions))?
            .compactMap(\.item) ?? []

        self.selectionActions = Self.normalized(decodedSelection, for: .selection, theme: .capsule)
        self.screenshotActions = Self.normalized(decodedScreenshot, for: .screenshot, theme: .capsule)
        self.radialSelectionActions = Self.normalized(decodedRadialSelection, for: .selection, theme: .radialWheel)
        self.radialScreenshotActions = Self.normalized(decodedRadialScreenshot, for: .screenshot, theme: .radialWheel)
    }

    private mutating func setActions(
        _ list: [CapsuleActionItem],
        for mode: CapsuleActionMode,
        theme: TriggerVisualTheme = .capsule
    ) {
        switch (theme, mode) {
        case (.capsule, .selection):
            selectionActions = Self.normalized(list, for: .selection, theme: .capsule)
        case (.capsule, .screenshot):
            screenshotActions = Self.normalized(list, for: .screenshot, theme: .capsule)
        case (.radialWheel, .selection):
            radialSelectionActions = Self.normalized(list, for: .selection, theme: .radialWheel)
        case (.radialWheel, .screenshot):
            radialScreenshotActions = Self.normalized(list, for: .screenshot, theme: .radialWheel)
        }
    }
}

// MARK: - Main Popup Top Bar, Explain Multi-Lens Library & OCR Special Actions

/// Built-in explanation lenses available in the main popup's「解释 ▾」split dropdown
/// (supporting both single-click instant switch and multi-select combined analysis).
enum BuiltInExplainLens: String, CaseIterable, Codable, Equatable, Hashable, Identifiable, Sendable {
    case standard
    case eli5
    case kiss
    case feynman
    case firstPrinciples
    case critical
    case actionable

    var id: String { rawValue }

    var title: String {
        switch self {
        case .standard: String(localized: "标准解释")
        case .eli5: String(localized: "ELI5 · 5岁听懂")
        case .kiss: String(localized: "KISS · 极简核心")
        case .feynman: String(localized: "费曼拆解")
        case .firstPrinciples: String(localized: "第一性原理")
        case .critical: String(localized: "批判性挑刺")
        case .actionable: String(localized: "行动清单")
        }
    }

    var shortTitle: String {
        switch self {
        case .standard: String(localized: "标准")
        case .eli5: "ELI5"
        case .kiss: "KISS"
        case .feynman: String(localized: "费曼")
        case .firstPrinciples: String(localized: "第一性")
        case .critical: String(localized: "挑刺")
        case .actionable: String(localized: "行动项")
        }
    }

    var subtitle: String {
        switch self {
        case .standard: String(localized: "核心含义 + 要点拆解")
        case .eli5: String(localized: "生活比喻 + 零术语大白话")
        case .kiss: String(localized: "一句话本质 + 极简要点")
        case .feynman: String(localized: "通俗讲透 + 易错坑 + 1 个反例")
        case .firstPrinciples: String(localized: "拆到底层假设与因果推导")
        case .critical: String(localized: "逻辑漏洞 + 隐含前提 + 反面观点")
        case .actionable: String(localized: "拆出下一步待办与关键节点")
        }
    }

    var iconSystemName: String {
        switch self {
        case .standard: "lightbulb"
        case .eli5: "face.smiling"
        case .kiss: "bolt"
        case .feynman: "graduationcap"
        case .firstPrinciples: "cube.transparent"
        case .critical: "exclamationmark.bubble"
        case .actionable: "checklist"
        }
    }
}

/// User-defined custom explanation lens persisted in `PopupToolbarConfig`.
struct CustomExplainLens: Codable, Equatable, Hashable, Identifiable, Sendable {
    var id: String
    var title: String
    var instruction: String
    var iconSystemName: String
    var isEnabled: Bool

    init(
        id: String = "custom:\(UUID().uuidString)",
        title: String,
        instruction: String,
        iconSystemName: String = "sparkles",
        isEnabled: Bool = true
    ) {
        self.id = id
        self.title = title
        self.instruction = instruction
        self.iconSystemName = iconSystemName
        self.isEnabled = isEnabled
    }
}

/// Unified read-only descriptor representing either a built-in or user custom explain lens.
struct ExplainLensDescriptor: Equatable, Hashable, Identifiable, Sendable {
    let id: String
    let title: String
    let shortTitle: String
    let subtitle: String
    let iconSystemName: String
    let builtIn: BuiltInExplainLens?
    let customInstruction: String?

    init(builtIn: BuiltInExplainLens) {
        self.id = builtIn.id
        self.title = builtIn.title
        self.shortTitle = builtIn.shortTitle
        self.subtitle = builtIn.subtitle
        self.iconSystemName = builtIn.iconSystemName
        self.builtIn = builtIn
        self.customInstruction = nil
    }

    init(custom: CustomExplainLens) {
        let trimmedTitle = custom.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedInst = custom.instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        self.id = custom.id
        self.title = trimmedTitle
        self.shortTitle = String(trimmedTitle.prefix(6))
        self.subtitle = String(trimmedInst.prefix(28))
        self.iconSystemName = custom.iconSystemName
        self.builtIn = nil
        self.customInstruction = trimmedInst
    }
}

/// Dedicated high-value post-processing actions for Screenshot / Pure OCR content.
enum OCRSpecialAction: String, CaseIterable, Codable, Equatable, Hashable, Identifiable, Sendable {
    case tableToMarkdown
    case formulaToLaTeX
    case restoreCode
    case extractReceipt
    case smartReflow

    var id: String { rawValue }

    var title: String {
        switch self {
        case .tableToMarkdown: String(localized: "表格 → Markdown")
        case .formulaToLaTeX: String(localized: "公式 → LaTeX")
        case .restoreCode: String(localized: "代码截图还原")
        case .extractReceipt: String(localized: "提取关键信息")
        case .smartReflow: String(localized: "智能转写")
        }
    }

    var subtitle: String {
        switch self {
        case .tableToMarkdown: String(localized: "还原表格为标准 Markdown / 可粘贴表格")
        case .formulaToLaTeX: String(localized: "提取数学公式为 $ / $$ LaTeX 代码")
        case .restoreCode: String(localized: "修复 OCR 代码缩进与 0/O、1/l 误识")
        case .extractReceipt: String(localized: "抽取通用结论、时间、人物、链接、金额单号与错误要点")
        case .smartReflow: String(localized: "清理 PDF 双栏与碎断行，保留段落与列表结构")
        }
    }

    var iconSystemName: String {
        switch self {
        case .tableToMarkdown: "tablecells"
        case .formulaToLaTeX: "x.squareroot"
        case .restoreCode: "chevron.left.forwardslash.chevron.right"
        case .extractReceipt: "doc.text.magnifyingglass"
        case .smartReflow: "text.alignleft"
        }
    }
}

/// Ordered toggleable tab item for the main popup top bar (`ActionSlotBarView`).
struct PopupToolbarSlotItem: Codable, Equatable, Hashable, Identifiable, Sendable {
    let slot: PopupActionSlot
    var isEnabled: Bool

    var id: PopupActionSlot { slot }

    init(slot: PopupActionSlot, isEnabled: Bool = true) {
        self.slot = slot
        self.isEnabled = isEnabled
    }
}

/// Persistent configuration for the main popup top bar (including Pure OCR),
/// the「解释 ▾」multi-lens split dropdown, custom explain lenses, and OCR special actions.
struct PopupToolbarConfig: Codable, Equatable, Hashable, Sendable, Defaults.Serializable {
    static let `default` = PopupToolbarConfig()
    static let maxMultiSelectLenses = 3
    static let maxCustomExplainLenses = 6

    private(set) var slots: [PopupToolbarSlotItem]
    var showExplainDropdown: Bool
    var showOCRQuickToolsInToolbar: Bool
    var enabledBuiltInLenses: [BuiltInExplainLens]
    var defaultExplainLensID: String
    var customExplainLenses: [CustomExplainLens]
    var enabledOCRActions: [OCRSpecialAction]

    init(
        slots: [PopupToolbarSlotItem] = PopupToolbarConfig.defaultSlots,
        showExplainDropdown: Bool = true,
        showOCRQuickToolsInToolbar: Bool = true,
        enabledBuiltInLenses: [BuiltInExplainLens] = BuiltInExplainLens.allCases,
        defaultExplainLensID: String = BuiltInExplainLens.kiss.id,
        customExplainLenses: [CustomExplainLens] = [],
        enabledOCRActions: [OCRSpecialAction] = OCRSpecialAction.allCases
    ) {
        self.slots = Self.normalizedSlots(slots)
        self.showExplainDropdown = showExplainDropdown
        self.showOCRQuickToolsInToolbar = showOCRQuickToolsInToolbar
        self.enabledBuiltInLenses = enabledBuiltInLenses.isEmpty ? [.kiss] : Self.deduplicated(enabledBuiltInLenses)
        self.customExplainLenses = Array(customExplainLenses.prefix(Self.maxCustomExplainLenses))
        self.defaultExplainLensID = Self.normalizedDefaultLensID(defaultExplainLensID)
        self.enabledOCRActions = Self.deduplicated(enabledOCRActions)
    }

    private static func normalizedDefaultLensID(_ raw: String?) -> String {
        let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? BuiltInExplainLens.kiss.id : trimmed
    }

    static var defaultSlots: [PopupToolbarSlotItem] {
        PopupActionSlot.allCases.map { PopupToolbarSlotItem(slot: $0, isEnabled: true) }
    }

    static func normalizedSlots(_ items: [PopupToolbarSlotItem]) -> [PopupToolbarSlotItem] {
        guard !items.isEmpty else { return defaultSlots }
        var seen = Set<PopupActionSlot>()
        var result: [PopupToolbarSlotItem] = []
        for item in items where seen.insert(item.slot).inserted {
            result.append(item)
        }
        for slot in PopupActionSlot.allCases where seen.insert(slot).inserted {
            result.append(PopupToolbarSlotItem(slot: slot, isEnabled: false))
        }
        if !result.contains(where: \.isEnabled), !result.isEmpty {
            result[0].isEnabled = true
        }
        return result
    }

    private static func deduplicated<T: Hashable>(_ items: [T]) -> [T] {
        var seen = Set<T>()
        return items.filter { seen.insert($0).inserted }
    }

    var enabledSlots: [PopupActionSlot] {
        slots.filter(\.isEnabled).map(\.slot)
    }

    /// Always includes `activeSlot` even if disabled in settings so the current view is never orphaned.
    func visibleSlots(including activeSlot: PopupActionSlot) -> [PopupActionSlot] {
        var visible = enabledSlots
        if !visible.contains(activeSlot) {
            visible.append(activeSlot)
        }
        return visible
    }

    func isSlotEnabled(_ slot: PopupActionSlot) -> Bool {
        slots.first(where: { $0.slot == slot })?.isEnabled ?? false
    }

    func canDisableSlot(_ slot: PopupActionSlot) -> Bool {
        let enabled = enabledSlots
        guard enabled.contains(slot) else { return true }
        return enabled.count > 1
    }

    @discardableResult
    mutating func setSlotEnabled(_ isEnabled: Bool, for slot: PopupActionSlot) -> Bool {
        guard let idx = slots.firstIndex(where: { $0.slot == slot }) else { return false }
        if !isEnabled && slots[idx].isEnabled && enabledSlots.count <= 1 {
            return false
        }
        slots[idx].isEnabled = isEnabled
        slots = Self.normalizedSlots(slots)
        return true
    }

    mutating func moveSlots(fromOffsets source: IndexSet, toOffset destination: Int) {
        var list = slots
        let validSource = IndexSet(source.filter { list.indices.contains($0) })
        guard !validSource.isEmpty else { return }
        let clampedDestination = min(max(destination, 0), list.count)
        let moving = validSource.sorted().map { list[$0] }
        let removedBefore = validSource.filter { $0 < clampedDestination }.count
        for idx in validSource.sorted(by: >) {
            list.remove(at: idx)
        }
        let target = min(max(clampedDestination - removedBefore, 0), list.count)
        list.insert(contentsOf: moving, at: target)
        slots = Self.normalizedSlots(list)
    }

    /// All currently enabled explanation lenses (built-in in canonical order + enabled user custom lenses).
    var availableExplainLenses: [ExplainLensDescriptor] {
        let builtIns = BuiltInExplainLens.allCases
            .filter { enabledBuiltInLenses.contains($0) }
            .map { ExplainLensDescriptor(builtIn: $0) }
        let customs = customExplainLenses
            .filter {
                $0.isEnabled
                    && !$0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    && !$0.instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
            .map { ExplainLensDescriptor(custom: $0) }
        let combined = builtIns + customs
        return combined.isEmpty ? [ExplainLensDescriptor(builtIn: .kiss)] : combined
    }

    /// Resolves an arbitrary list of lens IDs (1...3) into valid descriptors, falling back safely to default lens.
    func resolveLenses(for ids: [String]) -> [ExplainLensDescriptor] {
        let all = availableExplainLenses
        let lookup = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })
        var seen = Set<String>()
        var resolved: [ExplainLensDescriptor] = []
        for id in ids where seen.insert(id).inserted {
            if let desc = lookup[id] {
                resolved.append(desc)
            } else if let builtIn = BuiltInExplainLens(rawValue: id) {
                resolved.append(ExplainLensDescriptor(builtIn: builtIn))
            }
            if resolved.count >= Self.maxMultiSelectLenses { break }
        }
        if !resolved.isEmpty {
            return resolved
        }
        let normalizedDefault = Self.normalizedDefaultLensID(defaultExplainLensID)
        if let def = lookup[normalizedDefault]
            ?? lookup[BuiltInExplainLens.kiss.id]
            ?? all.first
        {
            return [def]
        }
        return [ExplainLensDescriptor(builtIn: .kiss)]
    }

    var effectiveDefaultLensID: String {
        let all = availableExplainLenses
        let normalizedDefault = Self.normalizedDefaultLensID(defaultExplainLensID)
        if all.contains(where: { $0.id == normalizedDefault }) {
            return normalizedDefault
        }
        if all.contains(where: { $0.id == BuiltInExplainLens.kiss.id }) {
            return BuiltInExplainLens.kiss.id
        }
        return all.first?.id ?? BuiltInExplainLens.kiss.id
    }

    func isBuiltInLensEnabled(_ lens: BuiltInExplainLens) -> Bool {
        enabledBuiltInLenses.contains(lens)
    }

    mutating func setBuiltInLens(_ lens: BuiltInExplainLens, enabled: Bool) {
        var next = enabledBuiltInLenses
        if enabled {
            if !next.contains(lens) { next.append(lens) }
        } else {
            next.removeAll { $0 == lens }
            let hasCustomEnabled = customExplainLenses.contains { $0.isEnabled }
            if next.isEmpty && !hasCustomEnabled {
                return
            }
        }
        enabledBuiltInLenses = BuiltInExplainLens.allCases.filter { next.contains($0) }
    }

    func isOCRActionEnabled(_ action: OCRSpecialAction) -> Bool {
        enabledOCRActions.contains(action)
    }

    mutating func setOCRAction(_ action: OCRSpecialAction, enabled: Bool) {
        var next = enabledOCRActions
        if enabled {
            if !next.contains(action) { next.append(action) }
        } else {
            next.removeAll { $0 == action }
        }
        enabledOCRActions = OCRSpecialAction.allCases.filter { next.contains($0) }
    }

    // MARK: - Defensive Codable

    private enum CodingKeys: String, CodingKey {
        case slots, showExplainDropdown, showOCRQuickToolsInToolbar
        case enabledBuiltInLenses, defaultExplainLensID, customExplainLenses, enabledOCRActions
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let rawSlots = (try? c.decode([PopupToolbarSlotItem].self, forKey: .slots)) ?? Self.defaultSlots
        self.slots = Self.normalizedSlots(rawSlots)
        self.showExplainDropdown = (try? c.decodeIfPresent(Bool.self, forKey: .showExplainDropdown)) ?? true
        self.showOCRQuickToolsInToolbar = (try? c.decodeIfPresent(Bool.self, forKey: .showOCRQuickToolsInToolbar)) ?? true
        let rawLenses = (try? c.decodeIfPresent([BuiltInExplainLens].self, forKey: .enabledBuiltInLenses))
            ?? BuiltInExplainLens.allCases
        self.enabledBuiltInLenses = rawLenses.isEmpty ? [.kiss] : Self.deduplicated(rawLenses)
        let rawDefaultLensID = try? c.decodeIfPresent(String.self, forKey: .defaultExplainLensID)
        self.defaultExplainLensID = Self.normalizedDefaultLensID(rawDefaultLensID)
        let rawCustom = (try? c.decodeIfPresent([CustomExplainLens].self, forKey: .customExplainLenses)) ?? []
        self.customExplainLenses = Array(rawCustom.prefix(Self.maxCustomExplainLenses))
        let rawOCR = (try? c.decodeIfPresent([OCRSpecialAction].self, forKey: .enabledOCRActions))
            ?? OCRSpecialAction.allCases
        self.enabledOCRActions = Self.deduplicated(rawOCR)
    }
}
