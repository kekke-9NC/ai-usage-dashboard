import Foundation
import XCTest
@testable import AIUsageWidget

final class LocalDashboardTests: XCTestCase {
    func testPortPrecedenceAndInvalidValues() {
        let environment = ["AI_USAGE_DASHBOARD_PORT": "3211", "PORT": "3212"]
        XCTAssertEqual(DashboardEndpoint(arguments: ["widget", "--port", "3210"], environment: environment).port, 3210)
        XCTAssertEqual(DashboardEndpoint(arguments: ["widget", "--port", "65535"], environment: environment).port, 65535)
        XCTAssertEqual(DashboardEndpoint(arguments: ["widget", "--port"], environment: environment).port, 3211)
        XCTAssertEqual(DashboardEndpoint(arguments: ["widget", "--port", "65536"], environment: environment).port, 3211)
        XCTAssertEqual(DashboardEndpoint(arguments: [], environment: ["AI_USAGE_DASHBOARD_PORT": "-1", "PORT": "1"]).port, 1)
        XCTAssertEqual(DashboardEndpoint(arguments: [], environment: ["PORT": "0"]).port, 4321)
        XCTAssertEqual(DashboardEndpoint(arguments: ["widget", "--port", "http://example.invalid"], environment: [:]).port, 4321)
    }

    func testLoopbackURLsUseLanguageAndTimeZone() throws {
        let endpoint = DashboardEndpoint(arguments: [], environment: ["PORT": "4339"])
        let snapshot = try XCTUnwrap(URLComponents(url: endpoint.snapshotURL(language: .ja), resolvingAgainstBaseURL: false))
        XCTAssertEqual(snapshot.scheme, "http")
        XCTAssertEqual(snapshot.host, "127.0.0.1")
        XCTAssertEqual(snapshot.port, 4339)
        XCTAssertEqual(snapshot.path, "/api/snapshot")
        XCTAssertEqual(snapshot.queryItems, [
            URLQueryItem(name: "days", value: "30"),
            URLQueryItem(name: "lang", value: "ja"),
            URLQueryItem(name: "tz", value: "Asia/Tokyo")
        ])
        let english = try XCTUnwrap(URLComponents(
            url: endpoint.snapshotURL(language: .en),
            resolvingAgainstBaseURL: false
        ))
        XCTAssertEqual(english.queryItems, [
            URLQueryItem(name: "days", value: "30"),
            URLQueryItem(name: "lang", value: "en"),
            URLQueryItem(name: "tz", value: "Asia/Tokyo")
        ])
        let chinese = try XCTUnwrap(URLComponents(
            url: endpoint.snapshotURL(language: .zh, force: true),
            resolvingAgainstBaseURL: false
        ))
        XCTAssertEqual(chinese.queryItems, [
            URLQueryItem(name: "days", value: "30"),
            URLQueryItem(name: "lang", value: "zh"),
            URLQueryItem(name: "tz", value: "Asia/Shanghai"),
            URLQueryItem(name: "force", value: "1")
        ])
        XCTAssertEqual(endpoint.syncURL(language: .ja).absoluteString, "http://127.0.0.1:4339/api/quota-sync?lang=ja")
        XCTAssertEqual(endpoint.websiteURL(language: .zh).absoluteString, "http://127.0.0.1:4339/?lang=zh")
        XCTAssertEqual(endpoint.websiteURL(language: .en).absoluteString, "http://127.0.0.1:4339/?lang=en")
    }

    func testManualPlanVisibilityRequiresUsableDetectionAndKeepsLegacyFallback() throws {
        let snapshot = try decode(DashboardSnapshot.self, #"""
        {
          "quotaStatus": {
            "claude": {"planName":"Claude Pro", "planSource":"manual", "detectedPlanName":null},
            "gpt": {"planName":"ChatGPT Plus", "planSource":"manual", "detectedPlanName":"ChatGPT SCI"},
            "antigravity": {"planName":"Google AI Pro", "planSource":"manual", "detectedPlanName":"  Unknown   plan "}
          }
        }
        """#)

        XCTAssertEqual(snapshot.visibleProviders, [.gpt])
        XCTAssertEqual(snapshot.quotaStatus?[.gpt]?.displayPlan, "ChatGPT Plus")
        XCTAssertFalse(snapshot.quotaStatus?[.claude]?.isDetected ?? true)
        XCTAssertFalse(snapshot.quotaStatus?[.antigravity]?.isDetected ?? true)

        let legacy = try decode(DashboardSnapshot.self, #"""
        {"quotaStatus":{"claude":{"planName":"Claude Pro"}}}
        """#)
        XCTAssertEqual(legacy.visibleProviders, [.claude])
        XCTAssertEqual(legacy.quotaStatus?[.claude]?.displayPlan, "Claude Pro")
    }

    func testNoPlanSentinelsAreHiddenAcrossEnglishJapaneseAndChinese() throws {
        let sentinels = [
            "unknown plan", "no plan detected", "plan not detected", "not detected",
            "プラン未検出", "未検出のプラン", "プランが検出されません",
            "未知套餐", "未检测到套餐", "未识别套餐", "没有检测到套餐"
        ]

        for sentinel in sentinels {
            let quota = try decode(ProviderQuota.self, #"{"planName":"\#(sentinel)"}"#)
            XCTAssertNil(quota.displayPlan, "Expected sentinel to be hidden: \(sentinel)")
        }
    }

    func testSnapshotDecodesMissingValuesZeroesAndUnavailableWindows() throws {
        let snapshot = try decode(DashboardSnapshot.self, #"""
        {
          "generatedAt": "2026-08-01T01:23:45.123Z",
          "todayStats": {
            "combined": {"costUsd": 12.50, "turns": 19},
            "gpt": {"costUsd": 0, "turns": 0},
            "claude": {"turns": 3}
          },
          "quotaStatus": {
            "gpt": {
              "planName": "Unknown plan",
              "detectedPlanName": "  Detected   plan  ",
              "monthlyPriceUsd": null,
              "fiveHour": {"available": false, "nativeRemainingPct": 0, "remainingPercentage": 15,
                "resetsAt": "2026-08-01T01:23:45Z", "syncedAt": "2026-08-01T01:23:45Z"},
              "sevenDay": {"nativeRemainingPct": 0, "remainingPercentage": 32, "costUsd": 2.75,
                "resetsAt": "2026-08-03T01:23:45Z", "syncedAt": "2026-08-01T01:10:00Z"},
              "thirtyDay": {"costUsd": 0, "roiPercentage": null, "roiMultiplier": null}
            },
            "antigravity": { "planName": "プラン未検出" }
          },
          "ignoredField": {"email": "fixture@example.invalid"}
        }
        """#)
        XCTAssertEqual(snapshot.todayStats?.combined?.turns, 19)
        XCTAssertEqual(snapshot.todayStats?.combined?.costUsd, 12.5)
        XCTAssertEqual(snapshot.todayStats?[.gpt]?.costUsd, 0)
        XCTAssertEqual(snapshot.todayStats?[.gpt]?.turns, 0)
        XCTAssertNil(snapshot.todayStats?[.claude]?.costUsd)
        XCTAssertNil(snapshot.todayStats?[.antigravity])
        let gpt = try XCTUnwrap(snapshot.quotaStatus?[.gpt])
        XCTAssertEqual(gpt.displayPlan, "Detected plan")
        XCTAssertNil(gpt.monthlyPriceUsd)
        XCTAssertTrue(gpt.fiveHour?.hasNoOfficialWindow == true)
        XCTAssertNil(gpt.fiveHour?.remaining)
        XCTAssertEqual(QuotaLevel(remaining: gpt.fiveHour?.remaining), .unknown)
        XCTAssertNil(gpt.fiveHour?.resetDate)
        XCTAssertNil(gpt.fiveHour?.syncDate)
        XCTAssertEqual(gpt.sevenDay?.remaining, 0)
        XCTAssertEqual(gpt.sevenDay?.costUsd, 2.75)
        XCTAssertEqual(gpt.lastSync, DashboardDate.parse("2026-08-01T01:10:00Z"))
        XCTAssertEqual(gpt.thirtyDay?.costUsd, 0)
        XCTAssertNil(gpt.thirtyDay?.percent)
        XCTAssertNil(snapshot.quotaStatus?[.antigravity]?.displayPlan)
        XCTAssertNil(snapshot.quotaStatus?[.claude])
        XCTAssertEqual(
            try XCTUnwrap(snapshot.generatedDate).timeIntervalSince(try XCTUnwrap(DashboardDate.parse("2026-08-01T01:23:45Z"))),
            0.123,
            accuracy: 0.000_01
        )
    }

    func testSubscriptionUsageCountsOnlySubscriptionRowsAndAggregatesEffortVariants() throws {
        let snapshot = try decode(DashboardSnapshot.self, #"""
        {
          "todayStats": {
            "combined": {"costUsd": 12.50, "turns": 19, "totalTokens": 1234567},
            "claude": {"totalTokens": 700},
            "gpt": {"totalTokens": 9000},
            "antigravity": {"totalTokens": 10000},
            "models": [
              {"platform":"claude","model":"claude-opus-5-5 (High)","billingSource":"external-api","isExternalApi":true,"totalTokens":700},
              {"platform":"gpt","model":"gpt-6.2-sol (High)","billingSource":"subscription","isExternalApi":false,"totalTokens":60},
              {"platform":"gpt","model":"gpt-6.2-sol (Medium)","billingSource":"subscription","isExternalApi":false,"totalTokens":50},
              {"platform":"gpt","model":"other-model (High)","billingSource":"subscription","isExternalApi":false,"totalTokens":110},
              {"platform":"gpt","model":"unused-model (Low)","billingSource":"subscription","isExternalApi":false,"totalTokens":0},
              {"platform":"gpt","model":"external-flagged","billingSource":"subscription","isExternalApi":true,"totalTokens":9000},
              {"platform":"gpt","model":"external-billing","billingSource":"external-api","isExternalApi":false,"totalTokens":8000},
              {"platform":"gpt","model":"vertex-billing","billingSource":"vertex-ai","isExternalApi":false,"totalTokens":7000},
              {"platform":"antigravity","model":"subscription-labelled-but-undetected","billingSource":"subscription","isExternalApi":false,"totalTokens":10000}
            ]
          },
          "quotaStatus": {
            "claude": {"planName":"Claude Pro"},
            "gpt": {"planName":"ChatGPT Plus"},
            "antigravity": {"planName":"Unknown plan"}
          }
        }
        """#)

        XCTAssertEqual(snapshot.todayStats?.combined?.totalTokens, 1_234_567)
        XCTAssertEqual(snapshot.visibleProviders, [.claude, .gpt])

        let claudeUsage = snapshot.subscriptionUsage(for: .claude)
        XCTAssertEqual(claudeUsage.totalTokens, 0)
        XCTAssertNil(claudeUsage.topModel)

        let gptUsage = snapshot.subscriptionUsage(for: .gpt)
        XCTAssertEqual(gptUsage.totalTokens, 220)
        // Effort variants sum to 110, tying other-model; canonical name breaks the tie.
        XCTAssertEqual(gptUsage.topModel, "gpt-6.2-sol")

    }

    func testTokenFormatKeepsZeroDistinctFromMissingAndOmitsCurrency() {
        XCTAssertEqual(WidgetFormat.tokens(nil), "—")
        for value: Int? in [nil, 0, 1_234_567, Int.max] {
            XCTAssertEqual(WidgetFormat.tokens(value, hidden: true), "---,--- tokens")
        }
        XCTAssertEqual(WidgetFormat.tokens(0), "0")
        XCTAssertEqual(WidgetFormat.tokens(1_234_567), "1,234,567")
        XCTAssertEqual(WidgetFormat.tokens(1_234_567).contains("$"), false)
    }

    func testEnglishLanguageUsesEnglishFormattingAndLabels() throws {
        XCTAssertEqual(WidgetLanguage.en.text("English", "日本語", "中文"), "English")
        XCTAssertEqual(WidgetLanguage.ja.text("English", "日本語", "中文"), "日本語")
        XCTAssertEqual(WidgetLanguage.zh.text("English", "日本語", "中文"), "中文")
        XCTAssertEqual(WidgetLanguage.en.localeID, "en_US")
        XCTAssertEqual(WidgetFormat.tokens(1_234_567), "1,234,567")
        XCTAssertEqual(WidgetFormat.dollars(1_234.5), "$1,234.50")
        XCTAssertEqual(WidgetFormat.turns(1_234, in: .en), "1,234 turns")

        let instant = try XCTUnwrap(DashboardDate.parse("2026-08-01T01:23:45Z"))
        let date = WidgetFormat.date(instant, in: .en, includeDay: true)
        XCTAssertTrue(date.hasPrefix("8/1/26"), date)
        XCTAssertTrue(date.contains(":23"), date)
        XCTAssertTrue(date.hasSuffix("AM"), date)
    }

    func testQuotaLevelsUseInclusiveCriticalAndCautionBoundaries() {
        XCTAssertEqual(QuotaLevel(remaining: nil), .unknown)
        XCTAssertEqual(QuotaLevel(remaining: 0), .critical)
        XCTAssertEqual(QuotaLevel(remaining: 10), .critical)
        XCTAssertEqual(QuotaLevel(remaining: Double(10).nextUp), .caution)
        XCTAssertEqual(QuotaLevel(remaining: 25), .caution)
        XCTAssertEqual(QuotaLevel(remaining: Double(25).nextUp), .normal)
        XCTAssertEqual(QuotaLevel(remaining: 100), .normal)
    }

    func testQuotaAndROIFallbacksPreserveUnknownValues() throws {
        let reported = try decode(QuotaWindow.self, #"{"available":true,"remainingPercentage":37.5,"usedPercentage":95}"#)
        let used = try decode(QuotaWindow.self, #"{"usedPercentage":55.5}"#)
        let unknown = try decode(QuotaWindow.self, #"{"available":true,"resetsAt":"invalid","syncedAt":null}"#)
        let unavailable = try decode(QuotaWindow.self, #"{"resetSource":"unavailable","usedPercentage":0}"#)
        let bounded = try decode(QuotaWindow.self, #"{"nativeRemainingPct":120}"#)
        XCTAssertEqual(reported.remaining, 37.5)
        XCTAssertEqual(used.remaining, 44.5)
        XCTAssertNil(unknown.remaining)
        XCTAssertNil(unknown.resetDate)
        XCTAssertNil(unknown.syncDate)
        XCTAssertNil(unavailable.remaining)
        XCTAssertEqual(bounded.remaining, 100)

        XCTAssertEqual(try decode(MonthlyValue.self, #"{"roiPercentage":0,"roiMultiplier":2}"#).percent, 0)
        XCTAssertEqual(try decode(MonthlyValue.self, #"{"roiMultiplier":1.25}"#).percent, 125)
        XCTAssertEqual(WidgetFormat.dollars(nil), "—")
        XCTAssertEqual(WidgetFormat.dollars(0), "$0.00")
        XCTAssertEqual(WidgetFormat.percent(nil), "—")
        XCTAssertEqual(WidgetFormat.percent(0), "0%")
    }

    func testCountdownEstimatesExpirationAndUnknownTime() throws {
        let estimate = try decode(QuotaWindow.self, #"{"resetsAt":"2026-08-02T02:30:00Z","resetSource":"estimated"}"#)
        let now = try XCTUnwrap(DashboardDate.parse("2026-08-01T01:00:00Z"))
        XCTAssertEqual(WidgetFormat.countdown(window: estimate, now: now, in: .ja), "約 1日 1時間")
        XCTAssertEqual(WidgetFormat.countdown(window: estimate, now: now, in: .zh), "约 1天 1小时")
        XCTAssertEqual(WidgetFormat.countdown(window: estimate, now: now, in: .en), "≈1d 1h")
        let shortEstimate = try decode(QuotaWindow.self, #"{"resetsAt":"2026-08-02T00:59:00Z","resetSource":"estimated"}"#)
        XCTAssertEqual(WidgetFormat.countdown(window: shortEstimate, now: now, in: .en), "≈23h 59m")
        let fiveMinutes = try decode(QuotaWindow.self, #"{"resetsAt":"2026-08-01T01:05:00Z","resetSource":"official_live"}"#)
        XCTAssertEqual(WidgetFormat.countdown(window: fiveMinutes, now: now, in: .en), "5m")
        let official = try decode(QuotaWindow.self, #"{"resetsAt":"2026-08-01T01:00:30.000Z","resetSource":"official_live"}"#)
        XCTAssertEqual(WidgetFormat.countdown(window: official, now: now, in: .ja), "1分未満")
        XCTAssertEqual(WidgetFormat.countdown(window: official, now: now, in: .en), "<1m")
        XCTAssertEqual(WidgetFormat.countdown(window: official, now: now.addingTimeInterval(60), in: .zh), "已到重置时间")
        XCTAssertEqual(WidgetFormat.countdown(window: nil, now: now, in: .ja), "—")
    }

    func testSyncOnlyCountsConfirmedLiveDiagnostics() throws {
        let partial = try decode(QuotaSyncResponse.self, #"""
        {"ok":true,"diagnostics":{"claude":{"status":"cached"},"gpt":{"status":"live"},"antigravity":{"status":"missing"}}}
        """#)
        XCTAssertEqual(partial.confirmedProviders, 1)
        XCTAssertEqual(
            try decode(QuotaSyncResponse.self, #"{"ok":true,"diagnostics":{"gpt":{"status":"missing"}}}"#).confirmedProviders,
            0
        )
        XCTAssertNil(try decode(QuotaSyncResponse.self, #"{"ok":true}"#).confirmedProviders)
        XCTAssertNil(try decode(QuotaSyncResponse.self, #"{"ok":false,"diagnostics":{"gpt":{"status":"live"}}}"#).confirmedProviders)
    }

    func testHTTPSnapshotAndOfficialSyncRequests() async throws {
        let port = 46_101
        let client = makeClient(port: port)
        DashboardStub.install(port: port) { request in
            let url = request.url
            XCTAssertEqual(url?.host, "127.0.0.1")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "application/json")
            if url?.path == "/api/snapshot" {
                XCTAssertEqual(request.httpMethod, "GET")
                XCTAssertEqual(url?.query, "days=30&lang=ja&tz=Asia/Tokyo")
                return .json(#"{"todayStats":{"combined":{"costUsd":4.25,"turns":8,"totalTokens":42}}}"#)
            }
            XCTAssertEqual(url?.path, "/api/quota-sync")
            XCTAssertEqual(url?.query, "lang=zh")
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
            let payload = DashboardStub.body(request).flatMap { try? JSONSerialization.jsonObject(with: $0) }
                as? [String: Any]
            XCTAssertEqual(payload?["pool"] as? String, "all")
            XCTAssertEqual(payload?["clearStaleManual"] as? Bool, false)
            return .json(#"{"ok":true,"diagnostics":{"gpt":{"status":"live"}}}"#)
        }
        defer { DashboardStub.remove(port: port) }
        let snapshot = try await client.snapshot(language: .ja)
        XCTAssertEqual(snapshot.todayStats?.combined?.costUsd, 4.25)
        XCTAssertEqual(snapshot.todayStats?.combined?.totalTokens, 42)
        let response = try await client.syncQuotas(language: .zh)
        XCTAssertEqual(response.confirmedProviders, 1)
    }

    func testRejectsHTTPFailuresInvalidJSONAndNonSnapshotResponses() async {
        let port = 46_102
        let client = makeClient(port: port)
        defer { DashboardStub.remove(port: port) }
        for response in [
            DashboardStub.Reply.json(#"{"todayStats":{"combined":{"costUsd":1}}}"#, statusCode: 503),
            .json("<html>not JSON</html>"),
            .json(#"{"ok":true}"#)
        ] {
            DashboardStub.install(port: port) { _ in response }
            do {
                _ = try await client.snapshot(language: .ja)
                XCTFail("Invalid snapshot was accepted")
            } catch {
                XCTAssertTrue(error is DashboardResponseError || error is DecodingError)
            }
        }
    }

    func testRejectsHTTPRedirects() async throws {
        let source = 46_103
        let target = 46_104
        let redirect = try XCTUnwrap(URL(string: "http://127.0.0.1:\(target)/target"))
        DashboardStub.install(port: source) { _ in .redirect(redirect) }
        DashboardStub.install(port: target) { _ in .json(#"{"redirected":true}"#) }
        defer {
            DashboardStub.remove(port: source)
            DashboardStub.remove(port: target)
        }

        let baselineConfiguration = URLSessionConfiguration.ephemeral
        baselineConfiguration.protocolClasses = [DashboardStub.self]
        let baseline = URLSession(configuration: baselineConfiguration)
        defer { baseline.invalidateAndCancel() }
        let baselineURL = try XCTUnwrap(URL(string: "http://127.0.0.1:\(source)/api/snapshot"))
        let (_, baselineResponse) = try await baseline.data(from: baselineURL)
        XCTAssertEqual(baselineResponse.url, redirect)

        DashboardStub.install(port: target) { _ in
            XCTFail("The dashboard client followed a redirect")
            return .json(#"{"todayStats":{"combined":{"costUsd":1}}}"#)
        }
        let client = makeClient(port: source)
        do {
            _ = try await client.snapshot(language: .ja)
            XCTFail("Redirect was accepted")
        } catch {
            XCTAssertTrue(error is DashboardResponseError)
        }
    }

    private func makeClient(port: Int) -> DashboardClient {
        DashboardClient(
            endpoint: DashboardEndpoint(arguments: ["widget", "--port", String(port)], environment: [:]),
            protocolClasses: [DashboardStub.self]
        )
    }

    private func decode<Value: Decodable>(_ value: Value.Type, _ json: String) throws -> Value {
        try JSONDecoder().decode(value, from: Data(json.utf8))
    }
}

private final class DashboardStub: URLProtocol {
    enum Reply {
        case json(String, statusCode: Int = 200)
        case redirect(URL)
    }

    private typealias Handler = (URLRequest) -> Reply
    private static let lock = NSLock()
    private static var handlers: [Int: Handler] = [:]

    static func install(port: Int, handler: @escaping (URLRequest) -> Reply) {
        lock.withLock { handlers[port] = handler }
    }

    static func remove(port: Int) {
        _ = lock.withLock { handlers.removeValue(forKey: port) }
    }

    static func body(_ request: URLRequest) -> Data? {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var preview = [UInt8](repeating: 0, count: 256)
        let count = stream.read(&preview, maxLength: 256)
        guard count > 0 else { return nil }
        return Data(preview.prefix(count))
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let port = url.port,
              let handler = Self.lock.withLock({ Self.handlers[port] }) else {
            client?.urlProtocol(self, didFailWithError: URLError(.resourceUnavailable))
            return
        }
        switch handler(request) {
        case let .json(body, statusCode):
            let response = HTTPURLResponse(url: url, statusCode: statusCode, httpVersion: "HTTP/1.1", headerFields: [
                "Content-Type": "application/json"
            ])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        case let .redirect(target):
            let response = HTTPURLResponse(url: url, statusCode: 302, httpVersion: "HTTP/1.1", headerFields: [
                "Location": target.absoluteString
            ])!
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: target), redirectResponse: response)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {}
}
