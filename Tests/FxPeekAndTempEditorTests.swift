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

    @Test func multiPriceExtractionPreservesOrderDeduplicatesAndCapsAtFour() throws {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = ExchangeRateStore(userDefaults: defaults)

        let text = "Starter $9.99, Duplicate 9.99 USD, Plus €19,99, Japan JP¥3,000, China 100 RMB, Extra £50"
        let results = LocalMicroDataDetector.detectCurrencyConversions(in: text, maxCount: 4, rateStore: store)

        try #require(results.count == 4)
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

        // Shell variable `$1` / `$2` protection & standalone full-width `＄5` regression (DEF-02)
        #expect(LocalMicroDataDetector.detectCurrencyConversion(in: "echo $1", rateStore: store) == nil)
        #expect(LocalMicroDataDetector.detectCurrencyConversion(in: "awk '{print $2}'", rateStore: store) == nil)
        #expect(LocalMicroDataDetector.detectCurrencyConversion(in: "cp $1 $2", rateStore: store) == nil)
        #expect(LocalMicroDataDetector.detectCurrencyConversion(in: "echo ＄1", rateStore: store) == nil)
        let mixedShell = LocalMicroDataDetector.detectCurrencyConversions(in: "echo $1 && pay $29.99", rateStore: store)
        #expect(mixedShell.count == 1)
        #expect(mixedShell.first?.sourceAmount == 29.99)
        #expect(LocalMicroDataDetector.detectCurrencyConversion(in: "$5", rateStore: store)?.sourceAmount == 5)
        let standaloneFullWidthDollar = LocalMicroDataDetector.detectCurrencyConversion(in: "＄5", rateStore: store)
        #expect(standaloneFullWidthDollar?.sourceCurrency == "USD")
        #expect(standaloneFullWidthDollar?.sourceAmount == 5.0)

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

    // MARK: - 10. QA R1 Regressions (DEF-01 / DEF-03 / DEF-04 / Security Hardening)

    private struct StubOCRProvider: OCRProvider {
        let engineKind: OCREngineKind = .appleVision
        let resultText: String

        func recognize(screenshot _: CapturedScreenshot) async throws -> OCRResult {
            OCRResult(text: resultText, engine: .appleVision, durationMs: 5)
        }
    }

    private enum TestOCRError: LocalizedError {
        case simulatedFailure

        var errorDescription: String? { "Simulated OCR failure" }
    }

    @Test @MainActor func tempEditorModeResetsAcrossAllNonTempPopupEntryPaths() async {
        let permissions = StubPermissions()
        let uniquePB = NSPasteboard.withUniqueName()
        defer { uniquePB.releaseGlobally() }

        let registry = TranslationProviderRegistry(
            providers: [StubProvider()],
            enabledProviderIDs: { ["fx-test-stub"] },
            providerOrder: { ["fx-test-stub"] },
            onDemandProviderIDs: { [] }
        )

        let dummyScreenshot = CapturedScreenshot(
            jpegData: Data([0xFF, 0xD8, 0xFF, 0xD9]),
            pixelWidth: 100,
            pixelHeight: 60,
            imageHash: "stub-hash",
            capturedAt: Date()
        )

        var shouldThrowScreenshot = false
        let coordinator = TranslationCoordinator(
            permissionManager: permissions,
            registry: registry,
            captureOCR: { throw TestOCRError.simulatedFailure },
            captureScreenshot: {
                if shouldThrowScreenshot {
                    throw TestOCRError.simulatedFailure
                }
                return dummyScreenshot
            },
            ocrProvider: StubOCRProvider(resultText: ""),
            ocrPasteboard: uniquePB
        )

        func enterTempEditor() {
            coordinator.prepareTempEditorMode(initialText: "stale temp draft")
            #expect(coordinator.isTempEditorMode)
            #expect(coordinator.tempEditorText == "stale temp draft")
        }

        // 1. restoreFromHistory resets temp editor state
        enterTempEditor()
        let historyRecord = ActionHistoryRecord(
            sourceKind: .selection,
            action: .translate,
            sourceText: "Hello",
            resultText: "你好",
            sourceLang: "en",
            targetLang: "zh-Hans"
        )
        coordinator.restoreFromHistory(historyRecord)
        #expect(!coordinator.isTempEditorMode)
        #expect(coordinator.tempEditorText.isEmpty)

        // 2. performSmartOCR permission-denied branch resets temp editor state
        permissions.isScreenRecordingGranted = false
        enterTempEditor()
        let smartPermDenied = await coordinator.performSmartOCR(silentCopyPreferred: false, applySmartRouting: true)
        #expect(smartPermDenied == .failed)
        #expect(!coordinator.isTempEditorMode)
        #expect(coordinator.tempEditorText.isEmpty)

        // 3. performSmartOCR exception branch resets temp editor state
        permissions.isScreenRecordingGranted = true
        shouldThrowScreenshot = true
        enterTempEditor()
        let smartFailed = await coordinator.performSmartOCR(silentCopyPreferred: false, applySmartRouting: true)
        #expect(smartFailed == .failed)
        #expect(!coordinator.isTempEditorMode)
        #expect(coordinator.tempEditorText.isEmpty)

        // 4. performSmartOCR empty-image (non-.translate VLM guide) branch resets temp editor state
        shouldThrowScreenshot = false
        enterTempEditor()
        let emptyImageOutcome = await coordinator.performSmartOCR(silentCopyPreferred: false, applySmartRouting: true)
        #expect(emptyImageOutcome == .presentEmptyImageGuide)
        #expect(!coordinator.isTempEditorMode)
        #expect(coordinator.tempEditorText.isEmpty)

        // 5. performPureOCR permission-denied, failure, and success branches reset temp editor state
        permissions.isScreenRecordingGranted = false
        enterTempEditor()
        _ = await coordinator.performPureOCR(silentCopyPreferred: false)
        #expect(!coordinator.isTempEditorMode)
        #expect(coordinator.tempEditorText.isEmpty)

        permissions.isScreenRecordingGranted = true
        shouldThrowScreenshot = true
        enterTempEditor()
        _ = await coordinator.performPureOCR(silentCopyPreferred: false)
        #expect(!coordinator.isTempEditorMode)
        #expect(coordinator.tempEditorText.isEmpty)

        shouldThrowScreenshot = false
        let pureTextCoordinator = TranslationCoordinator(
            permissionManager: permissions,
            registry: registry,
            captureScreenshot: { dummyScreenshot },
            ocrProvider: StubOCRProvider(resultText: "Recognized line"),
            ocrPasteboard: uniquePB
        )
        pureTextCoordinator.prepareTempEditorMode(initialText: "stale")
        let pureSuccess = await pureTextCoordinator.performPureOCR(silentCopyPreferred: false)
        #expect(pureSuccess == .presentPopup)
        #expect(!pureTextCoordinator.isTempEditorMode)
        #expect(pureTextCoordinator.tempEditorText.isEmpty)

        // Also verify performSmartOCR non-.translate (.pureOCR landing) resets temp editor state
        pureTextCoordinator.prepareTempEditorMode(initialText: "stale")
        let smartPure = await pureTextCoordinator.performSmartOCR(
            silentCopyPreferred: false,
            applySmartRouting: true,
            landingMode: .pureOCR
        )
        #expect(smartPure == .presentPopup)
        #expect(!pureTextCoordinator.isTempEditorMode)
        #expect(pureTextCoordinator.tempEditorText.isEmpty)

        // 6. translateClipboard() empty-pasteboard early return resets temp editor state
        uniquePB.clearContents()
        enterTempEditor()
        await coordinator.translateClipboard()
        #expect(!coordinator.isTempEditorMode)
        #expect(coordinator.tempEditorText.isEmpty)

        // 7. Empty text translate("") early return resets temp editor state
        enterTempEditor()
        coordinator.translate("")
        #expect(!coordinator.isTempEditorMode)
        #expect(coordinator.tempEditorText.isEmpty)

        // 8. clearLookupQuery() and submitLookupQuery("") reset temp editor state
        enterTempEditor()
        coordinator.clearLookupQuery()
        #expect(!coordinator.isTempEditorMode)
        #expect(coordinator.tempEditorText.isEmpty)

        enterTempEditor()
        coordinator.submitLookupQuery("   ")
        #expect(!coordinator.isTempEditorMode)
        #expect(coordinator.tempEditorText.isEmpty)

        // 9. translateSelection() permission-denied and ocrAndTranslate() error paths reset temp editor state
        permissions.isAccessibilityGranted = false
        enterTempEditor()
        _ = await coordinator.translateSelection()
        #expect(!coordinator.isTempEditorMode)
        #expect(coordinator.tempEditorText.isEmpty)

        permissions.isScreenRecordingGranted = true
        enterTempEditor()
        _ = await coordinator.ocrAndTranslate()
        #expect(!coordinator.isTempEditorMode)
        #expect(coordinator.tempEditorText.isEmpty)
    }

    @Test @MainActor func tempEditorIMECompositionCommitAndStaleTransformGuard() {
        // Part A: Bridge synchronously commits active IME markedText and reads freshest buffer before transform
        let textView = ScratchpadNSTextView(frame: NSRect(x: 0, y: 0, width: 320, height: 180))
        textView.setInitialText("Alpha\n")
        textView.setMarkedText(
            "nihao",
            selectedRange: NSRange(location: 5, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: 0)
        )
        #expect(textView.hasMarkedText())

        let bridge = TempEditorTextViewBridge()
        bridge.textView = textView
        let snapshot = bridge.commitMarkedTextAndSnapshot(
            fallbackText: "Alpha\n",
            fallbackRange: NSRange(location: 6, length: 0)
        )
        #expect(!snapshot.stillComposing)
        #expect(!textView.hasMarkedText())
        #expect(snapshot.text == "Alpha\nnihao")
        let numbered = TempEditorTransformEngine.toggleNumberedList(
            in: snapshot.text,
            selectedRange: snapshot.selectedRange
        )
        #expect(numbered.text == "1. Alpha\n2. nihao")

        // Part B: If updateNSView / applyViewUpdate encounters hasMarkedText(), pending transform is immediately
        // consumed/cleared and never overwrites subsequent committed IME input.
        var boundText = "1. STALE_SNAPSHOT"
        var boundRange = NSRange(location: 0, length: 0)
        var pending: TempEditorProgrammaticTransform? = TempEditorProgrammaticTransform(
            text: "1. STALE_SNAPSHOT",
            selectedRange: NSRange(location: 17, length: 0)
        )

        let textBinding = Binding(get: { boundText }, set: { boundText = $0 })
        let rangeBinding = Binding(get: { boundRange }, set: { boundRange = $0 })
        let pendingBinding = Binding(get: { pending }, set: { pending = $0 })

        let coordinator = TempEditorTextViewCoordinator(text: textBinding, selectedRange: rangeBinding)
        let guardedTV = ScratchpadNSTextView(frame: NSRect(x: 0, y: 0, width: 320, height: 180))
        guardedTV.setInitialText("Hello")
        guardedTV.setMarkedText(
            "shijie",
            selectedRange: NSRange(location: 6, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: 0)
        )
        #expect(guardedTV.hasMarkedText())

        coordinator.applyViewUpdate(
            to: guardedTV,
            expectedText: boundText,
            pendingTransform: pendingBinding,
            deferStateMutation: false
        )
        // Stale request must be cleared immediately and live buffer preserved
        #expect(pending == nil)
        #expect(guardedTV.string == "Helloshijie")
        #expect(boundText == "Helloshijie")

        // User now commits IME text "世界" and a subsequent SwiftUI updateNSView runs
        guardedTV.insertText("世界", replacementRange: guardedTV.markedRange())
        #expect(!guardedTV.hasMarkedText())
        #expect(guardedTV.string == "Hello世界")
        boundText = guardedTV.string

        coordinator.applyViewUpdate(
            to: guardedTV,
            expectedText: boundText,
            pendingTransform: pendingBinding,
            deferStateMutation: false
        )
        #expect(guardedTV.string == "Hello世界")
        #expect(pending == nil)
    }

    @Test func tempEditorCodeBlockTrailingNewlineAndCRLFBlankLineSafety() {
        // 1. Partial selection ending with `\n` (triple-click single line): fence must NOT glue to next line
        let singleLineText = "let x = 1\nnext line"
        let singleLineSel = (singleLineText as NSString).range(of: "let x = 1\n")
        let wrappedSingle = TempEditorTransformEngine.toggleCodeBlock(in: singleLineText, selectedRange: singleLineSel)
        #expect(!wrappedSingle.wasRemoved)
        #expect(wrappedSingle.text == "```\nlet x = 1\n```\nnext line")

        // Unwrapping with updated selection preserves trailing newline so next line stays on its own line
        let unwrappedSingle = TempEditorTransformEngine.toggleCodeBlock(
            in: wrappedSingle.text,
            selectedRange: wrappedSingle.selectedRange
        )
        #expect(unwrappedSingle.wasRemoved)
        #expect(unwrappedSingle.text == singleLineText)

        // Multi-line Swift selection ending with `\n`
        let swiftBlockText = "import SwiftUI\nstruct Demo: View { var body: some View { Text(\"Hi\") } }\nnext line"
        let swiftSel = (swiftBlockText as NSString).range(
            of: "import SwiftUI\nstruct Demo: View { var body: some View { Text(\"Hi\") } }\n"
        )
        let wrappedSwift = TempEditorTransformEngine.toggleCodeBlock(in: swiftBlockText, selectedRange: swiftSel)
        #expect(wrappedSwift.detectedLanguage == "swift")
        #expect(
            wrappedSwift.text
                == "```swift\nimport SwiftUI\nstruct Demo: View { var body: some View { Text(\"Hi\") } }\n```\nnext line"
        )
        let unwrappedSwift = TempEditorTransformEngine.toggleCodeBlock(
            in: wrappedSwift.text,
            selectedRange: wrappedSwift.selectedRange
        )
        #expect(unwrappedSwift.wasRemoved)
        #expect(unwrappedSwift.text == swiftBlockText)

        // 2. CRLF blank lines must NEVER be numbered or bulleted
        let crlfSample = "Alpha\r\n\r\nBeta\r\nGamma"
        let crlfNumbered = TempEditorTransformEngine.toggleNumberedList(in: crlfSample)
        #expect(!crlfNumbered.wasRemoved)
        #expect(crlfNumbered.text == "1. Alpha\n\n2. Beta\n3. Gamma")
        let crlfUnnumbered = TempEditorTransformEngine.toggleNumberedList(in: crlfNumbered.text)
        #expect(crlfUnnumbered.wasRemoved)
        #expect(crlfUnnumbered.text == "Alpha\n\nBeta\nGamma")

        let crlfBulleted = TempEditorTransformEngine.toggleBulletList(in: crlfSample)
        #expect(!crlfBulleted.wasRemoved)
        #expect(crlfBulleted.text == "- Alpha\n\n- Beta\n- Gamma")
        let crlfUnbulleted = TempEditorTransformEngine.toggleBulletList(in: crlfBulleted.text)
        #expect(crlfUnbulleted.wasRemoved)
        #expect(crlfUnbulleted.text == "Alpha\n\nBeta\nGamma")

        // Partial CRLF selection containing a blank line
        let crlfPartial = "Header\r\nBeta\r\n\r\nGamma\r\nFooter"
        let crlfPartialRange = (crlfPartial as NSString).range(of: "Beta\r\n\r\nGamma\r\n")
        let crlfPartialNumbered = TempEditorTransformEngine.toggleNumberedList(
            in: crlfPartial,
            selectedRange: crlfPartialRange
        )
        #expect(crlfPartialNumbered.text == "Header\r\n1. Beta\n\n2. Gamma\r\nFooter")
    }

    @Test func tempEditorLanguageDetectionTruncatesLargeInputsSafely() {
        // UTF-8 prefix truncation respects 8 KB byte cap and multi-byte character boundaries
        let cjkBlob = String(repeating: "中文测试字符", count: 1_000) // 18,000 UTF-8 bytes
        let truncated = TempEditorTransformEngine.truncateUTF8Prefix(
            cjkBlob,
            maxBytes: TempEditorTransformEngine.maxLanguageDetectionUTF8Bytes
        )
        #expect(truncated.utf8.count <= TempEditorTransformEngine.maxLanguageDetectionUTF8Bytes)
        #expect(truncated.utf8.count >= TempEditorTransformEngine.maxLanguageDetectionUTF8Bytes - 3)

        // > 16 KB Swift file is still recognized accurately via its first 8 KB
        let largeSwift = "import SwiftUI\nstruct BigCard: View { var body: some View { Text(\"OK\") } }\n"
            + String(repeating: "// filler line for large input stress test\n", count: 450)
        #expect(largeSwift.utf8.count > 16_384)
        #expect(TempEditorTransformEngine.detectCodeLanguage(in: largeSwift) == "swift")

        // > 16 KB plain prose with Swift markers only AFTER the 8 KB scan boundary is NOT scanned past 8 KB
        let proseThenLateCode = String(repeating: "plain text line without code tokens\n", count: 260) // > 9 KB
            + "\nimport SwiftUI\nstruct LateOnly: View { var body: some View { EmptyView() } }\n"
        #expect(proseThenLateCode.utf8.count > 9_000)
        #expect(TempEditorTransformEngine.detectCodeLanguage(in: proseThenLateCode) == nil)
    }

    @Test func exchangeRateStoreRejectsOversizedPayloadAndFallsBackSafely() async {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let cal: Calendar = {
            var c = Calendar(identifier: .gregorian)
            c.timeZone = TimeZone(identifier: "Asia/Shanghai")!
            return c
        }()
        let clock = MutableClock(makeDate(year: 2026, month: 12, day: 4, hour: 9))

        // Build > 256 KB valid-looking JSON payload
        let oversizedPadding = String(repeating: " ", count: ExchangeRateStore.maxResponseBytes + 1_024)
        let oversizedPayload = Data("{\"result\":\"success\",\"rates\":{\"USD\":1.0}\(oversizedPadding)}".utf8)
        #expect(oversizedPayload.count > ExchangeRateStore.maxResponseBytes)

        let validFallbackPayload = Data(
            """
            {
              "date": "2026-12-04",
              "rates": {
                "CNY": 7.08, "EUR": 0.91, "GBP": 0.77, "JPY": 149.5, "HKD": 7.76,
                "KRW": 1345.0, "SGD": 1.32, "CAD": 1.37, "AUD": 1.49, "CHF": 0.87
              }
            }
            """.utf8
        )

        // Case 1: Primary exceeds 256 KB -> rejected before decoding and safely falls back to Frankfurter
        let recorder = FetchRecorder()
        let fallbackStore = ExchangeRateStore(
            userDefaults: defaults,
            fetcher: { url, _ in
                recorder.record(url)
                if url == ExchangeRateStore.primaryURL {
                    return oversizedPayload
                }
                return validFallbackPayload
            },
            nowProvider: { clock.now },
            calendarProvider: { cal }
        )
        let degraded = await fallbackStore.refreshIfNeeded(force: true)
        if case let .updated(provider, _) = degraded {
            #expect(provider == "frankfurter")
        } else {
            Issue.record("Expected frankfurter fallback after oversized primary payload, got \(degraded)")
        }
        #expect(recorder.urls == [ExchangeRateStore.primaryURL, ExchangeRateStore.fallbackURL])
        #expect(fallbackStore.rate(from: "USD", to: "CNY") == 7.08)

        // Case 2: Both primary and fallback exceed 256 KB -> fails cleanly and preserves existing cached rate
        let bothOversizedStore = ExchangeRateStore(
            userDefaults: defaults,
            fetcher: { _, _ in oversizedPayload },
            nowProvider: { clock.now },
            calendarProvider: { cal }
        )
        let failed = await bothOversizedStore.refreshIfNeeded(force: true)
        if case let .failed(reason) = failed {
            #expect(reason.contains("\(ExchangeRateStore.maxResponseBytes)"))
            #expect(bothOversizedStore.rate(from: "USD", to: "CNY") == 7.08)
        } else {
            Issue.record("Expected failure when both providers return oversized payloads, got \(failed)")
        }
    }

    // MARK: - 11. OCR Currency Misread (`も` → `TRY`), `TL`, Addresses, 5-Category Coexistence & PureOCR Live Refresh

    @Test func ocrMisreadLiraMoAndTLDetectionWithJapaneseGuards() throws {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = ExchangeRateStore(userDefaults: defaults)

        // OCR misread `₺` as `も` with European number format
        let tryEuro = try #require(
            LocalMicroDataDetector.detectCurrencyConversion(in: "も7.499,99", rateStore: store)
        )
        #expect(tryEuro.sourceCurrency == "TRY")
        #expect(tryEuro.sourceAmount == 7499.99)
        #expect(tryEuro.targetCurrency == "CNY")
        #expect(tryEuro.convertedDisplay.hasPrefix("¥"))
        #expect(tryEuro.references.map(\.currencyCode) == ["USD", "EUR"])

        let tryWithZh = try #require(
            LocalMicroDataDetector.detectCurrencyConversion(in: "も7.499,99 土耳其货币", rateStore: store)
        )
        #expect(tryWithZh.sourceCurrency == "TRY")
        #expect(tryWithZh.sourceAmount == 7499.99)

        let trySpaced = try #require(
            LocalMicroDataDetector.detectCurrencyConversion(in: "も 120", rateStore: store)
        )
        #expect(trySpaced.sourceCurrency == "TRY")
        #expect(trySpaced.sourceAmount == 120)

        // Strict Japanese anti-false-positive guards
        let jpSentence = LocalMicroDataDetector.detectCurrencyConversions(in: "私も100円", rateStore: store)
        #expect(jpSentence.count == 1)
        #expect(jpSentence.first?.sourceCurrency == "JPY")
        #expect(jpSentence.first?.sourceAmount == 100)

        #expect(LocalMicroDataDetector.detectCurrencyConversion(in: "これも500", rateStore: store) == nil)
        #expect(LocalMicroDataDetector.detectCurrencyConversion(in: "私も500", rateStore: store) == nil)
        #expect(LocalMicroDataDetector.detectCurrencyConversion(in: "今日も1000", rateStore: store) == nil)

        // Turkish Lira `TL` prefix & postfix coverage (case-sensitive)
        let tlAfter = try #require(
            LocalMicroDataDetector.detectCurrencyConversion(in: "7.499,99 TL", rateStore: store)
        )
        #expect(tlAfter.sourceCurrency == "TRY")
        #expect(tlAfter.sourceAmount == 7499.99)

        let tlBefore = try #require(
            LocalMicroDataDetector.detectCurrencyConversion(in: "TL 500", rateStore: store)
        )
        #expect(tlBefore.sourceCurrency == "TRY")
        #expect(tlBefore.sourceAmount == 500)

        #expect(LocalMicroDataDetector.detectCurrencyConversion(in: "tl 500", rateStore: store) == nil)
    }

    @Test func localAddressDetectionAndAppleMapsURL() throws {
        let enText = "Office: 1 Apple Park Way, Cupertino, CA 95014"
        let enItems = LocalMicroDataDetector.detect(in: enText)
        let enAddr = enItems.first {
            if case .address = $0 { return true }
            return false
        }
        try #require(enAddr != nil, "Expected English address to be detected")
        #expect(enAddr?.badgeLabel == "地址")
        #expect(enAddr?.iconSystemName == "mappin.and.ellipse")
        if case let .address(_, normalized) = enAddr {
            #expect(normalized.contains("Apple Park"))
            let mapsURL = LocalMicroDataDetector.appleMapsURL(for: normalized)
            #expect(mapsURL?.scheme == "http")
            #expect(mapsURL?.host == "maps.apple.com")
            #expect(mapsURL?.absoluteString.contains("q=") == true)
        }

        // Chinese address detection & safe URL encoding
        let zhText = "收货地址：北京市朝阳区建国门外大街1号"
        let zhItems = LocalMicroDataDetector.detect(in: zhText)
        let zhAddr = zhItems.first {
            if case .address = $0 { return true }
            return false
        }
        try #require(zhAddr != nil, "Expected Chinese address to be detected")
        if case let .address(_, normalized) = zhAddr {
            #expect(normalized.contains("北京市朝阳区建国门外大街1号"))
            let mapsURL = LocalMicroDataDetector.appleMapsURL(for: normalized)
            #expect(mapsURL != nil)
        }

        // Additional structured Chinese address variants (locale-independent fallback)
        let zhVariants = [
            "请寄到广东省深圳市南山区科技园南区高新南一道9号A座502室",
            "上海市浦东新区世纪大道100号环球金融中心",
            "海淀区中关村大街15号"
        ]
        for sample in zhVariants {
            let detected = LocalMicroDataDetector.detectAddresses(in: sample)
            #expect(!detected.isEmpty, "Expected Chinese address to be detected in: \(sample)")
            #expect(detected.count == 1, "Expected deduplicated single address in: \(sample)")
        }

        // Short noise & ordinary Chinese sentences must not produce false-positive addresses
        let noiseSamples = [
            "hello world 123",
            "今天去市区买菜，顺便买3斤苹果",
            "上海市中心很好玩",
            "我在朝阳区工作3年了"
        ]
        for noise in noiseSamples {
            let noiseItems = LocalMicroDataDetector.detect(in: noise)
            #expect(
                !noiseItems.contains(where: { if case .address = $0 { return true }; return false }),
                "Unexpected address false positive for: \(noise)"
            )
        }
    }

    @Test func fiveCoreMicroDataCategoriesCoexistWithoutTruncation() {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = ExchangeRateStore(userDefaults: defaults)

        let mixedOCRText = """
        价格：も7.499,99 和 $19.99
        官网：https://example.com/item?utm_source=ocr&id=42
        文档：https://docs.apple.com/swift
        目录：/Users/zac/Documents/invoices/receipt.pdf
        计算：128 + 345 * 2
        地址：1 Apple Park Way, Cupertino, CA 95014
        """

        let items = LocalMicroDataDetector.detect(in: mixedOCRText, rateStore: store)
        #expect(items.count > 4)
        #expect(items.count <= 8)

        let hasURL = items.contains { if case .url = $0 { return true }; return false }
        let hasFilePath = items.contains { if case .filePath = $0 { return true }; return false }
        let hasMath = items.contains { if case .mathResult = $0 { return true }; return false }
        let hasCurrency = items.contains {
            if case let .currency(_, src, _, _, refs) = $0 {
                return src == "TRY" && !refs.isEmpty
            }
            return false
        }
        let hasAddress = items.contains { if case .address = $0 { return true }; return false }

        #expect(hasURL, "Expected .url in mixed micro-data output")
        #expect(hasFilePath, "Expected .filePath in mixed micro-data output")
        #expect(hasMath, "Expected .mathResult in mixed micro-data output")
        #expect(hasCurrency, "Expected .currency (TRY with references) in mixed micro-data output")
        #expect(hasAddress, "Expected .address in mixed micro-data output")
    }

    @Test @MainActor func pureOCRLiveMicroDataRefreshOnEditAndSelection() {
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

        // 1. Editing PureOCR text immediately updates microDataItems
        coordinator.updatePureOCRText("价格：も7.499,99\n官网：https://example.com/order")
        #expect(coordinator.microDataItems.contains {
            if case let .currency(_, src, _, _, _) = $0 { return src == "TRY" }
            return false
        })
        #expect(coordinator.microDataItems.contains {
            if case .url = $0 { return true }
            return false
        })

        // 2. Selecting a subset prioritizes microDataItems from the selection
        coordinator.pureOCRSelectedText = "128 + 345 * 2"
        #expect(coordinator.microDataItems == [.mathResult(expression: "128 + 345 * 2", formattedResult: "818")])

        // 3. Clearing selection restores full PureOCR text microDataItems
        coordinator.pureOCRSelectedText = ""
        #expect(coordinator.microDataItems.contains {
            if case let .currency(_, src, _, _, _) = $0 { return src == "TRY" }
            return false
        })
        #expect(coordinator.microDataItems.contains {
            if case .url = $0 { return true }
            return false
        })

        // 4. Clearing OCR text clears microDataItems
        coordinator.updatePureOCRText("   ")
        #expect(coordinator.microDataItems.isEmpty)
    }
}
