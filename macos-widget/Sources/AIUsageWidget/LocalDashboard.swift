import Foundation

enum WidgetLanguage: String, CaseIterable {
    case ja, zh

    var name: String { text("日本語", "简体中文") }
    var timeZoneID: String { text("Asia/Tokyo", "Asia/Shanghai") }

    func text(_ japanese: String, _ chinese: String) -> String {
        self == .ja ? japanese : chinese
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
}

struct TodayStats: Decodable {
    let combined: UsageValue?
    let claude: UsageValue?
    let gpt: UsageValue?
    let antigravity: UsageValue?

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
    let detectedPlanName: String?
    let monthlyPriceUsd: Double?
    let fiveHour: QuotaWindow?
    let sevenDay: QuotaWindow?
    let thirtyDay: MonthlyValue?

    var displayPlan: String? {
        for candidate in [planName, detectedPlanName].compactMap({ $0 }) {
            let name = candidate.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            switch name.lowercased() {
            case "", "unknown", "unknown plan", "プラン未検出", "未知套餐", "未检测到套餐": continue
            default: return name
            }
        }
        return nil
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
