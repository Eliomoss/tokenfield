import XCTest
@testable import TokenfieldCore

final class ThirdPartyPricingAndCurrencyTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testLegacyJPYSettingsAutoMigratesToCustomDisplayCurrencyWhilePreservingLedgerAccounts() throws {
        let legacyJSON = """
        {
          "id": "main",
          "usdRate": 7.1,
          "jpyRate": 0.045,
          "displayCurrency": "JPY",
          "remindHours": 24,
          "handle": ""
        }
        """
        let decoded = try JSONDecoder().decode(AppSettings.self, from: Data(legacyJSON.utf8))
        XCTAssertTrue(decoded.useCustomDisplayCurrency)
        XCTAssertEqual(decoded.customDisplayCurrency?.code, "JPY")
        XCTAssertEqual(decoded.effectiveDisplayCurrency.code, "JPY")
        XCTAssertEqual(decoded.effectiveDisplayCurrency.resolvedSymbol, "JP¥")

        let account = Account(id: 1, name: "JP Plan", provider: "custom", billing: .subscription, monthlyCost: 2000, currency: .jpy)
        let cny = Finance.cny(account.monthlyCost, currency: account.currency, rate: decoded.usdRate, jpyRate: decoded.jpyRate)
        XCTAssertEqual(cny, 90.0, accuracy: 0.0001)
    }

    func testFrankfurterExchangeRateTableDecodingManualOverrideAndFallback() throws {
        let payload = """
        {
          "amount": 1.0,
          "base": "USD",
          "date": "2027-01-14",
          "rates": {
            "CNY": 6.80,
            "EUR": 0.92,
            "GBP": 0.79,
            "JPY": 152.0,
            "KRW": 1380.0
          }
        }
        """
        let table = try ExchangeRateTable.decode(Data(payload.utf8), now: now)
        XCTAssertEqual(table.usdToCNY, 6.80, accuracy: 0.0001)

        var settings = AppSettings(
            usdRate: table.usdToCNY,
            jpyRate: table.jpyToCNY,
            exchangeRatesPerUSD: table.rates,
            customCurrencyRatesPerUSD: ["TWD": 32.5, "EUR": 0.95]
        )
        let eur = Finance.convertFromUSD(10.0, to: DisplayCurrency(code: "EUR", symbol: "€"), settings: settings)
        XCTAssertFalse(eur.isFallbackUSD)
        XCTAssertEqual(eur.amount, 9.5, accuracy: 0.0001)
        XCTAssertEqual(Finance.formatMoney(eur.amount, displayCurrency: eur.currency), "€9.50")

        let krw = Finance.convertFromUSD(10.0, to: DisplayCurrency(code: "KRW", symbol: "₩"), settings: settings)
        XCTAssertEqual(Finance.formatMoney(krw.amount, displayCurrency: krw.currency, grouped: true), "₩13,800")

        settings.customCurrencyRatesPerUSD.removeValue(forKey: "TWD")
        let missing = Finance.convertFromUSD(10.0, to: DisplayCurrency(code: "TWD", symbol: "NT$"), settings: settings)
        XCTAssertTrue(missing.isFallbackUSD)
        XCTAssertEqual(missing.currency.code, "USD")
    }

    func testThirdPartyAgentCostResolverFourTiersAndAIJSON() {
        let settings = AppSettings(usdRate: 7.0)
        let usageWithAll = AgentBridgeReport.DailyUsage(
            date: "2026-12-15",
            totalTokens: 1_000_000,
            requests: 10,
            inputTokens: 800_000,
            cachedTokens: 600_000,
            outputTokens: 200_000,
            model: "deepseek-chat",
            costUSD: 1.23
        )
        let reportWithHint = AgentBridgeReport(
            id: "opencode",
            displayName: "OpenCode",
            updatedAt: now,
            providesSessionStatus: true,
            sessions: [],
            quotaWindows: [],
            dailyUsage: [usageWithAll],
            pricing: .init(model: "bridge-model", inputPerMillion: 5.0, cachedInputPerMillion: 0.5, outputPerMillion: 15.0, currency: "USD")
        )

        let customCfg = ThirdPartyAgentPricingConfig(
            mode: .custom,
            customPricing: .init(inputPerMillion: 10, cachedInputPerMillion: 1, outputPerMillion: 30, currencyCode: "USD"),
            customModelName: "My Custom"
        )
        let tier1 = AgentCostResolver.resolve(usage: usageWithAll, report: reportWithHint, userConfig: customCfg, settings: settings)
        XCTAssertEqual(tier1?.source, .bridgeReportedCost)
        XCTAssertEqual(tier1?.costUSD ?? -1, 1.23, accuracy: 0.0001)

        let usageNoDirect = AgentBridgeReport.DailyUsage(
            date: "2026-12-15",
            totalTokens: 1_000_000,
            requests: 10,
            inputTokens: 800_000,
            cachedTokens: 600_000,
            outputTokens: 200_000,
            model: "deepseek-chat"
        )
        let tier2 = AgentCostResolver.resolve(usage: usageNoDirect, report: reportWithHint, userConfig: customCfg, settings: settings)
        XCTAssertEqual(tier2?.source, .userCustomPricing)
        XCTAssertEqual(tier2?.costUSD ?? -1, 8.60, accuracy: 0.0001)

        let tier3 = AgentCostResolver.resolve(usage: usageNoDirect, report: reportWithHint, userConfig: .auto, settings: settings)
        XCTAssertEqual(tier3?.source, .bridgePricingHint)
        XCTAssertEqual(tier3?.costUSD ?? -1, 4.30, accuracy: 0.0001)

        let parsed = AgentPricingAIPromptHelper.parseAIJSON(#"{"model":"DeepSeek","currency":"CNY","inputPerMillion":2,"cachedInputPerMillion":0.04,"outputPerMillion":8}"#)
        XCTAssertEqual(parsed?.pricing.currencyCode, "CNY")
        XCTAssertNil(AgentPricingAIPromptHelper.parseAIJSON(#"{"inputPerMillion":-1,"outputPerMillion":8}"#))
    }

    func testGitHubCardIndependentCurrencyOverrideAndXMLEscaping() {
        let settings = AppSettings(usdRate: 7.0, displayCurrency: .cny, exchangeRatesPerUSD: ["CNY": 7.0, "EUR": 0.90])
        let customCurrency = DisplayCurrency(code: "EUR", symbol: "€&")
        let records = [GitHubCardDailyRecord(date: "2026-12-15", codex: 100_000, estimatedCostUSD: 10.0)]
        let config = GitHubCardConfig(enabled: true, cardCurrencyChoice: .fixed(customCurrency))
        let opts = config.renderOptions(availableThirdPartyAgents: [], settings: settings)
        let summary = GitHubCardAggregator.summarize(records: records, settings: settings, options: opts, now: now)
        XCTAssertEqual(summary.resolvedDisplayCurrency.code, "EUR")
        XCTAssertEqual(summary.equivalentAPIValue ?? 0, 9.0, accuracy: 0.001)
        let svg = GitHubCardSVGRenderer.renderStatsCard(summary: summary, theme: .light, options: opts)
        XCTAssertTrue(svg.contains("€&amp;9.00"))
    }
}
