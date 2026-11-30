import Foundation

/// The 4 fixed action slots in MoePeekPlus (capsule & main popup top bar).
enum PopupActionSlot: String, CaseIterable, Identifiable, Codable, Sendable, Hashable {
    case translate
    case explain
    case ask
    case pureOCR

    var id: String { rawValue }

    var title: String {
        switch self {
        case .translate: String(localized: "翻译")
        case .explain: String(localized: "解释")
        case .ask: String(localized: "询问")
        case .pureOCR: String(localized: "纯OCR")
        }
    }

    var compactTitle: String {
        switch self {
        case .translate: String(localized: "译")
        case .explain: String(localized: "释")
        case .ask: String(localized: "问")
        case .pureOCR: "OCR"
        }
    }

    var iconSystemName: String {
        switch self {
        case .translate: "globe"
        case .explain: "lightbulb"
        case .ask: "bubble.left.and.text.bubble.right"
        case .pureOCR: "text.viewfinder"
        }
    }

    /// 1-based digit for ⌘1 ~ ⌘4 slot switching.
    var shortcutDigit: Int {
        switch self {
        case .translate: 1
        case .explain: 2
        case .ask: 3
        case .pureOCR: 4
        }
    }

    var shortcutLabel: String {
        "⌘\(shortcutDigit)"
    }

    static func fromShortcutDigit(_ digit: Int) -> PopupActionSlot? {
        switch digit {
        case 1: .translate
        case 2: .explain
        case 3: .ask
        case 4: .pureOCR
        default: nil
        }
    }
}
