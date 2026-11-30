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

    private func runPeek(
        arguments: [String],
        stdinText: String? = nil
    ) throws -> (exitCode: Int32, stdout: String, stderr: String) {
        let scriptURL = Self.peekScriptURL
        #expect(FileManager.default.isExecutableFile(atPath: scriptURL.path))

        let process = Process()
        process.executableURL = scriptURL
        process.arguments = arguments

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        if let stdinText {
            let stdinPipe = Pipe()
            process.standardInput = stdinPipe
            try process.run()
            if let data = stdinText.data(using: .utf8) {
                stdinPipe.fileHandleForWriting.write(data)
            }
            stdinPipe.fileHandleForWriting.closeFile()
        } else {
            let stdinPipe = Pipe()
            process.standardInput = stdinPipe
            try process.run()
            stdinPipe.fileHandleForWriting.closeFile()
        }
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

    @Test func rejectsNullAndControlCharactersInLookupAndTranslateRoutes() throws {
        // Lookup route rejects NUL, BEL, ESC, DEL
        for encoded in ["hello%00world", "hello%07world", "hello%1Bworld", "hello%7Fworld"] {
            #expect(
                LookupURLRouter.parse("moepeekplus://lookup?q=\(encoded)")
                    == .failure(.containsControlCharacters)
            )
            #expect(
                LookupURLRouter.parseTranslate("moepeekplus://translate?text=\(encoded)")
                    == .failure(.containsControlCharacters)
            )
            #expect(
                LookupURLRouter.parseTranslate("mopeekplus://translate?text=\(encoded)")
                    == .failure(.containsControlCharacters)
            )
        }

        // makeURL also rejects NUL / control characters
        #expect(LookupURLRouter.makeURL(query: "hello\u{0000}world") == nil)
        #expect(LookupURLRouter.makeURL(query: "hello\u{001B}world") == nil)

        // Translate route aligns path, length, trim, and mopeekplus legacy alias rules
        #expect(
            LookupURLRouter.parseTranslate("moepeekplus://translate?text=hello%20world")
                == .success("hello world")
        )
        #expect(
            LookupURLRouter.parseTranslate("moepeekplus://translate/?text=%20hello%0Aworld%20")
                == .success("hello\nworld")
        )
        #expect(
            LookupURLRouter.parseTranslate("mopeekplus://translate?text=legacy%20alias")
                == .success("legacy alias")
        )
        #expect(
            LookupURLRouter.parseTranslate("moepeekplus://translate/evil?text=hello")
                == .failure(.invalidPath("/evil"))
        )
        #expect(
            LookupURLRouter.parseTranslate("mopeekplus://translate/evil?text=hello")
                == .failure(.invalidPath("/evil"))
        )
        #expect(
            LookupURLRouter.parseTranslate("moepeekplus://translate?text=%20%0A%09")
                == .failure(.emptyQuery)
        )
        let oversized = String(repeating: "a", count: LookupURLRouter.defaultMaxQueryLength + 1)
        #expect(
            LookupURLRouter.parseTranslate("moepeekplus://translate?text=\(oversized)")
                == .failure(.queryTooLong(length: LookupURLRouter.defaultMaxQueryLength + 1, maxLength: LookupURLRouter.defaultMaxQueryLength))
        )
    }

    @Test func peekScriptReadsPipedStdinAndRejectsBlankStdin() throws {
        let piped = try runPeek(arguments: ["--dry-run"], stdinText: "hello\n")
        #expect(piped.exitCode == 0)
        #expect(piped.stderr.isEmpty)
        #expect(piped.stdout == "moepeekplus://lookup?q=hello&mode=lookup")

        let utf8Piped = try runPeek(arguments: ["--dry-run", "-m", "explain"], stdinText: "你好 世界\n")
        #expect(utf8Piped.exitCode == 0)
        #expect(LookupURLRouter.parse(utf8Piped.stdout) == .success(LookupRequest(query: "你好 世界", mode: .explain)))

        let blankPiped = try runPeek(arguments: ["--dry-run"], stdinText: "   \n")
        #expect(blankPiped.exitCode == 1)
    }
}
