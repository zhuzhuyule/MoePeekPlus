import Foundation
import os

/// Currency metadata aligned with FxPeek's 35-currency catalog (no Emoji flags — symbols & Chinese names only).
struct ExchangeCurrencyMetadata: Equatable, Hashable, Sendable {
    let code: String
    let symbol: String
    let name: String
    let decimals: Int
    let zhAliases: [String]
    let zhUnitPostfix: [String]
}

/// Immutable snapshot of USD-based exchange rates (USD = 1.0) covering all 35 currencies.
struct ExchangeRateSnapshot: Codable, Equatable, Sendable {
    let date: String
    let rates: [String: Double]
    let fetchedAt: Date?
    let fetchedDay: String?
    let provider: String
    let staleCodes: [String]

    static let fallback = ExchangeRateSnapshot(
        date: ExchangeRateStore.fallbackDate,
        rates: ExchangeRateStore.fallbackRates,
        fetchedAt: nil,
        fetchedDay: nil,
        provider: "fallback",
        staleCodes: []
    )
}

enum ExchangeRateRefreshOutcome: Equatable, Sendable {
    case cachedToday
    case updated(provider: String, staleCodes: [String])
    case failed(reason: String)
}

/// Thread-safe `UserDefaults` wrapper for Swift 6 strict concurrency (`UserDefaults` is documented thread-safe).
private final class UserDefaultsSendableBox: @unchecked Sendable {
    let defaults: UserDefaults

    init(_ defaults: UserDefaults) {
        self.defaults = defaults
    }
}

/// Zero-latency synchronous reader + once-per-local-day background exchange rate cache aligned with FxPeek.
///
/// - Synchronous reads (`currentSnapshot()`, `rate(from:to:)`, `convert(_:from:to:)`) NEVER touch the network
///   and execute in < 1ms from an `OSAllocatedUnfairLock`-guarded in-memory snapshot seeded from `UserDefaults`
///   or the bundled 35-currency offline fallback table.
/// - Background refresh tries `open.er-api.com` (35/35 coverage) first, then falls back to `api.frankfurter.dev`
///   while preserving non-ECB currencies from previous cache / fallback and marking them in `staleCodes`.
final class ExchangeRateStore: Sendable {
    typealias DataFetcher = @Sendable (URL, TimeInterval) async throws -> Data

    static let shared = ExchangeRateStore()

    static let primaryURL = URL(string: "https://open.er-api.com/v6/latest/USD")!
    static let fallbackURL = URL(string: "https://api.frankfurter.dev/v1/latest?from=USD")!
    static let requestTimeout: TimeInterval = 8.0
    static let maxResponseBytes: Int = 256 * 1024
    static let defaultStorageKey = "moepeekplus.fx.exchangeRateSnapshot.v1"

    /// Complete 35-currency metadata dictionary aligned with FxPeek `shared/currencies.js`.
    static let allCurrencies: [ExchangeCurrencyMetadata] = [
        .init(code: "USD", symbol: "$", name: "美元", decimals: 2, zhAliases: ["美元", "美金", "美刀", "美圆"], zhUnitPostfix: ["刀"]),
        .init(code: "EUR", symbol: "€", name: "欧元", decimals: 2, zhAliases: ["欧元", "欧圆"], zhUnitPostfix: ["欧"]),
        .init(code: "JPY", symbol: "JP¥", name: "日元", decimals: 0, zhAliases: ["日元", "日币", "日圆"], zhUnitPostfix: ["円"]),
        .init(code: "GBP", symbol: "£", name: "英镑", decimals: 2, zhAliases: ["英镑"], zhUnitPostfix: ["镑"]),
        .init(code: "CNY", symbol: "CN¥", name: "人民币", decimals: 2, zhAliases: ["人民币", "人名币", "RMB"], zhUnitPostfix: []),
        .init(code: "HKD", symbol: "HK$", name: "港币", decimals: 2, zhAliases: ["港币", "港元"], zhUnitPostfix: []),
        .init(code: "TWD", symbol: "NT$", name: "新台币", decimals: 2, zhAliases: ["新台币", "台币"], zhUnitPostfix: []),
        .init(code: "KRW", symbol: "₩", name: "韩元", decimals: 0, zhAliases: ["韩元", "韩币"], zhUnitPostfix: []),
        .init(code: "TRY", symbol: "₺", name: "土耳其里拉", decimals: 2, zhAliases: ["土耳其里拉", "里拉"], zhUnitPostfix: []),
        .init(code: "EGP", symbol: "E£", name: "埃及镑", decimals: 2, zhAliases: ["埃及镑"], zhUnitPostfix: []),
        .init(code: "CLP", symbol: "CLP$", name: "智利比索", decimals: 0, zhAliases: ["智利比索"], zhUnitPostfix: []),
        .init(code: "PHP", symbol: "₱", name: "菲律宾比索", decimals: 2, zhAliases: ["菲律宾比索"], zhUnitPostfix: []),
        .init(code: "THB", symbol: "฿", name: "泰铢", decimals: 2, zhAliases: ["泰铢"], zhUnitPostfix: []),
        .init(code: "SGD", symbol: "S$", name: "新加坡元", decimals: 2, zhAliases: ["新加坡元", "新币"], zhUnitPostfix: []),
        .init(code: "CAD", symbol: "CA$", name: "加元", decimals: 2, zhAliases: ["加元", "加拿大元"], zhUnitPostfix: []),
        .init(code: "AUD", symbol: "AU$", name: "澳元", decimals: 2, zhAliases: ["澳元", "澳大利亚元"], zhUnitPostfix: []),
        .init(code: "RUB", symbol: "₽", name: "俄罗斯卢布", decimals: 2, zhAliases: ["俄罗斯卢布", "卢布"], zhUnitPostfix: []),
        .init(code: "INR", symbol: "₹", name: "印度卢比", decimals: 2, zhAliases: ["印度卢比", "卢比"], zhUnitPostfix: []),
        .init(code: "BRL", symbol: "R$", name: "巴西雷亚尔", decimals: 2, zhAliases: ["巴西雷亚尔", "雷亚尔"], zhUnitPostfix: []),
        .init(code: "MXN", symbol: "MX$", name: "墨西哥比索", decimals: 2, zhAliases: ["墨西哥比索"], zhUnitPostfix: []),
        .init(code: "VND", symbol: "₫", name: "越南盾", decimals: 0, zhAliases: ["越南盾"], zhUnitPostfix: []),
        .init(code: "AED", symbol: "AED", name: "阿联酋迪拉姆", decimals: 2, zhAliases: ["阿联酋迪拉姆", "迪拉姆"], zhUnitPostfix: []),
        .init(code: "SAR", symbol: "SAR", name: "沙特里亚尔", decimals: 2, zhAliases: ["沙特里亚尔"], zhUnitPostfix: []),
        .init(code: "CHF", symbol: "CHF", name: "瑞士法郎", decimals: 2, zhAliases: ["瑞士法郎", "法郎"], zhUnitPostfix: []),
        .init(code: "SEK", symbol: "kr", name: "瑞典克朗", decimals: 2, zhAliases: ["瑞典克朗"], zhUnitPostfix: []),
        .init(code: "NOK", symbol: "kr", name: "挪威克朗", decimals: 2, zhAliases: ["挪威克朗"], zhUnitPostfix: []),
        .init(code: "DKK", symbol: "kr", name: "丹麦克朗", decimals: 2, zhAliases: ["丹麦克朗"], zhUnitPostfix: []),
        .init(code: "NZD", symbol: "NZ$", name: "新西兰元", decimals: 2, zhAliases: ["新西兰元", "纽币"], zhUnitPostfix: []),
        .init(code: "IDR", symbol: "Rp", name: "印尼卢比", decimals: 2, zhAliases: ["印尼卢比"], zhUnitPostfix: []),
        .init(code: "MYR", symbol: "RM", name: "马来西亚林吉特", decimals: 2, zhAliases: ["马来西亚林吉特", "林吉特", "令吉", "马币"], zhUnitPostfix: []),
        .init(code: "ZAR", symbol: "R", name: "南非兰特", decimals: 2, zhAliases: ["南非兰特", "兰特"], zhUnitPostfix: []),
        .init(code: "PLN", symbol: "zł", name: "波兰兹罗提", decimals: 2, zhAliases: ["波兰兹罗提"], zhUnitPostfix: []),
        .init(code: "CZK", symbol: "Kč", name: "捷克克朗", decimals: 2, zhAliases: ["捷克克朗"], zhUnitPostfix: []),
        .init(code: "ILS", symbol: "₪", name: "以色列新谢克尔", decimals: 2, zhAliases: ["以色列新谢克尔"], zhUnitPostfix: []),
        .init(code: "HUF", symbol: "Ft", name: "匈牙利福林", decimals: 2, zhAliases: ["匈牙利福林"], zhUnitPostfix: []),
    ]

    static let currencyByCode: [String: ExchangeCurrencyMetadata] = Dictionary(
        uniqueKeysWithValues: allCurrencies.map { ($0.code, $0) }
    )

    static let validCurrencyCodes: Set<String> = Set(allCurrencies.map(\.code))

    /// Bundled offline baseline rates (1 USD = rate) aligned with FxPeek `FALLBACK.rates`.
    static let fallbackDate = "2026-11-20"
    static let fallbackRates: [String: Double] = [
        "USD": 1.0,
        "CNY": 7.24,
        "EUR": 0.95,
        "GBP": 0.79,
        "JPY": 154.5,
        "HKD": 7.78,
        "TRY": 34.5,
        "EGP": 49.6,
        "CLP": 975.0,
        "PHP": 58.8,
        "THB": 34.8,
        "KRW": 1390.0,
        "SGD": 1.34,
        "CAD": 1.40,
        "AUD": 1.54,
        "BRL": 5.75,
        "INR": 84.4,
        "RUB": 100.0,
        "MXN": 20.3,
        "CHF": 0.88,
        "SEK": 11.0,
        "NOK": 11.0,
        "DKK": 7.1,
        "NZD": 1.70,
        "PLN": 4.1,
        "ZAR": 18.1,
        "TWD": 32.5,
        "VND": 25400.0,
        "AED": 3.67,
        "SAR": 3.75,
        "IDR": 15900.0,
        "MYR": 4.45,
        "CZK": 24.2,
        "ILS": 3.70,
        "HUF": 388.0,
    ]

    private struct LockState {
        var snapshot: ExchangeRateSnapshot
        var inFlightTask: Task<ExchangeRateRefreshOutcome, Never>?
    }

    private let state: OSAllocatedUnfairLock<LockState>
    private let defaultsBox: UserDefaultsSendableBox
    private let storageKey: String
    private let fetcher: DataFetcher
    private let nowProvider: @Sendable () -> Date
    private let calendarProvider: @Sendable () -> Calendar

    init(
        userDefaults: UserDefaults = .standard,
        storageKey: String = ExchangeRateStore.defaultStorageKey,
        fetcher: DataFetcher? = nil,
        nowProvider: @escaping @Sendable () -> Date = { Date() },
        calendarProvider: @escaping @Sendable () -> Calendar = { .current }
    ) {
        self.defaultsBox = UserDefaultsSendableBox(userDefaults)
        self.storageKey = storageKey
        self.fetcher = fetcher ?? Self.defaultFetchData
        self.nowProvider = nowProvider
        self.calendarProvider = calendarProvider

        let loaded = Self.loadPersistedSnapshot(from: userDefaults, key: storageKey) ?? .fallback
        self.state = OSAllocatedUnfairLock(initialState: LockState(snapshot: loaded, inFlightTask: nil))
    }

    // MARK: - Zero-Latency Synchronous Reads (< 1ms, Never Network)

    func currentSnapshot() -> ExchangeRateSnapshot {
        state.withLock { $0.snapshot }
    }

    static func isValidCurrency(_ code: String) -> Bool {
        validCurrencyCodes.contains(code)
    }

    func rate(from sourceCode: String, to targetCode: String) -> Double? {
        let src = sourceCode == "RMB" ? "CNY" : sourceCode
        let dst = targetCode == "RMB" ? "CNY" : targetCode
        guard Self.isValidCurrency(src), Self.isValidCurrency(dst) else { return nil }
        if src == dst { return 1.0 }
        let rates = currentSnapshot().rates
        guard let rFrom = rates[src] ?? Self.fallbackRates[src],
              let rTo = rates[dst] ?? Self.fallbackRates[dst],
              rFrom.isFinite, rFrom > 0, rTo.isFinite, rTo > 0
        else { return nil }
        return rTo / rFrom
    }

    func convert(_ amount: Double, from sourceCode: String, to targetCode: String) -> Double? {
        guard amount.isFinite, amount >= 0, let fxRate = rate(from: sourceCode, to: targetCode) else {
            return nil
        }
        return amount * fxRate
    }

    // MARK: - Daily Silent Refresh (Primary -> Fallback -> Preserve Previous / Offline Fallback)

    /// Fires a non-blocking utility background refresh (safe to invoke from `AppDelegate` startup).
    func triggerBackgroundRefreshIfNeeded() {
        Task.detached(priority: .utility) { [self] in
            _ = await self.refreshIfNeeded(force: false)
        }
    }

    /// Refreshes rates at most once per local calendar day unless `force == true`.
    /// Concurrent callers share a single in-flight network request.
    @discardableResult
    func refreshIfNeeded(force: Bool = false) async -> ExchangeRateRefreshOutcome {
        let now = nowProvider()
        let calendar = calendarProvider()

        enum Decision {
            case alreadyFresh
            case join(Task<ExchangeRateRefreshOutcome, Never>)
            case start(Task<ExchangeRateRefreshOutcome, Never>)
        }

        let decision: Decision = state.withLock { s in
            if !force && Self.isValidForToday(s.snapshot, now: now, calendar: calendar) {
                return .alreadyFresh
            }
            if let existing = s.inFlightTask {
                return .join(existing)
            }
            let previousRates = s.snapshot.rates
            let task = Task<ExchangeRateRefreshOutcome, Never> { [self] in
                await self.performNetworkSync(previousRates: previousRates, now: now, calendar: calendar)
            }
            s.inFlightTask = task
            return .start(task)
        }

        switch decision {
        case .alreadyFresh:
            return .cachedToday
        case let .join(task):
            return await task.value
        case let .start(task):
            let outcome = await task.value
            state.withLock { s in
                s.inFlightTask = nil
            }
            return outcome
        }
    }

    // MARK: - Cache Validation & Merging Helpers

    static func localDayKey(for date: Date, calendar: Calendar = .current) -> String {
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        let y = comps.year ?? 1970
        let m = comps.month ?? 1
        let d = comps.day ?? 1
        return String(format: "%04d-%02d-%02d", y, m, d)
    }

    static func isUsableRates(_ rates: [String: Double]) -> Bool {
        guard let usd = rates["USD"], abs(usd - 1.0) < 1e-9 else { return false }
        let validCount = rates.values.reduce(into: 0) { count, value in
            if value.isFinite && value > 0 {
                count += 1
            }
        }
        return validCount >= 10
    }

    static func isValidForToday(
        _ snapshot: ExchangeRateSnapshot,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> Bool {
        guard snapshot.provider != "fallback", Self.isUsableRates(snapshot.rates) else {
            return false
        }
        let today = localDayKey(for: now, calendar: calendar)
        if let fetchedDay = snapshot.fetchedDay, !fetchedDay.isEmpty {
            return fetchedDay == today
        }
        if let fetchedAt = snapshot.fetchedAt {
            return localDayKey(for: fetchedAt, calendar: calendar) == today
        }
        return false
    }

    static func mergeRates(
        incoming: [String: Double],
        previous: [String: Double]?,
        fallback: [String: Double] = fallbackRates
    ) -> (rates: [String: Double], staleCodes: [String]) {
        var merged = fallback
        if let previous {
            for (code, value) in previous where validCurrencyCodes.contains(code) && value.isFinite && value > 0 {
                merged[code] = value
            }
        }
        for (code, value) in incoming where validCurrencyCodes.contains(code) && value.isFinite && value > 0 {
            merged[code] = value
        }
        merged["USD"] = 1.0

        var staleCodes: [String] = []
        for meta in allCurrencies where meta.code != "USD" {
            if let v = incoming[meta.code], v.isFinite && v > 0 {
                continue
            }
            staleCodes.append(meta.code)
        }
        return (merged, staleCodes)
    }

    // MARK: - Private Network & Persistence

    private struct PrimaryAPIResponse: Decodable {
        let result: String?
        let timeLastUpdateUTC: String?
        let rates: [String: Double]?

        private enum CodingKeys: String, CodingKey {
            case result
            case timeLastUpdateUTC = "time_last_update_utc"
            case rates
        }
    }

    private struct FallbackAPIResponse: Decodable {
        let date: String?
        let rates: [String: Double]?
    }

    private func performNetworkSync(
        previousRates: [String: Double],
        now: Date,
        calendar: Calendar
    ) async -> ExchangeRateRefreshOutcome {
        let todayKey = Self.localDayKey(for: now, calendar: calendar)
        var primaryErrorMessage: String?

        // 1. Primary: open.er-api.com (full 35-currency coverage)
        do {
            let data = try await fetcher(Self.primaryURL, Self.requestTimeout)
            guard data.count <= Self.maxResponseBytes else {
                throw ExchangeRateSyncError.payloadTooLarge
            }
            let decoded = try JSONDecoder().decode(PrimaryAPIResponse.self, from: data)
            if decoded.result?.lowercased() == "error" {
                throw ExchangeRateSyncError.badPayload("Primary API returned error")
            }
            guard var incoming = decoded.rates else {
                throw ExchangeRateSyncError.badPayload("Primary API missing rates")
            }
            incoming["USD"] = 1.0
            guard Self.isUsableRates(incoming) else {
                throw ExchangeRateSyncError.badPayload("Primary API insufficient rates")
            }

            let merged = Self.mergeRates(incoming: incoming, previous: previousRates)
            let dateStr = Self.extractPrimaryDate(decoded.timeLastUpdateUTC, fallbackDay: todayKey, calendar: calendar)
            let snapshot = ExchangeRateSnapshot(
                date: dateStr,
                rates: merged.rates,
                fetchedAt: now,
                fetchedDay: todayKey,
                provider: "open-er-api",
                staleCodes: merged.staleCodes
            )
            commit(snapshot)
            return .updated(provider: snapshot.provider, staleCodes: snapshot.staleCodes)
        } catch {
            primaryErrorMessage = error.localizedDescription
        }

        // 2. Fallback: api.frankfurter.dev (preserves non-ECB currencies from previous / offline fallback)
        do {
            let data = try await fetcher(Self.fallbackURL, Self.requestTimeout)
            guard data.count <= Self.maxResponseBytes else {
                throw ExchangeRateSyncError.payloadTooLarge
            }
            let decoded = try JSONDecoder().decode(FallbackAPIResponse.self, from: data)
            guard var incoming = decoded.rates else {
                throw ExchangeRateSyncError.badPayload("Fallback API missing rates")
            }
            incoming["USD"] = 1.0
            guard Self.isUsableRates(incoming) else {
                throw ExchangeRateSyncError.badPayload("Fallback API insufficient rates")
            }

            let merged = Self.mergeRates(incoming: incoming, previous: previousRates)
            let snapshot = ExchangeRateSnapshot(
                date: (decoded.date?.isEmpty == false) ? decoded.date! : todayKey,
                rates: merged.rates,
                fetchedAt: now,
                fetchedDay: todayKey,
                provider: "frankfurter",
                staleCodes: merged.staleCodes
            )
            commit(snapshot)
            return .updated(provider: snapshot.provider, staleCodes: snapshot.staleCodes)
        } catch {
            let combined = [primaryErrorMessage, error.localizedDescription]
                .compactMap { $0 }
                .joined(separator: "; ")
            return .failed(reason: combined)
        }
    }

    private func commit(_ snapshot: ExchangeRateSnapshot) {
        state.withLock { s in
            s.snapshot = snapshot
        }
        if let encoded = try? JSONEncoder().encode(snapshot) {
            defaultsBox.defaults.set(encoded, forKey: storageKey)
        }
    }

    private static func loadPersistedSnapshot(from defaults: UserDefaults, key: String) -> ExchangeRateSnapshot? {
        guard let data = defaults.data(forKey: key),
              let decoded = try? JSONDecoder().decode(ExchangeRateSnapshot.self, from: data),
              isUsableRates(decoded.rates)
        else {
            return nil
        }
        // Always ensure all 35 currencies exist in the loaded snapshot (self-healing).
        let healed = mergeRates(incoming: decoded.rates, previous: nil)
        return ExchangeRateSnapshot(
            date: decoded.date,
            rates: healed.rates,
            fetchedAt: decoded.fetchedAt,
            fetchedDay: decoded.fetchedDay,
            provider: decoded.provider,
            staleCodes: decoded.staleCodes
        )
    }

    private static func extractPrimaryDate(
        _ rawUTC: String?,
        fallbackDay: String,
        calendar: Calendar
    ) -> String {
        guard let rawUTC, !rawUTC.isEmpty else { return fallbackDay }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss Z"
        if let parsed = formatter.date(from: rawUTC) {
            return localDayKey(for: parsed, calendar: calendar)
        }
        return fallbackDay
    }

    private static let defaultFetchData: DataFetcher = { url, timeout in
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw ExchangeRateSyncError.httpStatus(http.statusCode)
        }
        guard data.count <= ExchangeRateStore.maxResponseBytes else {
            throw ExchangeRateSyncError.payloadTooLarge
        }
        return data
    }
}

enum ExchangeRateSyncError: LocalizedError, Equatable, Sendable {
    case httpStatus(Int)
    case payloadTooLarge
    case badPayload(String)

    var errorDescription: String? {
        switch self {
        case let .httpStatus(code):
            return "HTTP \(code)"
        case .payloadTooLarge:
            return "Response payload exceeds \(ExchangeRateStore.maxResponseBytes) bytes"
        case let .badPayload(message):
            return message
        }
    }
}
