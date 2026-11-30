import Foundation
import Testing
@testable import MoePeekPlus

@Suite struct LookupURLRouterTests {
    private static var peekScriptURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // Tests/
            .deletingLastPathComponent() // repo root
            .appendingPathComponent("Scripts/peek")
    }

    private func runPeek(arguments: [String]) throws -> (exitCode: Int32, stdout: String, stderr: String) {
        let scriptURL = Self.peekScriptURL
        #expect(FileManager.default.isExecutableFile(atPath: scriptURL.path))

        let process = Process()
        process.executableURL = scriptURL
        process.arguments = arguments

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        try process.run()
        process.waitUntilExit()

        let stdoutData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        let stderrData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
        let stdout = String(decoding: stdoutData, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let stderr = String(decoding: stderrData, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (process.terminationStatus, stdout, stderr)
    }

    @Test func parsesAllSupportedModesAndExtraParams() throws {
        for mode in LookupMode.allCases {
            let url = try #require(
                URL(string: "moepeekplus://lookup?q=hello%20world&mode=\(mode.rawValue)&source=cli")
            )
            let result = LookupURLRouter.parse(url)
            #expect(result == .success(LookupRequest(query: "hello world", mode: mode)))
        }
    }

    @Test func acceptsCaseInsensitiveSchemeHostAndMode() throws {
        let url = try #require(URL(string: "MOEPEEKPLUS://LOOKUP/?q=Swift&mode=TRANSLATE"))
        #expect(LookupURLRouter.parse(url) == .success(LookupRequest(query: "Swift", mode: .translate)))
    }

    @Test func fallsBackToLookupModeWhenMissingOrUnknown() throws {
        let missingMode = try #require(URL(string: "moepeekplus://lookup?q=hello"))
        #expect(LookupURLRouter.parse(missingMode) == .success(LookupRequest(query: "hello", mode: .lookup)))

        let unknownMode = try #require(URL(string: "moepeekplus://lookup?q=hello&mode=unknown_action"))
        #expect(LookupURLRouter.parse(unknownMode) == .success(LookupRequest(query: "hello", mode: .lookup)))

        let emptyMode = try #require(URL(string: "moepeekplus://lookup?q=hello&mode="))
        #expect(LookupURLRouter.parse(emptyMode) == .success(LookupRequest(query: "hello", mode: .lookup)))
    }

    @Test func rejectsInvalidSchemeHostPathAndQueryEdgeCases() throws {
        #expect(
            LookupURLRouter.parse("https://lookup?q=hello")
                == .failure(.invalidScheme("https"))
        )
        #expect(
            LookupURLRouter.parse("mopeekplus://lookup?q=hello")
                == .failure(.invalidScheme("mopeekplus"))
        )
        #expect(
            LookupURLRouter.parse("moepeekplus://settings?q=hello")
                == .failure(.invalidHost("settings"))
        )
        #expect(
            LookupURLRouter.parse("moepeekplus:///lookup?q=hello")
                == .failure(.invalidHost(""))
        )
        #expect(
            LookupURLRouter.parse("moepeekplus://lookup/unexpected?q=hello")
                == .failure(.invalidPath("/unexpected"))
        )
        #expect(
            LookupURLRouter.parse("moepeekplus://lookup?mode=translate")
                == .failure(.missingQuery)
        )
        #expect(
            LookupURLRouter.parse("moepeekplus://lookup?q=%20%20%0A%09")
                == .failure(.emptyQuery)
        )
        #expect(
            LookupURLRouter.parse("moepeekplus://lookup?q=123456", maxQueryLength: 5)
                == .failure(.queryTooLong(length: 6, maxLength: 5))
        )
        #expect(LookupURLRouter.route(try #require(URL(string: "https://lookup?q=hello"))) == nil)
    }

    @Test func makeURLAndParseRoundTripLosslessly() throws {
        let payloads = [
            "ephemeral",
            "hello world with spaces",
            "中英文混合 词组查询",
            "Emoji 🔍🚀✨",
            "special &=?#+% / -._~",
        ]

        for payload in payloads {
            let url = try #require(LookupURLRouter.makeURL(query: payload, mode: .explain))
            #expect(LookupURLRouter.parse(url) == .success(LookupRequest(query: payload, mode: .explain)))
        }

        #expect(LookupURLRouter.makeURL(query: "   ") == nil)
        #expect(LookupURLRouter.makeURL(query: "123456", maxQueryLength: 5) == nil)
    }

    @Test(arguments: [
        (["--dry-run", "ephemeral"], "ephemeral", LookupMode.lookup),
        (["--dry-run", "hello", "world"], "hello world", LookupMode.lookup),
        (["--dry-run", "-m", "translate", "你好 世界"], "你好 世界", LookupMode.translate),
        (["--dry-run", "--mode", "explain", "Emoji 🔍🚀"], "Emoji 🔍🚀", LookupMode.explain),
        (["--dry-run", "--mode=ask", "a&b=c?d#e+f%g"], "a&b=c?d#e+f%g", LookupMode.ask),
        (["--dry-run", "--", "-dash-prefixed"], "-dash-prefixed", LookupMode.lookup),
    ])
    func peekScriptDryRunRoundTripsThroughLookupURLRouter(
        arguments: [String],
        expectedQuery: String,
        expectedMode: LookupMode
    ) throws {
        let result = try runPeek(arguments: arguments)
        #expect(result.exitCode == 0)
        #expect(result.stderr.isEmpty)
        #expect(result.stdout.hasPrefix("moepeekplus://lookup?q="))

        let parsed = LookupURLRouter.parse(result.stdout)
        #expect(parsed == .success(LookupRequest(query: expectedQuery, mode: expectedMode)))
    }

    @Test func peekScriptHelpAndErrorHandling() throws {
        let help = try runPeek(arguments: ["--help"])
        #expect(help.exitCode == 0)
        #expect(help.stdout.contains("Usage: peek"))

        let invalidMode = try runPeek(arguments: ["--dry-run", "-m", "bogus", "hello"])
        #expect(invalidMode.exitCode == 2)
        #expect(invalidMode.stderr.contains("invalid mode"))

        let missingQuery = try runPeek(arguments: ["--dry-run"])
        #expect(missingQuery.exitCode == 1)

        let blankQuery = try runPeek(arguments: ["--dry-run", "   "])
        #expect(blankQuery.exitCode == 1)
    }
}
