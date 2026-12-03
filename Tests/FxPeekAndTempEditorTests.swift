import AppKit
import Foundation
import os
import SwiftUI
import Testing
@testable import MoePeekPlus

@Suite("FxPeek Exchange Rate, Math Micro-Data & Temp Editor", .serialized)
struct FxPeekAndTempEditorTests {
    // MARK: - Helpers

    private final class MutableClock: @unchecked Sendable {
        private let lock = OSAllocatedUnfairLock<Date>(initialState: Date())

        init(_ initial: Date) {
            lock.withLock { $0 = initial }
        }

        var now: Date {
            get { lock.withLock { $0 } }
            set { lock.withLock { $0 = newValue } }
        }
    }

    private final class FetchRecorder: @unchecked Sendable {
        private let lock = OSAllocatedUnfairLock<[URL]>(initialState: [])

        func record(_ url: URL) {
            lock.withLock { $0.append(url) }
        }

        var urls: [URL] {
            lock.withLock { $0 }
        }
    }

    @MainActor
    private final class StubPermissions: PermissionChecking {
        var isAccessibilityGranted: Bool = true
        var isScreenRecordingGranted: Bool = true
        func refresh() {}
    }

    private struct StubProvider: TranslationProvider {
        let id: String = "fx-test-stub"
        let displayName: String = "Stub"
        let iconSystemName: String = "globe"
        let isAvailable: Bool = true
        let isConfigured: Bool = true
        let supportsStreaming: Bool = false

        func translateStream(
            _ text: String,
            from sourceLang: String?,
            to targetLang: String
        ) -> AsyncThrowingStream<String, any Error> {
            AsyncThrowingStream { continuation in
                continuation.yield("translated:\(text)")
                continuation.finish()
            }
        }

        @MainActor
        func makeSettingsView() -> AnyView {
            AnyView(EmptyView())
        }
    }

    private func makeIsolatedDefaults() -> (UserDefaults, String) {
        let suiteName = "com.zac.MoePeekPlus.tests.fx.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        return (defaults, suiteName)
    }

    private func makeDate(year: Int, month: Int, day: Int, hour: Int = 10) -> Date {
        let cal: Calendar = {
            var c = Calendar(identifier: .gregorian)
            c.timeZone = TimeZone(identifier: "Asia/Shanghai")!
            return c
        }()
        return cal.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    // MARK: - 1. 35 Currencies & Offline Fallback

    @Test func all35CurrenciesCoveredAndConvertSynchronously() {
        let expectedCodes: Set<String> = [
            "USD", "EUR", "JPY", "GBP", "CNY", "HKD", "TWD", "KRW", "TRY", "EGP",
            "CLP", "PHP", "THB", "SGD", "CAD", "AUD", "RUB", "INR", "BRL", "MXN",
            "VND", "AED", "SAR", "CHF", "SEK", "NOK", "DKK", "NZD", "IDR", "MYR",
            "ZAR", "PLN", "CZK", "ILS", "HUF",
        ]
        #expect(ExchangeRateStore.allCurrencies.count == 35)
        #expect(ExchangeRateStore.validCurrencyCodes == expectedCodes)
        #expect(Set(ExchangeRateStore.fallbackRates.keys) == expectedCodes)

        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = ExchangeRateStore(
            userDefaults: defaults,
            fetcher: { _, _ in throw ExchangeRateSyncError.httpStatus(500) }
        )

        // Verify all 35 currencies parse by strict uppercase ISO code and convert cleanly with zero network
        for code in expectedCodes {
            let input = "100 \(code)"
            let result = LocalMicroDataDetector.detectCurrencyConversion(in: input, rateStore: store)
            #expect(result != nil, "Expected currency \(code) to be detected")
            #expect(result?.sourceCurrency == code)
            if code == "CNY" {
                #expect(result?.targetCurrency == "USD")
                #expect(result?.convertedDisplay.hasPrefix("$") == true)
            } else {
                #expect(result?.targetCurrency == "CNY")
                #expect(result?.convertedDisplay.hasPrefix("¥") == true)
            }
            #expect((result?.convertedAmount ?? 0) > 0)
        }
    }

    // MARK: - 2. Multi-Price Extraction, Deduplication, Order & Cap (4)

    @Test func multiPriceExtractionPreservesOrderDeduplicatesAndCapsAtFour() {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = ExchangeRateStore(userDefaults: defaults)

        let text = "Starter $9.99, Duplicate 9.99 USD, Plus €19,99, Japan JP¥3,000, China 100 RMB, Extra £50"
        let results = LocalMicroDataDetector.detectCurrencyConversions(in: text, maxCount: 4, rateStore: store)

        #expect(results.count == 4)
        #expect(results.map(\.sourceCurrency) == ["USD", "EUR", "JPY", "CNY"])
        #expect(results[0].sourceAmount == 9.99)
        #expect(results[1].sourceAmount == 19.99)
        #expect(results[2].sourceAmount == 3000)
        #expect(results[3].sourceAmount == 100)
        #expect(results[3].targetCurrency == "USD")

        // Compatibility single-result helper returns the first match
        let single = LocalMicroDataDetector.detectCurrencyConversion(in: text, rateStore: store)
        #expect(single == results.first)

        // LocalMicroDataDetector.detect includes all 4 prices for MicroDataCardView rendering
        let microItems = LocalMicroDataDetector.detect(in: text, maxItems: 4, rateStore: store)
        #expect(microItems.count == 4)
        for item in microItems {
            if case .currency = item {
                #expect(item.badgeLabel == "汇率")
                #expect(item.displayValue.contains(" ≈ "))
            } else {
                Issue.record("Expected currency micro-data item, got \(item)")
            }
        }
    }

    // MARK: - 3. US/European Localized Numbers, Full-Width Symbols, Prefixed Symbols & K Suffix

    @Test func localizedNumbersFullWidthPrefixedSymbolsAndKSuffix() {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = ExchangeRateStore(userDefaults: defaults)

        // US thousands + decimals
        let us = LocalMicroDataDetector.detectCurrencyConversion(in: "$1,299.50", rateStore: store)
        #expect(us?.sourceCurrency == "USD")
        #expect(us?.sourceAmount == 1299.5)

        // European dot thousands + comma decimal
        let euroFull = LocalMicroDataDetector.detectCurrencyConversion(in: "1.299,50 €", rateStore: store)
        #expect(euroFull?.sourceCurrency == "EUR")
        #expect(euroFull?.sourceAmount == 1299.5)

        // European comma decimal
        let euroComma = LocalMicroDataDetector.detectCurrencyConversion(in: "€19,99", rateStore: store)
        #expect(euroComma?.sourceCurrency == "EUR")
        #expect(euroComma?.sourceAmount == 19.99)

        // Single-segment dot thousands for Euro-style currencies (EUR / IDR)
        let euroDot = LocalMicroDataDetector.detectCurrencyConversion(in: "1.299 €", rateStore: store)
        #expect(euroDot?.sourceAmount == 1299)
        let idrDot = LocalMicroDataDetector.detectCurrencyConversion(in: "Rp 50.000", rateStore: store)
        #expect(idrDot?.sourceCurrency == "IDR")
        #expect(idrDot?.sourceAmount == 50000)

        // Full-width symbols
        let fwDollar = LocalMicroDataDetector.detectCurrencyConversion(in: "＄29.99", rateStore: store)
        #expect(fwDollar?.sourceCurrency == "USD")
        #expect(fwDollar?.sourceAmount == 29.99)
        let fwYen = LocalMicroDataDetector.detectCurrencyConversion(in: "￥2,900", rateStore: store)
        #expect(fwYen?.sourceCurrency == "JPY")
        #expect(fwYen?.sourceAmount == 2900)

        // Prefixed symbols including A$ / C$ / E£ / CLP$ / HK$ / NT$ / S$ / CA$ / AU$ / NZ$ / MX$ / R$
        #expect(LocalMicroDataDetector.detectCurrencyConversion(in: "A$49.50", rateStore: store)?.sourceCurrency == "AUD")
        #expect(LocalMicroDataDetector.detectCurrencyConversion(in: "C$80", rateStore: store)?.sourceCurrency == "CAD")
        #expect(LocalMicroDataDetector.detectCurrencyConversion(in: "E£ 250", rateStore: store)?.sourceCurrency == "EGP")
        #expect(LocalMicroDataDetector.detectCurrencyConversion(in: "CLP$ 15,000", rateStore: store)?.sourceCurrency == "CLP")
        #expect(LocalMicroDataDetector.detectCurrencyConversion(in: "HK$120", rateStore: store)?.sourceCurrency == "HKD")
        #expect(LocalMicroDataDetector.detectCurrencyConversion(in: "NT$ 599", rateStore: store)?.sourceCurrency == "TWD")
        #expect(LocalMicroDataDetector.detectCurrencyConversion(in: "S$35", rateStore: store)?.sourceCurrency == "SGD")
        #expect(LocalMicroDataDetector.detectCurrencyConversion(in: "NZ$42", rateStore: store)?.sourceCurrency == "NZD")
        #expect(LocalMicroDataDetector.detectCurrencyConversion(in: "MX$199", rateStore: store)?.sourceCurrency == "MXN")
        #expect(LocalMicroDataDetector.detectCurrencyConversion(in: "R$89,90", rateStore: store)?.sourceCurrency == "BRL")

        // Letter/diacritic currency symbols
        #expect(LocalMicroDataDetector.detectCurrencyConversion(in: "RM 45.50", rateStore: store)?.sourceCurrency == "MYR")
        #expect(LocalMicroDataDetector.detectCurrencyConversion(in: "120 zł", rateStore: store)?.sourceCurrency == "PLN")
        #expect(LocalMicroDataDetector.detectCurrencyConversion(in: "350 Kč", rateStore: store)?.sourceCurrency == "CZK")
        #expect(LocalMicroDataDetector.detectCurrencyConversion(in: "2500 Ft", rateStore: store)?.sourceCurrency == "HUF")
        #expect(LocalMicroDataDetector.detectCurrencyConversion(in: "199 kr", rateStore: store)?.sourceCurrency == "SEK")
        #expect(LocalMicroDataDetector.detectCurrencyConversion(in: "R 199.99", rateStore: store)?.sourceCurrency == "ZAR")
        #expect(LocalMicroDataDetector.detectCurrencyConversion(in: "R 45", rateStore: store) == nil)

        // k / K suffix
        let kUSD = LocalMicroDataDetector.detectCurrencyConversion(in: "$2.5k", rateStore: store)
        #expect(kUSD?.sourceCurrency == "USD")
        #expect(kUSD?.sourceAmount == 2500)
        let kEUR = LocalMicroDataDetector.detectCurrencyConversion(in: "1.2K EUR", rateStore: store)
        #expect(kEUR?.sourceCurrency == "EUR")
        #expect(kEUR?.sourceAmount == 1200)

        // Malformed decimal rejection
        #expect(LocalMicroDataDetector.detectCurrencyConversion(in: "$1.2.3", rateStore: store) == nil)
        #expect(LocalMicroDataDetector.detectCurrencyConversion(in: "1.2.3 USD", rateStore: store) == nil)

        // Same-start overlapping candidates must prefer the longer span (e.g., "100欧元" over "100欧", "US$29.99" over "$29.99")
        let fullEuroName = LocalMicroDataDetector.detectCurrencyConversion(in: "100欧元", rateStore: store)
        #expect(fullEuroName?.raw == "100欧元")
        #expect(fullEuroName?.sourceCurrency == "EUR")

        let spacedEuroName = LocalMicroDataDetector.detectCurrencyConversion(in: "100 欧元", rateStore: store)
        #expect(spacedEuroName?.raw == "100 欧元")
        #expect(spacedEuroName?.sourceCurrency == "EUR")

        let prefixedUSD = LocalMicroDataDetector.detectCurrencyConversion(in: "US$29.99", rateStore: store)
        #expect(prefixedUSD?.raw == "US$29.99")
        #expect(prefixedUSD?.sourceCurrency == "USD")

        let prefixedJPY = LocalMicroDataDetector.detectCurrencyConversion(in: "JP¥1,500", rateStore: store)
        #expect(prefixedJPY?.raw == "JP¥1,500")
        #expect(prefixedJPY?.sourceCurrency == "JPY")
    }

    // MARK: - 4. Case-Sensitive ISO Guard, Chinese Postfix Lexical Exclusion & Shell Variable Protection

    @Test func falsePositiveGuardsForISOCodesChineseUnitsAndShellVariables() {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = ExchangeRateStore(userDefaults: defaults)

        // Case-sensitive ISO guards (PHP version, Try 14 days, lowercase rub/usd/php)
        #expect(LocalMicroDataDetector.detectCurrencyConversion(in: "PHP 8.3", rateStore: store) == nil)
        #expect(LocalMicroDataDetector.detectCurrencyConversion(in: "PHP 7.4 release", rateStore: store) == nil)
        #expect(LocalMicroDataDetector.detectCurrencyConversion(in: "Try 14 days free", rateStore: store) == nil)
        #expect(LocalMicroDataDetector.detectCurrencyConversion(in: "TRY 14 DAYS FREE", rateStore: store) == nil)
        #expect(LocalMicroDataDetector.detectCurrencyConversion(in: "rub 2 times", rateStore: store) == nil)
        #expect(LocalMicroDataDetector.detectCurrencyConversion(in: "php 500", rateStore: store) == nil)
        #expect(LocalMicroDataDetector.detectCurrencyConversion(in: "PHP 500", rateStore: store)?.sourceCurrency == "PHP")
        #expect(LocalMicroDataDetector.detectCurrencyConversion(in: "TRY 299.90", rateStore: store)?.sourceCurrency == "TRY")

        // Single-char Chinese postfix units: valid prices
        #expect(LocalMicroDataDetector.detectCurrencyConversion(in: "120元", rateStore: store)?.sourceCurrency == "CNY")
        #expect(LocalMicroDataDetector.detectCurrencyConversion(in: "50块", rateStore: store)?.sourceCurrency == "CNY")
        #expect(LocalMicroDataDetector.detectCurrencyConversion(in: "20刀", rateStore: store)?.sourceCurrency == "USD")
        #expect(LocalMicroDataDetector.detectCurrencyConversion(in: "35欧", rateStore: store)?.sourceCurrency == "EUR")
        #expect(LocalMicroDataDetector.detectCurrencyConversion(in: "80镑", rateStore: store)?.sourceCurrency == "GBP")

        // Single-char Chinese postfix units: lexical exclusions & no prefix matching
        #expect(LocalMicroDataDetector.detectCurrencyConversion(in: "2026元年", rateStore: store) == nil)
        #expect(LocalMicroDataDetector.detectCurrencyConversion(in: "公元200元", rateStore: store) == nil)
        #expect(LocalMicroDataDetector.detectCurrencyConversion(in: "3块砖", rateStore: store) == nil)
        #expect(LocalMicroDataDetector.detectCurrencyConversion(in: "2刀片", rateStore: store) == nil)
        #expect(LocalMicroDataDetector.detectCurrencyConversion(in: "5欧洲国家", rateStore: store) == nil)
        #expect(LocalMicroDataDetector.detectCurrencyConversion(in: "50镑重", rateStore: store) == nil)
        #expect(LocalMicroDataDetector.detectCurrencyConversion(in: "50磅重", rateStore: store) == nil)
        #expect(LocalMicroDataDetector.detectCurrencyConversion(in: "元100", rateStore: store) == nil)
        #expect(LocalMicroDataDetector.detectCurrencyConversion(in: "刀50", rateStore: store) == nil)

        // Shell variable `$1` / `$2` protection
        #expect(LocalMicroDataDetector.detectCurrencyConversion(in: "echo $1", rateStore: store) == nil)
        #expect(LocalMicroDataDetector.detectCurrencyConversion(in: "cp $1 $2", rateStore: store) == nil)
        let mixedShell = LocalMicroDataDetector.detectCurrencyConversions(in: "echo $1 && pay $29.99", rateStore: store)
        #expect(mixedShell.count == 1)
        #expect(mixedShell.first?.sourceAmount == 29.99)
        #expect(LocalMicroDataDetector.detectCurrencyConversion(in: "$5", rateStore: store)?.sourceAmount == 5)

        // English article "a $10" must NOT be eaten as AUD "A$"
        let articleUSD = LocalMicroDataDetector.detectCurrencyConversion(in: "buy a $10 book", rateStore: store)
        #expect(articleUSD?.sourceCurrency == "USD")
        #expect(articleUSD?.sourceAmount == 10)
    }

    // MARK: - 5. Bare `¥` CNY/JPY Smart Disambiguation

    @Test func bareYenDisambiguationCoversExplicitContextAndNumericHeuristics() {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = ExchangeRateStore(userDefaults: defaults)

        // Explicit markers
        #expect(LocalMicroDataDetector.detectCurrencyConversion(in: "JP¥1,500", rateStore: store)?.sourceCurrency == "JPY")
        #expect(LocalMicroDataDetector.detectCurrencyConversion(in: "CN¥1,500", rateStore: store)?.sourceCurrency == "CNY")

        // Japanese kana / pricing words -> JPY even below 1000
        #expect(LocalMicroDataDetector.detectCurrencyConversion(in: "価格 ¥800 税込", rateStore: store)?.sourceCurrency == "JPY")
        #expect(LocalMicroDataDetector.detectCurrencyConversion(in: "カート ¥500", rateStore: store)?.sourceCurrency == "JPY")

        // Chinese shopping words -> CNY even >= 1000
        #expect(LocalMicroDataDetector.detectCurrencyConversion(in: "券后 ¥1280 包邮", rateStore: store)?.sourceCurrency == "CNY")
        #expect(LocalMicroDataDetector.detectCurrencyConversion(in: "到手价 ¥2999 人民币", rateStore: store)?.sourceCurrency == "CNY")

        // Numeric heuristics without surrounding language cues
        #expect(LocalMicroDataDetector.detectCurrencyConversion(in: "¥1,280", rateStore: store)?.sourceCurrency == "JPY")
        #expect(LocalMicroDataDetector.detectCurrencyConversion(in: "¥1000.00", rateStore: store)?.sourceCurrency == "CNY")
        #expect(LocalMicroDataDetector.detectCurrencyConversion(in: "¥99.9", rateStore: store)?.sourceCurrency == "CNY")
        #expect(LocalMicroDataDetector.detectCurrencyConversion(in: "¥500", rateStore: store)?.sourceCurrency == "CNY")
    }

    // MARK: - 6. ExchangeRateStore Daily Cache, Primary/Fallback Degradation & Persistence

    @Test func exchangeRateStoreDailyRefreshFallbackAndPersistence() async throws {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let cal: Calendar = {
            var c = Calendar(identifier: .gregorian)
            c.timeZone = TimeZone(identifier: "Asia/Shanghai")!
            return c
        }()
        let clock = MutableClock(makeDate(year: 2026, month: 12, day: 3, hour: 9))
        let recorder = FetchRecorder()

        let primaryPayload = Data(
            """
            {
              "result": "success",
              "time_last_update_utc": "Thu, 03 Dec 2026 00:00:01 +0000",
              "rates": {
                "USD": 1.0, "CNY": 7.10, "EUR": 0.92, "GBP": 0.78, "JPY": 150.0,
                "HKD": 7.77, "TWD": 32.0, "KRW": 1350.0, "SGD": 1.33, "CAD": 1.38, "AUD": 1.50
              }
            }
            """.utf8
        )

        let store = ExchangeRateStore(
            userDefaults: defaults,
            fetcher: { url, _ in
                recorder.record(url)
                if url == ExchangeRateStore.primaryURL {
                    return primaryPayload
                }
                throw ExchangeRateSyncError.httpStatus(503)
            },
            nowProvider: { clock.now },
            calendarProvider: { cal }
        )

        // First refresh hits primary
        let first = await store.refreshIfNeeded()
        if case let .updated(provider, staleCodes) = first {
            #expect(provider == "open-er-api")
            #expect(!staleCodes.contains("CNY"))
            #expect(!staleCodes.contains("TWD"))
        } else {
            Issue.record("Expected primary update, got \(first)")
        }
        #expect(recorder.urls.count == 1)
        #expect(recorder.urls.first == ExchangeRateStore.primaryURL)
        #expect(store.rate(from: "USD", to: "CNY") == 7.10)

        // Second refresh on the same local calendar day returns `.cachedToday` with ZERO extra fetch
        clock.now = makeDate(year: 2026, month: 12, day: 3, hour: 22)
        let second = await store.refreshIfNeeded()
        #expect(second == .cachedToday)
        #expect(recorder.urls.count == 1)

        // Reloading a new store from the same UserDefaults restores persisted snapshot synchronously
        let reloaded = ExchangeRateStore(
            userDefaults: defaults,
            fetcher: { _, _ in throw ExchangeRateSyncError.httpStatus(500) },
            nowProvider: { clock.now },
            calendarProvider: { cal }
        )
        #expect(reloaded.rate(from: "USD", to: "CNY") == 7.10)
        #expect(reloaded.currentSnapshot().provider == "open-er-api")

        // Next local calendar day: primary fails -> degrades to Frankfurter, preserving TWD/non-ECB rates
        let frankfurterPayload = Data(
            """
            {
              "date": "2026-12-04",
              "rates": {
                "CNY": 7.05, "EUR": 0.91, "GBP": 0.77, "JPY": 149.0, "HKD": 7.76,
                "KRW": 1340.0, "SGD": 1.32, "CAD": 1.37, "AUD": 1.49, "CHF": 0.87
              }
            }
            """.utf8
        )
        clock.now = makeDate(year: 2026, month: 12, day: 4, hour: 8)
        let degradeRecorder = FetchRecorder()
        let fallbackStore = ExchangeRateStore(
            userDefaults: defaults,
            fetcher: { url, _ in
                degradeRecorder.record(url)
                if url == ExchangeRateStore.primaryURL {
                    throw ExchangeRateSyncError.httpStatus(502)
                }
                return frankfurterPayload
            },
            nowProvider: { clock.now },
            calendarProvider: { cal }
        )
        let degraded = await fallbackStore.refreshIfNeeded()
        if case let .updated(provider, staleCodes) = degraded {
            #expect(provider == "frankfurter")
            #expect(staleCodes.contains("TWD"))
            #expect(staleCodes.contains("VND"))
        } else {
            Issue.record("Expected frankfurter fallback update, got \(degraded)")
        }
        #expect(degradeRecorder.urls == [ExchangeRateStore.primaryURL, ExchangeRateStore.fallbackURL])
        #expect(fallbackStore.rate(from: "USD", to: "CNY") == 7.05)
        // Preserved TWD from previous day's primary cache (32.0, not dropped)
        #expect(fallbackStore.currentSnapshot().rates["TWD"] == 32.0)

        // Next day dual failure preserves previous cached snapshot intact
        clock.now = makeDate(year: 2026, month: 12, day: 5, hour: 8)
        let failingStore = ExchangeRateStore(
            userDefaults: defaults,
            fetcher: { _, _ in throw ExchangeRateSyncError.httpStatus(503) },
            nowProvider: { clock.now },
            calendarProvider: { cal }
        )
        let failed = await failingStore.refreshIfNeeded()
        if case .failed = failed {
            #expect(failingStore.rate(from: "USD", to: "CNY") == 7.05)
        } else {
            Issue.record("Expected dual failure, got \(failed)")
        }
    }

    // MARK: - 7. Inline Math Micro-Data Item & Coordinator Integration

    @Test @MainActor func mathResultMicroDataItemAndCoordinatorDetection() {
        let items = LocalMicroDataDetector.detect(in: "128+345*2")
        #expect(items.count == 1)
        if case let .mathResult(expr, formatted) = items.first {
            #expect(expr == "128+345*2")
            #expect(formatted == "818")
            #expect(items[0].badgeLabel == "算式")
            #expect(items[0].iconSystemName == "equal.circle")
            #expect(items[0].displayValue == "128+345*2 = 818")
            #expect(items[0].copyValue == "818")
        } else {
            Issue.record("Expected .mathResult item, got \(String(describing: items.first))")
        }

        // Date strings must not produce mathResult
        let dateItems = LocalMicroDataDetector.detect(in: "2026-12-03")
        #expect(!dateItems.contains(where: { if case .mathResult = $0 { return true }; return false }))

        // Coordinator populates microDataItems for both math and multi-price selections
        let registry = TranslationProviderRegistry(
            providers: [StubProvider()],
            enabledProviderIDs: { ["fx-test-stub"] },
            providerOrder: { ["fx-test-stub"] },
            onDemandProviderIDs: { [] }
        )
        let coordinator = TranslationCoordinator(
            permissionManager: StubPermissions(),
            registry: registry
        )
        coordinator.translate("128+345*2")
        #expect(coordinator.microDataItems.contains(.mathResult(expression: "128+345*2", formattedResult: "818")))

        coordinator.translate("Plan A $19.99 / Plan B €29,99")
        let currencyItems = coordinator.microDataItems.filter {
            if case .currency = $0 { return true }
            return false
        }
        #expect(currencyItems.count == 2)
    }

    // MARK: - 8. TempEditorTransformEngine Pure String Transforms

    @Test func tempEditorNumberedAndBulletListTogglesAndPartialSelection() {
        let sample = "Alpha\n\nBeta\nGamma"

        // Full-text numbered toggle ON -> skips blank line
        let numbered = TempEditorTransformEngine.toggleNumberedList(in: sample)
        #expect(numbered.text == "1. Alpha\n\n2. Beta\n3. Gamma")
        #expect(!numbered.wasRemoved)

        // Full-text numbered toggle OFF -> strips cleanly
        let unnumbered = TempEditorTransformEngine.toggleNumberedList(in: numbered.text)
        #expect(unnumbered.text == sample)
        #expect(unnumbered.wasRemoved)

        // Partial selection numbering: only lines 2-3 ("Beta\nGamma")
        let multi = "Header\nBeta\nGamma\nFooter"
        let nsMulti = multi as NSString
        let partialRange = nsMulti.range(of: "Beta\nGamma")
        let partialNum = TempEditorTransformEngine.toggleNumberedList(in: multi, selectedRange: partialRange)
        #expect(partialNum.text == "Header\n1. Beta\n2. Gamma\nFooter")

        // Toggle OFF on that updated partial selection
        let partialUnnum = TempEditorTransformEngine.toggleNumberedList(in: partialNum.text, selectedRange: partialNum.selectedRange)
        #expect(partialUnnum.text == multi)
        #expect(partialUnnum.wasRemoved)

        // Bullet list toggle ON & OFF
        let bulleted = TempEditorTransformEngine.toggleBulletList(in: sample)
        #expect(bulleted.text == "- Alpha\n\n- Beta\n- Gamma")
        #expect(!bulleted.wasRemoved)
        let unbulleted = TempEditorTransformEngine.toggleBulletList(in: bulleted.text)
        #expect(unbulleted.text == sample)
        #expect(unbulleted.wasRemoved)
    }

    @Test func tempEditorCodeBlockLanguageDetectionToggleAndCleanup() {
        let cases: [(String, String?)] = [
            ("import SwiftUI\nstruct Demo: View { var body: some View { Text(\"Hi\") } }", "swift"),
            ("def greet(name: str) -> str:\n    return f\"hi {name}\"", "python"),
            ("export interface User {\n  id: number;\n  name: string;\n}", "typescript"),
            ("const fetchUser = async (id) => {\n  console.log(id);\n};", "javascript"),
            ("{\"name\":\"MoePeekPlus\",\"count\":35}", "json"),
            ("#!/usr/bin/env bash\necho \"hello\" | grep hello", "bash"),
            ("SELECT id, name FROM users WHERE active = 1;", "sql"),
            ("<div class=\"card\"><p>Hello</p></div>", "html"),
            (".card {\n  display: flex;\n  padding: 12px;\n}", "css"),
            ("这是一段普通的中文备忘录，没有任何代码特征。", nil),
        ]

        for (snippet, expectedLang) in cases {
            let detected = TempEditorTransformEngine.detectCodeLanguage(in: snippet)
            #expect(detected == expectedLang, "Expected \(String(describing: expectedLang)) for snippet: \(snippet)")

            let wrapped = TempEditorTransformEngine.toggleCodeBlock(in: snippet)
            #expect(!wrapped.wasRemoved)
            #expect(wrapped.detectedLanguage == expectedLang)
            let expectedHeader = expectedLang.map { "```\($0)\n" } ?? "```\n"
            #expect(wrapped.text.hasPrefix(expectedHeader))
            #expect(wrapped.text.hasSuffix("\n```"))

            // Toggle again removes fences and restores original inner text
            let unwrapped = TempEditorTransformEngine.toggleCodeBlock(in: wrapped.text)
            #expect(unwrapped.wasRemoved)
            #expect(unwrapped.text == snippet)
        }

        // Whitespace cleanup: CRLF, trailing spaces, extra blank lines, uniform outer indent preserved relative indent
        let messy = "\r\n  \r\n  func demo() {   \r\n    return 1  \r\n  }\r\n\r\n\r\n\r\n  // end  \r\n\r\n"
        let cleaned = TempEditorTransformEngine.cleanupWhitespace(in: messy)
        #expect(cleaned.text == "func demo() {\n  return 1\n}\n\n// end")
    }

    // MARK: - 9. SmartTrailingResolver, TriggerIconController & Popup Scratchpad Wiring

    @Test @MainActor func smartTrailingMultiPriceAndTempEditorEndToEndWiring() {
        // 1. Multi-price resolution puts 1st as primary and 2nd~4th into `.context`
        let multiFXText = "US$10, €20, JP¥3000, £40"
        let fxRes = SmartTrailingResolver.resolve(for: multiFXText, config: .default)
        #expect(fxRes.primary?.title.hasPrefix("≈ ¥") == true)
        let contextItems = fxRes.moreItems.filter { $0.section == .context }
        #expect(contextItems.contains(where: { $0.id == "copy-fx:€20" }))
        #expect(contextItems.contains(where: { $0.id == "copy-fx:JP¥3000" }))
        #expect(contextItems.contains(where: { $0.id == "copy-fx:£40" }))
        #expect(fxRes.moreItems.count <= SmartTrailingResolver.maxMoreItems)

        // 2. `.openTempEditor` appears in `.utilities` section with expected metadata
        let plainRes = SmartTrailingResolver.resolve(for: "需要临时整理的多行文本", config: .default)
        let tempAction = plainRes.moreItems.first(where: { $0.operation == .openTempEditor })
        #expect(tempAction != nil)
        #expect(tempAction?.id == "open-temp-editor")
        #expect(tempAction?.title == "临时编辑")
        #expect(tempAction?.subtitle == "标号 · 代码块 · 整理")
        #expect(tempAction?.iconSystemName == "square.and.pencil")
        #expect(tempAction?.section == .utilities)
        #expect(plainRes.moreItems.count <= SmartTrailingResolver.maxMoreItems)

        // Disabled config or empty text must not emit `.openTempEditor`
        #expect(SmartTrailingResolver.resolve(for: "   ", config: .default).moreItems.isEmpty)
        #expect(SmartTrailingResolver.resolve(for: "hello", config: .disabled).moreItems.isEmpty)

        // 3. TriggerIconController dispatches `.openTempEditor` to `onTempEditorRequested`
        let uniquePB = NSPasteboard.withUniqueName()
        defer { uniquePB.releaseGlobally() }
        var receivedDrafts: [String] = []
        let trigger = TriggerIconController(
            pasteboard: uniquePB,
            suppressWindowOrdering: true,
            capsuleConfigProvider: { .default },
            smartCapsuleConfigProvider: { .default },
            visualThemeProvider: { .capsule },
            onPasteboardWrite: { _ in }
        )
        defer { trigger.dismissSilently() }
        trigger.onTempEditorRequested = { text in
            receivedDrafts.append(text)
        }
        trigger.show(text: "Line A\nLine B", near: NSPoint(x: 300, y: 300), context: .selection)
        let resolvedAction = trigger.viewModel.smartResolution.moreItems.first(where: { $0.operation == .openTempEditor })
        #expect(resolvedAction != nil)
        if let resolvedAction {
            trigger.triggerSmartActionForTesting(resolvedAction)
        }
        #expect(receivedDrafts == ["Line A\nLine B"])

        // 4. TranslationCoordinator + PopupPanelController scratchpad lifecycle (zero history writes)
        let historyDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("MoePeekPlusTempEditorHistory-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: historyDir) }
        let historyFile = historyDir.appendingPathComponent("history.json")
        let historyStore = ActionHistoryStore(fileURL: historyFile)

        let registry = TranslationProviderRegistry(
            providers: [StubProvider()],
            enabledProviderIDs: { ["fx-test-stub"] },
            providerOrder: { ["fx-test-stub"] },
            onDemandProviderIDs: { [] }
        )
        let coordinator = TranslationCoordinator(
            permissionManager: StubPermissions(),
            registry: registry,
            ocrPasteboard: uniquePB,
            historyStore: historyStore
        )
        let panelController = PopupPanelController(
            coordinator: coordinator,
            suppressWindowOrdering: true
        )
        defer { panelController.dismiss() }

        coordinator.prepareTempEditorMode(initialText: "Line A\nLine B")
        panelController.showTempEditorAtCursor()
        #expect(coordinator.isTempEditorMode)
        #expect(coordinator.tempEditorText == "Line A\nLine B")
        #expect(panelController.isVisible)
        #expect(historyStore.records.isEmpty)

        // Transform & copy
        let transformed = TempEditorTransformEngine.toggleNumberedList(in: coordinator.tempEditorText)
        coordinator.tempEditorText = transformed.text
        let copied = coordinator.copyTempEditorText()
        #expect(copied == "1. Line A\n2. Line B")
        #expect(uniquePB.string(forType: .string) == "1. Line A\n2. Line B")
        #expect(historyStore.records.isEmpty)

        // Handoff to translate exits temp mode and triggers regular translation
        let handedOff = coordinator.handoffTempEditorToTranslate()
        #expect(handedOff)
        #expect(!coordinator.isTempEditorMode)
        #expect(coordinator.tempEditorText.isEmpty)
        #expect(coordinator.sourceText == "1. Line A\n2. Line B")
        #expect(coordinator.activeAction == PopupActionSlot.translate)

        // Exit / dismiss clears all temporary state
        coordinator.prepareTempEditorMode(initialText: "ephemeral")
        coordinator.exitTempEditorMode()
        #expect(!coordinator.isTempEditorMode)
        #expect(coordinator.tempEditorText.isEmpty)
    }
}
