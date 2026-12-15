import AppKit
import Foundation
import XCTest
@testable import AIUsageWidget

final class WidgetStateTests: XCTestCase {
    func testPreferencesRoundTripAndDefaultValues() throws {
        let fixture = try DefaultsFixture()
        defer { fixture.clear() }

        var preferences = WidgetPreferences(defaults: fixture.defaults)
        XCTAssertEqual(preferences.layer, .desktop)
        XCTAssertFalse(preferences.isExpanded)
        XCTAssertEqual(preferences.appearance, .system)
        XCTAssertEqual(preferences.language, .en)
        XCTAssertNil(fixture.defaults.string(forKey: "widget.language"))
        XCTAssertEqual(preferences.opacity, 0.9)
        XCTAssertTrue(preferences.allSpaces)
        XCTAssertNil(fixture.defaults.object(forKey: "widget.allSpaces"))
        XCTAssertNil(preferences.position)

        preferences.layer = .floating
        preferences.isExpanded = true
        preferences.appearance = .dark
        preferences.language = .ja
        XCTAssertEqual(fixture.defaults.string(forKey: "widget.language"), "ja")
        XCTAssertEqual(WidgetPreferences(defaults: fixture.defaults).language, .ja)
        preferences.language = .zh
        XCTAssertEqual(fixture.defaults.string(forKey: "widget.language"), "zh")
        preferences.opacity = 0.7
        preferences.allSpaces = true
        preferences.position = CGPoint(x: -24, y: 680)

        let restored = WidgetPreferences(defaults: fixture.defaults)
        XCTAssertEqual(restored.layer, .floating)
        XCTAssertTrue(restored.isExpanded)
        XCTAssertEqual(restored.appearance, .dark)
        XCTAssertEqual(restored.language, .zh)
        XCTAssertEqual(restored.opacity, 0.7)
        XCTAssertTrue(restored.allSpaces)
        XCTAssertEqual(fixture.defaults.object(forKey: "widget.allSpaces") as? Bool, true)
        XCTAssertEqual(restored.position, CGPoint(x: -24, y: 680))
    }

    @MainActor
    func testTokenVisibilityToggleSurvivesReload() throws {
        let fixture = try DefaultsFixture()
        defer { fixture.clear() }
        func loadModel() -> WidgetState {
            WidgetState(
                endpoint: DashboardEndpoint(arguments: [], environment: [:]),
                defaults: fixture.defaults, client: TestDashboard()
            )
        }

        let model = loadModel()
        XCTAssertFalse(model.preferences.tokensHidden)
        model.toggleTokenVisibility()
        XCTAssertTrue(model.preferences.tokensHidden)

        let restored = loadModel()
        XCTAssertTrue(restored.preferences.tokensHidden)
        restored.toggleTokenVisibility()
        XCTAssertFalse(restored.preferences.tokensHidden)
        XCTAssertFalse(loadModel().preferences.tokensHidden)
    }

    func testExplicitSingleSpacePreferenceSurvivesReload() throws {
        let fixture = try DefaultsFixture()
        defer { fixture.clear() }

        var preferences = WidgetPreferences(defaults: fixture.defaults)
        preferences.allSpaces = false

        XCTAssertFalse(WidgetPreferences(defaults: fixture.defaults).allSpaces)
    }

    @MainActor
    func testPanelPlacementAppliesLayerAndSpacesToNativePanel() {
        _ = NSApplication.shared
        let panel = PlacementTestPanel(
            contentRect: CGRect(x: 20, y: 40, width: 304, height: 240),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        let frame = panel.frame
        let desktopLevel = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
        let singleSpace: NSWindow.CollectionBehavior = [.stationary, .ignoresCycle]
        let allDesktops: NSWindow.CollectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        let allSpacesIncludingFullScreen: NSWindow.CollectionBehavior = [
            .canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary
        ]
        let cases: [(layer: WidgetLayer, allSpaces: Bool, level: NSWindow.Level,
                     behavior: NSWindow.CollectionBehavior)] = [
            (.desktop, true, desktopLevel, allDesktops),
            (.desktop, false, desktopLevel, singleSpace),
            (.desktop, true, desktopLevel, allDesktops),
            (.floating, true, .floating, allSpacesIncludingFullScreen),
            (.floating, false, .floating, singleSpace),
            (.floating, true, .floating, allSpacesIncludingFullScreen)
        ]

        for placement in cases {
            panel.canHide = true
            WidgetPanelController.applyPlacement(to: panel, layer: placement.layer, allSpaces: placement.allSpaces)

            let context = "\(placement.layer), allSpaces: \(placement.allSpaces)"
            XCTAssertEqual(panel.level, placement.level, context)
            XCTAssertEqual(panel.collectionBehavior, placement.behavior, context)
            XCTAssertFalse(panel.canHide, context)
            XCTAssertFalse(panel.isVisible, context)
            XCTAssertEqual(panel.frame, frame, context)
        }

        let levelAssignments = panel.levelAssignments
        let collectionBehaviorAssignments = panel.collectionBehaviorAssignments
        WidgetPanelController.applyPlacement(to: panel, layer: .floating, allSpaces: true)
        XCTAssertEqual(panel.levelAssignments, levelAssignments)
        XCTAssertEqual(panel.collectionBehaviorAssignments, collectionBehaviorAssignments)
        XCTAssertEqual(panel.frame, frame)
    }

    func testPanelFitsChangedDisplayAndKeepsTopWhenResizing() {
        XCTAssertEqual(PanelGeometry.width(expanded: false), 304)
        XCTAssertEqual(PanelGeometry.width(expanded: true), 340)

        let main = CGRect(x: 0, y: 0, width: 900, height: 650)
        let second = CGRect(x: -700, y: 200, width: 700, height: 400)
        let position = CGPoint(x: -300, y: 500)
        XCTAssertEqual(PanelGeometry.screenIndex(for: position, screenFrames: [main, second]), 1)
        XCTAssertEqual(PanelGeometry.screenIndex(for: position, screenFrames: [main]), 0)
        XCTAssertNil(PanelGeometry.screenIndex(for: position, screenFrames: []))

        let clamped = PanelGeometry.frame(at: position, size: CGSize(width: 304, height: 900), visibleFrame: main)
        XCTAssertEqual(clamped, CGRect(x: 12, y: 12, width: 304, height: 626))
        let top = CGPoint(x: 30, y: 500)
        let compact = PanelGeometry.frame(
            at: top, size: CGSize(width: PanelGeometry.width(expanded: false), height: 320), visibleFrame: main
        )
        let expanded = PanelGeometry.frame(
            at: top, size: CGSize(width: PanelGeometry.width(expanded: true), height: 450), visibleFrame: main
        )
        XCTAssertEqual(compact.width, 304)
        XCTAssertEqual(expanded.width, 340)
        XCTAssertEqual(compact.minX, expanded.minX)
        XCTAssertEqual(compact.maxY, expanded.maxY)
    }

    func testPanelHeightUsesMeasuredContentForCompactAndExpandedViews() throws {
        XCTAssertNil(PanelGeometry.fittedHeight(for: 0))
        XCTAssertNil(PanelGeometry.fittedHeight(for: .infinity))
        XCTAssertNil(PanelGeometry.fittedHeight(for: .nan))

        let compactContentHeight = try XCTUnwrap(PanelGeometry.fittedHeight(for: 231.25))
        let expandedContentHeight = try XCTUnwrap(PanelGeometry.fittedHeight(for: 524.01))
        XCTAssertEqual(compactContentHeight, 232)
        XCTAssertEqual(expandedContentHeight, 525)
        XCTAssertNotEqual(compactContentHeight, 404)
        XCTAssertNotEqual(expandedContentHeight, 857)

        let visibleFrame = CGRect(x: 0, y: 0, width: 900, height: 700)
        let top = CGPoint(x: 30, y: 620)
        let compact = PanelGeometry.frame(
            at: top,
            size: CGSize(width: PanelGeometry.width(expanded: false), height: compactContentHeight),
            visibleFrame: visibleFrame
        )
        let expanded = PanelGeometry.frame(
            at: top,
            size: CGSize(width: PanelGeometry.width(expanded: true), height: expandedContentHeight),
            visibleFrame: visibleFrame
        )
        XCTAssertEqual(compact.height, compactContentHeight)
        XCTAssertEqual(expanded.height, expandedContentHeight)
    }

    @MainActor
    func testPollsWhileVisibleAndResumesAfterWake() async throws {
        let fixture = try DefaultsFixture()
        defer { fixture.clear() }
        let client = TestDashboard()
        let model = WidgetState(
            endpoint: DashboardEndpoint(arguments: [], environment: [:]), defaults: fixture.defaults,
            client: client, refreshInterval: 30_000_000
        )
        defer { model.setVisible(false) }

        model.setVisible(true)
        try await waitFor { await client.requests.count >= 2 }
        model.setVisible(false)
        let whenHidden = await client.requests.count
        try await Task.sleep(nanoseconds: 85_000_000)
        let afterHidden = await client.requests.count
        XCTAssertEqual(whenHidden, afterHidden)

        model.setAwake(false)
        model.setVisible(true)
        try await Task.sleep(nanoseconds: 85_000_000)
        let whenSleeping = await client.requests.count
        XCTAssertEqual(whenHidden, whenSleeping)

        model.setAwake(true)
        try await waitFor { await client.requests.count > whenSleeping }
    }

    @MainActor
    func testSyncCancelsInFlightRefreshAndFetchesSnapshot() async throws {
        let fixture = try DefaultsFixture()
        defer { fixture.clear() }
        let client = TestDashboard(pauseFirstSnapshot: true)
        let model = WidgetState(
            endpoint: DashboardEndpoint(arguments: [], environment: [:]), defaults: fixture.defaults, client: client
        )
        defer { model.setVisible(false) }

        model.setVisible(true)
        try await waitFor { await client.requests.count == 1 }
        model.sync()
        try await waitFor { model.activity == nil && model.connection == .online }
        try await waitFor { await client.cancelledSnapshots == 1 }
        let requests = await client.requests
        let syncLanguages = await client.syncLanguages

        XCTAssertEqual(requests, [.init(language: .en, force: false), .init(language: .en, force: false)])
        XCTAssertEqual(syncLanguages, [.en])
        XCTAssertEqual(model.syncNotice, .confirmed(1))
    }

    @MainActor
    func testSwitchingLanguageDuringSyncRefreshesSelectedLanguage() async throws {
        let fixture = try DefaultsFixture()
        defer { fixture.clear() }
        let client = TestDashboard(pauseSync: true)
        let model = WidgetState(
            endpoint: DashboardEndpoint(arguments: [], environment: [:]), defaults: fixture.defaults, client: client
        )
        defer { model.setVisible(false) }

        model.setVisible(true)
        try await waitFor { model.activity == nil && model.connection == .online }
        model.sync()
        try await waitFor { await client.syncLanguages == [.en] }
        model.setLanguage(.zh)
        await client.releaseSync()
        try await waitFor { model.activity == nil && model.connection == .online }

        let requests = await client.requests
        let syncLanguages = await client.syncLanguages
        XCTAssertEqual(requests.map(\.language), [.en, .zh])
        XCTAssertEqual(syncLanguages, [.en])
        XCTAssertEqual(model.language, .zh)
    }

    @MainActor
    func testStaleSnapshotSurvivesOfflineAndStartFailureProvidesGuidance() async throws {
        let fixture = try DefaultsFixture()
        defer { fixture.clear() }
        let client = TestDashboard()
        let model = WidgetState(
            endpoint: DashboardEndpoint(arguments: [], environment: [:]), defaults: fixture.defaults,
            client: client, startServer: { false }
        )
        defer { model.setVisible(false) }

        model.setVisible(true)
        try await waitFor { model.activity == nil && model.connection == .online }
        await client.goOffline()
        model.refresh()
        try await waitFor { model.activity == nil && model.connection == .offline }

        XCTAssertNotNil(model.snapshot)
        XCTAssertFalse(model.showSetupHint)

        model.requestServerStart()
        try await waitFor { model.activity == nil && model.showSetupHint }
        XCTAssertNotNil(model.snapshot)
    }

    @MainActor
    private func waitFor(_ condition: () async -> Bool) async throws {
        let deadline = ProcessInfo.processInfo.systemUptime + 2
        while !(await condition()) {
            guard ProcessInfo.processInfo.systemUptime < deadline else {
                throw TestWaitError.timedOut
            }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
    }

    private enum TestWaitError: Error { case timedOut }
}

private final class PlacementTestPanel: NSPanel {
    private(set) var levelAssignments = 0
    private(set) var collectionBehaviorAssignments = 0

    override var level: NSWindow.Level {
        didSet { levelAssignments += 1 }
    }

    override var collectionBehavior: NSWindow.CollectionBehavior {
        didSet { collectionBehaviorAssignments += 1 }
    }
}

private struct DefaultsFixture {
    let identifier = "local.ai-usage-dashboard.widget.preferences-test.\(UUID().uuidString)"
    let defaults: UserDefaults

    init() throws {
        defaults = try XCTUnwrap(UserDefaults(suiteName: identifier))
    }

    func clear() { defaults.removePersistentDomain(forName: identifier) }
}

private actor TestDashboard: DashboardConnection {
    struct Request: Equatable {
        let language: WidgetLanguage
        let force: Bool
    }

    private(set) var requests: [Request] = []
    private(set) var cancelledSnapshots = 0
    private(set) var syncLanguages: [WidgetLanguage] = []
    private var offline = false
    private let pauseFirstSnapshot: Bool
    private let pauseSync: Bool
    private var syncContinuation: CheckedContinuation<Void, Never>?

    init(pauseFirstSnapshot: Bool = false, pauseSync: Bool = false) {
        self.pauseFirstSnapshot = pauseFirstSnapshot
        self.pauseSync = pauseSync
    }

    func goOffline() { offline = true }

    func releaseSync() {
        syncContinuation?.resume()
        syncContinuation = nil
    }

    func snapshot(language: WidgetLanguage, force: Bool) async throws -> DashboardSnapshot {
        requests.append(Request(language: language, force: force))
        if pauseFirstSnapshot && requests.count == 1 {
            do {
                try await Task.sleep(nanoseconds: 10_000_000_000)
            } catch {
                cancelledSnapshots += 1
                throw error
            }
        }
        if offline { throw URLError(.cannotConnectToHost) }
        return DashboardSnapshot(todayStats: nil, quotaStatus: nil, generatedAt: "2026-08-01T01:23:45Z")
    }

    func syncQuotas(language: WidgetLanguage) async throws -> QuotaSyncResponse {
        syncLanguages.append(language)
        if pauseSync {
            await withCheckedContinuation { syncContinuation = $0 }
        }
        return try JSONDecoder().decode(QuotaSyncResponse.self, from: Data("""
        {"ok":true,"diagnostics":{"claude":{"status":"cached"},"gpt":{"status":"live"}}}
        """.utf8))
    }
}
