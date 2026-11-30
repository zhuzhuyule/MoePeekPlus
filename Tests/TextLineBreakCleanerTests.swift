import Testing
@testable import MoePeekPlus

@Suite("P1-4 TextLineBreakCleaner Deterministic Rules")
struct TextLineBreakCleanerTests {
    @Test func joinsChineseLinesWithoutExtraSpaces() {
        let input = "这是一段从PDF截取的\n中文测试文本，需要\n智能去除硬换行。"
        let expected = "这是一段从PDF截取的中文测试文本，需要智能去除硬换行。"
        #expect(TextLineBreakCleaner.clean(input) == expected)
    }

    @Test func joinsEnglishLinesWithSingleSpaceAndDehyphenates() {
        let input = "This is a long para-\ngraph wrapped across\nmultiple lines."
        let expected = "This is a long paragraph wrapped across multiple lines."
        #expect(TextLineBreakCleaner.clean(input) == expected)
    }

    @Test func preservesParagraphBreaks() {
        let input = "第一段第一行\n第一段第二行\n\n第二段第一行\n第二段第二行"
        let expected = "第一段第一行第一段第二行\n\n第二段第一行第二段第二行"
        #expect(TextLineBreakCleaner.clean(input) == expected)
    }

    @Test func preservesListHeadingAndTableStructures() {
        let input = """
        # 标题
        - 列表项一
        • 列表项二
        * 列表项三
        1. 有序条目
        | ColA | ColB |
        | 1 | 2 |
        """
        let cleaned = TextLineBreakCleaner.clean(input)
        #expect(cleaned.contains("# 标题\n- 列表项一"))
        #expect(cleaned.contains("- 列表项一\n• 列表项二"))
        #expect(cleaned.contains("• 列表项二\n* 列表项三"))
        #expect(cleaned.contains("* 列表项三\n1. 有序条目"))
        #expect(cleaned.contains("| ColA | ColB |\n| 1 | 2 |"))
    }

    @Test func normalizesCRLF() {
        let input = "Hello\r\nworld\r\n\r\nSecond\r\nline"
        #expect(TextLineBreakCleaner.clean(input) == "Hello world\n\nSecond line")
    }
}
