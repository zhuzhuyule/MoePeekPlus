import Foundation
import Testing
@testable import MoePeekPlus

@Suite struct SearchEngineConfigTests {
    @Test func defaultsToGooglePreset() {
        let config = SearchEngineConfig.default
        #expect(config.kind == .google)
        #expect(config.activeTemplate == "https://www.google.com/search?q=%s")
        #expect(config.searchURL(for: "swift")?.absoluteString == "https://www.google.com/search?q=swift")
    }

    @Test func buildsURLsForAllBuiltinPresets() {
        #expect(
            SearchEngineConfig.preset(.google).searchURL(for: "hello world")?.absoluteString
                == "https://www.google.com/search?q=hello%20world"
        )
        #expect(
            SearchEngineConfig.preset(.bing).searchURL(for: "hello world")?.absoluteString
                == "https://www.bing.com/search?q=hello%20world"
        )
        #expect(
            SearchEngineConfig.preset(.duckDuckGo).searchURL(for: "hello world")?.absoluteString
                == "https://duckduckgo.com/?q=hello%20world"
        )
        #expect(
            SearchEngineConfig.preset(.baidu).searchURL(for: "你好")?.absoluteString
                == "https://www.baidu.com/s?wd=%E4%BD%A0%E5%A5%BD"
        )
        #expect(SearchEnginePreset.baidu.displayName == "百度")
    }

    @Test func acceptsValidHttpAndHttpsCustomTemplatesCaseInsensitively() {
        let validTemplates = [
            "https://kagi.com/search?q=%s",
            "http://localhost:8080/search?q=%s",
            "HTTPS://Search.Example.com/query?term=%s&lang=zh",
            "HTTP://intranet.local/find/%s",
        ]

        for template in validTemplates {
            #expect(SearchEngineConfig.validateTemplate(template) == .valid)
            #expect(SearchEngineConfig.isValidTemplate(template) == true)
            let url = SearchEngineConfig.custom(template).searchURL(for: "test")
            #expect(url != nil)
        }
    }

    @Test(arguments: [
        "javascript:alert(%s)",
        "JAVASCRIPT:alert(%s)",
        "file:///etc/passwd?q=%s",
        "data:text/html,<script>%s</script>",
        "ftp://example.com/search?q=%s",
        "moepeekplus://lookup?q=%s",
        "/relative/search?q=%s",
        "search?q=%s",
        "//example.com/search?q=%s",
        "https:///search?q=%s",
        "https://example.com/search?q=noplaceholder",
        "https://%s.example.com/search",
        "https://%s@example.com/search",
        "   ",
        "https://example.com/search ?q=%s",
    ])
    func rejectsUnsafeOrMalformedTemplates(template: String) {
        #expect(SearchEngineConfig.isValidTemplate(template) == false)
        #expect(SearchEngineConfig.custom(template).searchURL(for: "swift") == nil)
    }

    @Test func rejectsEmbeddedNewlineAndControlCharsInsideTemplate() {
        #expect(
            SearchEngineConfig.validateTemplate("https://example.com/search?q=%s\r\nX-Injected: 1")
                == .invalid(.containsControlOrWhitespace)
        )
        #expect(
            SearchEngineConfig.validateTemplate("https://example.com/search?q=%s\u{0000}")
                == .invalid(.containsControlOrWhitespace)
        )
    }

    @Test(arguments: [
        "https://example.com/search?q=%s%0d%0aX-Injected:1",
        "https://example.com/search?q=%s%0D",
        "https://example.com/search?q=%s%0a",
        "https://example.com/search?q=%s%0A",
        "https://example.com/search?q=%s%00",
    ])
    func rejectsPercentEncodedControlCharactersInTemplate(template: String) {
        #expect(
            SearchEngineConfig.validateTemplate(template)
                == .invalid(.containsControlOrWhitespace)
        )
        #expect(SearchEngineConfig.custom(template).searchURL(for: "swift") == nil)
    }

    @Test func percentEncodesUnicodeEmojiAndQueryInjectionCharactersLosslessly() throws {
        let query = "中文 🔍 swift &hl=en=1+2#frag?x=3%20"
        let url = try #require(SearchEngineConfig.preset(.google).searchURL(for: query))

        // Verify strict percent-encoding in raw query string
        let rawQuery = try #require(url.query)
        #expect(rawQuery.contains("%E4%B8%AD%E6%96%87"))
        #expect(rawQuery.contains("%F0%9F%94%8D"))
        #expect(rawQuery.contains("%26"))
        #expect(rawQuery.contains("%3D"))
        #expect(rawQuery.contains("%2B"))
        #expect(rawQuery.contains("%23"))
        #expect(rawQuery.contains("%3F"))
        #expect(rawQuery.contains("%25"))

        // Verify zero parameter or fragment injection when parsed back
        let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        #expect(components.fragment == nil)
        #expect(components.queryItems?.count == 1)
        #expect(components.queryItems?.first?.name == "q")
        #expect(components.queryItems?.first?.value == query)
    }

    @Test func returnsNilForBlankQuery() {
        #expect(SearchEngineConfig.preset(.google).searchURL(for: "") == nil)
        #expect(SearchEngineConfig.preset(.google).searchURL(for: "   \n\t ") == nil)
    }

    @Test func codableRoundTripPreservesSelectionAndCustomTemplate() throws {
        let original = SearchEngineConfig(kind: .custom, customTemplate: "https://kagi.com/search?q=%s")
        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(SearchEngineConfig.self, from: data)
        #expect(decoded == original)
    }
}
