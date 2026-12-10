import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Manages currency exchange rates for converting USD-denominated AI model token estimates
/// into user-preferred currencies (GBP, EUR, CNY, JPY, CAD, AUD, NZD, ILS, etc.).
///
/// Rates are sourced from the ExchangeRate-API (open.er-api.com), a free service
/// aggregating data from central banks and market sources. Rates are updated daily
/// and cached locally for 24 hours. Hardcoded fallback rates are used when the
/// network is unavailable (e.g. first launch offline).
public final class CurrencyExchange: @unchecked Sendable {
    public static let shared = CurrencyExchange()

    /// All currency codes supported by the converter.
    public static let supportedCurrencies = CurrencyExchange.currencies.map(\.code)

    public static func pickerLabel(for code: String) -> String? {
        guard let currency = currencies.first(where: { $0.code == code }) else { return nil }
        return "\(currency.code) (\(currency.symbol))"
    }

    /// Picker order, symbols, and offline rates share one catalog.
    /// Hardcoded fallback rates (approximate mid-market rates as of 2025-07).
    /// These are only used when no cached or live rates are available.
    private static let currencies: [(code: String, symbol: String, rate: Double)] = [
        ("USD", "$", 1.0),
        ("GBP", "£", 0.79),
        ("EUR", "€", 0.92),
        ("CZK", "Kč", 21.0),
        ("CNY", "¥", 7.27),
        ("JPY", "¥", 154.0),
        ("KRW", "₩", 1428.90),
        ("CAD", "$", 1.38),
        ("AUD", "$", 1.55),
        ("HKD", "$", 7.80),
        ("TWD", "NT$", 32.30),
        ("SGD", "$", 1.34),
        ("INR", "₹", 84.50),
        ("CHF", "Fr.", 0.80),
        ("AED", "د.إ", 3.6725),
        ("TRY", "₺", 48.5), // Due to high inflation, rate from 2026-09-13.
        // Rates below from open.er-api.com on 2026-09-24.
        ("NZD", "$", 1.761),
        ("SEK", "kr", 9.908),
        ("NOK", "kr", 9.480),
        ("DKK", "kr", 6.554),
        ("PLN", "zł", 3.838),
        ("BRL", "R$", 5.117),
        ("MXN", "$", 17.47),
        ("ZAR", "R", 16.36),
        ("THB", "฿", 33.37),
        ("IDR", "Rp", 17836.0),
        ("VND", "₫", 25962.0),
        ("UAH", "₴", 44.86),
        ("ILS", "₪", 3.109), // Rate from open.er-api.com on 2026-10-19.
    ]
    package typealias DataLoader = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    /// Rate sources, tried in order. The second returns the same JSON shape (ECB reference
    /// currencies only) and is asked only when the first fails.
    package static let rateSources: [(url: URL, timeout: TimeInterval)] = [
        (URL(string: "https://open.er-api.com/v6/latest/USD")!, 60),
        (URL(string: "https://allratestoday.com/api/open/latest/USD")!, 15),
    ]

    private let lock = NSLock()
    private let defaults: UserDefaults
    private let loadData: DataLoader
    private var rates = Dictionary(uniqueKeysWithValues: CurrencyExchange.currencies.map { ($0.code, $0.rate) })
    /// Rates that came from a source, without the built-in ones. This is what gets persisted.
    private var fetchedRates: [String: Double] = [:]
    private var lastFetchTime: Date?

    private static let userDefaultsKey = "CodexBar.CurrencyExchangeRates"
    private static let lastFetchKey = "CodexBar.CurrencyExchangeLastFetch"

    public convenience init() {
        self.init(defaults: .standard)
    }

    /// Loads cached rates from `UserDefaults`.
    package init(
        defaults: UserDefaults,
        loadData: @escaping DataLoader = { try await URLSession.shared.data(for: $0) })
    {
        self.defaults = defaults
        self.loadData = loadData
        if let cached = defaults.dictionary(forKey: Self.userDefaultsKey) as? [String: Double] {
            self.fetchedRates = cached
            self.rates.merge(cached) { _, new in new }
        }
        self.lastFetchTime = defaults.object(forKey: Self.lastFetchKey) as? Date
    }

    /// Converts a USD amount to the specified target currency code.
    /// Returns `nil` when the requested rate is unavailable so callers cannot
    /// accidentally relabel the unchanged amount as the target currency.
    public func convert(usdAmount: Double, to currencyCode: String) -> Double? {
        self.convert(amount: usdAmount, from: "USD", to: currencyCode)
    }

    /// Converts an amount from one currency to another via USD as the pivot.
    /// For example, `convert(amount: 10, from: "GBP", to: "CNY")` converts £10 to yuan.
    /// Returns `nil` when either currency rate is unavailable.
    public func convert(amount: Double, from sourceCurrency: String, to targetCurrency: String) -> Double? {
        let source = sourceCurrency.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let target = targetCurrency.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !source.isEmpty, !target.isEmpty, source != target else { return amount }

        let (sourceRate, targetRate) = self.lock.withLock {
            (source == "USD" ? 1.0 : self.rates[source], target == "USD" ? 1.0 : self.rates[target])
        }

        guard let sourceRate, let targetRate, sourceRate > 0 else { return nil }
        let usdAmount = amount / sourceRate
        return usdAmount * targetRate
    }

    /// Returns the exchange rate for a given currency code relative to USD.
    public func rate(for currencyCode: String) -> Double? {
        let code = currencyCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !code.isEmpty else { return 1.0 }
        return self.lock.withLock { self.rates[code] }
    }

    public static func requiresLiveRates(preferredCurrencyCode: String) -> Bool {
        let code = preferredCurrencyCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        return code != "AUTO" && code != "USD" && Self.supportedCurrencies.contains(code)
    }

    /// Asynchronously fetches latest rates from open.er-api.com (or, if that fails, the second
    /// entry in `rateSources`) if the user selected a non-USD currency and the cache is older
    /// than 24 hours.
    ///
    /// The ExchangeRate-API free tier provides daily-updated rates sourced from central banks
    /// and financial data providers. This is sufficient for cost estimation purposes.
    /// On failure, the previously cached (or hardcoded fallback) rates remain in use.
    public func fetchLatestRatesIfNeeded(preferredCurrencyCode: String) async {
        guard Self.requiresLiveRates(preferredCurrencyCode: preferredCurrencyCode) else { return }
        if let lastFetch = self.lock.withLock({ self.lastFetchTime }), Date().timeIntervalSince(lastFetch) < 86400 {
            return
        }

        for source in Self.rateSources {
            guard let newRates = await self.fetchRates(from: source.url, timeout: source.timeout) else { continue }
            // A source that omits a supported currency must not mark the whole table fresh, or that
            // currency would keep its old rate for 24 hours after the primary source recovers.
            let fetchTime = Self.supportedCurrencies.allSatisfy { newRates[$0] != nil } ? Date() : nil
            // Persist fetched rates only. Storing the built-in table too would let its old values
            // override corrected ones shipped in a later release.
            let fetched = self.lock.withLock {
                self.rates.merge(newRates) { _, new in new }
                self.fetchedRates.merge(newRates) { _, new in new }
                if let fetchTime { self.lastFetchTime = fetchTime }
                return self.fetchedRates
            }

            self.defaults.set(fetched, forKey: Self.userDefaultsKey)
            if let fetchTime { self.defaults.set(fetchTime, forKey: Self.lastFetchKey) }
            return
        }
        // All sources failed: keep using fallback / cached rates.
    }

    private func fetchRates(from url: URL, timeout: TimeInterval) async -> [String: Double]? {
        struct ExchangeResponse: Decodable {
            let result: String
            let rates: [String: Double]?
        }

        guard let (data, response) = try? await self.loadData(URLRequest(url: url, timeoutInterval: timeout)),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let decoded = try? JSONDecoder().decode(ExchangeResponse.self, from: data),
              decoded.result == "success",
              let rates = decoded.rates?.filter({ $0.value.isFinite && $0.value > 0 }),
              rates["EUR"] != nil
        else { return nil }
        return rates
    }
}
