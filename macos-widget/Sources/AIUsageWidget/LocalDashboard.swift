import Foundation

enum WidgetLanguage: String, CaseIterable {
    case en, ja, zh

    var name: String { text("English", "日本語", "简体中文") }
    var timeZoneID: String { text("Asia/Tokyo", "Asia/Tokyo", "Asia/Shanghai") }
    var localeID: String { text("en_US", "ja_JP", "zh_CN") }

    func text(_ english: String, _ japanese: String, _ chinese: String) -> String {
        switch self {
        case .en: english
        case .ja: japanese
        case .zh: chinese
        }
    }
}

enum Provider: String, CaseIterable, Identifiable {
    case claude, gpt, antigravity

    var id: String { rawValue }

    var name: String {
        switch self {
        case .claude: "Claude"
        case .gpt: "OpenAI / Codex"
        case .antigravity: "Google Antigravity"
        }
    }
}

struct ProviderValues<Value: Decodable>: Decodable {
    let claude: Value?
    let gpt: Value?
    let antigravity: Value?

    subscript(provider: Provider) -> Value? {
        switch provider {
        case .claude: claude
        case .gpt: gpt
        case .antigravity: antigravity
        }
    }
}

struct UsageValue: Decodable {
    let costUsd: Double?
    let turns: Int?
    let totalTokens: Int?
}

struct ModelUsage: Decodable {
    let platform: String?
    let model: String?
    let billingSource: String?
    let isExternalApi: Bool?
    let totalTokens: Int?
}

struct SubscriptionUsage {
    let totalTokens: Int?
    let topModel: String?
}

struct TodayStats: Decodable {
    let combined: UsageValue?
    let claude: UsageValue?
    let gpt: UsageValue?
    let antigravity: UsageValue?
    let models: [ModelUsage]?

    subscript(provider: Provider) -> UsageValue? {
        switch provider {
        case .claude: claude
        case .gpt: gpt
        case .antigravity: antigravity
        }
    }
}

struct QuotaWindow: Decodable {
    let available: Bool?
    let nativeRemainingPct: Double?
    let remainingPercentage: Double?
    let usedPercentage: Double?
    let resetsAt: String?
    let resetSource: String?
    let syncedAt: String?
    let costUsd: Double?

    var hasNoOfficialWindow: Bool { available == false || resetSource == "unavailable" }

    var remaining: Double? {
        let raw = nativeRemainingPct ?? remainingPercentage ?? usedPercentage.map { 100 - $0 }
        guard !hasNoOfficialWindow, let raw, raw.isFinite else { return nil }
        return min(max(raw, 0), 100)
    }

    var resetDate: Date? {
        guard !hasNoOfficialWindow else { return nil }
        return DashboardDate.parse(resetsAt)
    }

    var syncDate: Date? {
        guard !hasNoOfficialWindow else { return nil }
        return DashboardDate.parse(syncedAt)
    }
}

enum QuotaLevel: Equatable {
    case unknown, critical, caution, normal

    init(remaining: Double?) {
        guard let remaining else {
            self = .unknown
            return
        }
        switch remaining {
        case ...10: self = .critical
        case ...25: self = .caution
        default: self = .normal
        }
    }
}

struct MonthlyValue: Decodable {
    let costUsd: Double?
    let roiPercentage: Double?
    let roiMultiplier: Double?

    var percent: Double? {
        let value = roiPercentage ?? roiMultiplier.map { $0 * 100 }
        guard let value, value.isFinite else { return nil }
        return value
    }
}

struct ProviderQuota: Decodable {
    let planName: String?
    let planSource: String?
    let detectedPlanName: String?
    let monthlyPriceUsd: Double?
    let fiveHour: QuotaWindow?
    let sevenDay: QuotaWindow?
    let thirtyDay: MonthlyValue?

    var displayPlan: String? {
        for candidate in [planName, detectedPlanName] {
            if let name = usablePlanName(candidate) { return name }
        }
        return nil
    }

    var isDetected: Bool {
        if planSource?.caseInsensitiveCompare("manual") == .orderedSame {
            return usablePlanName(detectedPlanName) != nil
        }
        return displayPlan != nil
    }

    private func usablePlanName(_ candidate: String?) -> String? {
        guard let candidate else { return nil }
        let name = candidate.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let key = name.lowercased()
            .replacingOccurrences(of: "-", with: " ")
            .replacingOccurrences(of: "_", with: " ")
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        switch key {
        case "", "unknown", "unknown plan", "none", "null", "undefined", "unspecified",
             "not set", "no plan", "no plan detected", "plan not detected", "no plan found", "plan not found",
             "no subscription plan detected", "plan detection unavailable", "not detected",
             "プラン未検出", "未検出のプラン", "プランが検出されません", "プランが見つかりません",
             "未知套餐", "未检测到套餐", "未识别套餐", "没有检测到套餐", "未找到套餐", "未知计划": return nil
        default: return name
        }
    }

    var lastSync: Date? {
        [fiveHour?.syncDate, sevenDay?.syncDate].compactMap { $0 }.max()
    }
}

struct DashboardSnapshot: Decodable {
    let todayStats: TodayStats?
    let quotaStatus: ProviderValues<ProviderQuota>?
    let generatedAt: String?

    var generatedDate: Date? { DashboardDate.parse(generatedAt) }

    var visibleProviders: [Provider] {
        Provider.allCases.filter { quotaStatus?[$0]?.isDetected == true }
    }

    func subscriptionUsage(for provider: Provider) -> SubscriptionUsage {
        guard let models = todayStats?.models else {
            return SubscriptionUsage(totalTokens: nil, topModel: nil)
        }
        let rows = models.filter { row in
            row.platform?.caseInsensitiveCompare(provider.rawValue) == .orderedSame
                && row.billingSource?.caseInsensitiveCompare("subscription") == .orderedSame
                && row.isExternalApi != true
                && row.model?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        }

        let tokenRows = rows.compactMap { row -> (String, Int)? in
            guard let rawName = row.model,
                  let tokens = row.totalTokens,
                  tokens >= 0
            else { return nil }
            return (Self.canonicalModelName(rawName), tokens)
        }
        let totalTokens: Int?
        if !tokenRows.isEmpty {
            totalTokens = Self.saturatingSum(tokenRows.map(\.1))
        } else if rows.isEmpty, quotaStatus?[provider]?.isDetected == true {
            // A detected subscription with no billable model activity used zero tokens today.
            totalTokens = 0
        } else {
            totalTokens = nil
        }

        var totalsByModel: [String: Int] = [:]
        for (name, tokens) in tokenRows {
            totalsByModel[name] = Self.saturatingSum([totalsByModel[name] ?? 0, tokens])
        }
        let topModel = totalsByModel
            .filter { $0.value > 0 }
            .sorted { lhs, rhs in
                lhs.value == rhs.value ? lhs.key < rhs.key : lhs.value > rhs.value
            }
            .first?.key

        return SubscriptionUsage(totalTokens: totalTokens, topModel: topModel)
    }

    private static func canonicalModelName(_ name: String) -> String {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard name.last == ")", let opening = name.lastIndex(of: "(") else { return name }
        let effortRange = name.index(after: opening)..<name.index(before: name.endIndex)
        let effort = String(name[effortRange])
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let effortVariants: Set<String> = [
            "high", "medium", "low", "max", "min", "minimal", "none", "xhigh", "x-low", "x-high",
            "ultra", "extra high", "extra-high", "very high", "thinking", "extended thinking"
        ]
        guard effortVariants.contains(effort) else { return name }
        let base = String(name[..<opening]).trimmingCharacters(in: .whitespacesAndNewlines)
        return base.isEmpty ? name : base
    }

    private static func saturatingSum(_ values: [Int]) -> Int {
        values.reduce(0) { total, value in
            let (sum, overflow) = total.addingReportingOverflow(value)
            return overflow ? Int.max : sum
        }
    }
}

struct QuotaSyncResponse: Decodable {
    struct Diagnostic: Decodable {
        let status: String?
    }

    let ok: Bool
    let diagnostics: ProviderValues<Diagnostic>?

    var confirmedProviders: Int? {
        guard ok, let diagnostics else { return nil }
        let statuses = Provider.allCases.compactMap { diagnostics[$0]?.status }
        guard !statuses.isEmpty else { return nil }
        return statuses.filter { $0 == "live" }.count
    }
}

enum DashboardDate {
    static func parse(_ value: String?) -> Date? {
        guard let value else { return nil }
        let standard = Date.ISO8601FormatStyle()
        let fractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        return (try? fractional.parse(value)) ?? (try? standard.parse(value))
    }
}

struct DashboardEndpoint: Equatable {
    static let defaultPort = 4321
    let port: Int

    init(arguments: [String], environment: [String: String]) {
        let argumentPort = arguments.firstIndex(of: "--port").flatMap { index in
            arguments.dropFirst(index + 1).first
        }
        port = [argumentPort, environment["AI_USAGE_DASHBOARD_PORT"], environment["PORT"]]
            .compactMap { value -> Int? in
                guard let value, let number = Int(value), (1...65_535).contains(number) else { return nil }
                return number
            }.first ?? Self.defaultPort
    }

    func snapshotURL(language: WidgetLanguage, force: Bool = false) -> URL {
        var query = [
            URLQueryItem(name: "days", value: "30"),
            URLQueryItem(name: "lang", value: language.rawValue),
            URLQueryItem(name: "tz", value: language.timeZoneID)
        ]
        if force { query.append(URLQueryItem(name: "force", value: "1")) }
        return url(path: "/api/snapshot", query: query)
    }

    func syncURL(language: WidgetLanguage) -> URL {
        url(path: "/api/quota-sync", query: [URLQueryItem(name: "lang", value: language.rawValue)])
    }

    func websiteURL(language: WidgetLanguage) -> URL {
        url(path: "/", query: [URLQueryItem(name: "lang", value: language.rawValue)])
    }

    private func url(path: String, query: [URLQueryItem]) -> URL {
        var components = URLComponents()
        components.scheme = "http"
        components.host = "127.0.0.1"
        components.port = port
        components.path = path
        components.queryItems = query
        // All components are fixed strings, a validated port, or encoded query items.
        return components.url!
    }
}

protocol DashboardConnection {
    func snapshot(language: WidgetLanguage, force: Bool) async throws -> DashboardSnapshot
    func syncQuotas(language: WidgetLanguage) async throws -> QuotaSyncResponse
}

enum DashboardResponseError: Error {
    case unexpectedResponse
}

final class DashboardClient: DashboardConnection {
    private struct QuotaSyncRequest: Encodable {
        let pool = "all"
        let clearStaleManual = false
    }

    private final class RedirectBlocker: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) {
            completionHandler(nil)
        }
    }

    private let endpoint: DashboardEndpoint
    private let session: URLSession

    init(endpoint: DashboardEndpoint, protocolClasses: [AnyClass]? = nil) {
        self.endpoint = endpoint
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.connectionProxyDictionary = [
            "HTTPEnable": 0, "HTTPSEnable": 0, "SOCKSEnable": 0,
            "ProxyAutoConfigEnable": 0, "ProxyAutoDiscoveryEnable": 0
        ]
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 35
        if let protocolClasses { configuration.protocolClasses = protocolClasses }
        session = URLSession(configuration: configuration, delegate: RedirectBlocker(), delegateQueue: nil)
    }

    deinit {
        session.invalidateAndCancel()
    }

    func snapshot(language: WidgetLanguage, force: Bool = false) async throws -> DashboardSnapshot {
        let request = URLRequest(url: endpoint.snapshotURL(language: language, force: force))
        let snapshot: DashboardSnapshot = try await send(request)
        guard snapshot.todayStats != nil || snapshot.quotaStatus != nil else {
            throw DashboardResponseError.unexpectedResponse
        }
        return snapshot
    }

    func syncQuotas(language: WidgetLanguage) async throws -> QuotaSyncResponse {
        var request = URLRequest(url: endpoint.syncURL(language: language))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(QuotaSyncRequest())
        return try await send(request)
    }

    private func send<Response: Decodable>(_ request: URLRequest) async throws -> Response {
        var request = request
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse, (200..<300).contains(response.statusCode) else {
            throw DashboardResponseError.unexpectedResponse
        }
        return try JSONDecoder().decode(Response.self, from: data)
    }
}
