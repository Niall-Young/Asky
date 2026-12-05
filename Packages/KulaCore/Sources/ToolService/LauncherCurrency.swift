import DirectActions

extension ToolService {
    public static func prefetchLauncherCurrency(service: ExchangeRateService) async {
        await service.prefetch()
    }

    /// Pure in-memory launcher exchange-rate read when rates are already warm; never touches disk or blocks.
    public static func cachedLauncherCurrencyResults(_ query: CurrencyQuery,
                                                     preferredTarget: String? = nil,
                                                     service: ExchangeRateService) -> (results: [CurrencyResult], needsRefresh: Bool)? {
        service.cachedConversions(query, preferredTarget: preferredTarget)
    }

    /// All launcher exchange-rate network/cache reads pass through ToolService.
    public static func launcherCurrencyResults(_ query: CurrencyQuery,
                                               preferredTarget: String? = nil,
                                               service: ExchangeRateService) async -> [CurrencyResult] {
        await service.conversions(query, preferredTarget: preferredTarget)
    }
}
