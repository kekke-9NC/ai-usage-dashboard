import Foundation
import SwiftUI

enum WidgetLayer: String, CaseIterable {
    case desktop, floating

    func title(in language: WidgetLanguage) -> String {
        switch self {
        case .desktop: language.text("Desktop", "デスクトップ", "桌面")
        case .floating: language.text("Floating", "常に手前", "始终置顶")
        }
    }
}

enum WidgetAppearance: String, CaseIterable {
    case system, light, dark

    func title(in language: WidgetLanguage) -> String {
        switch self {
        case .system: language.text("Follow System", "システム設定に合わせる", "跟随系统")
        case .light: language.text("Light", "ライト", "浅色")
        case .dark: language.text("Dark", "ダーク", "深色")
        }
    }
}

struct WidgetPreferences {
    private let defaults: UserDefaults

    var layer: WidgetLayer { didSet { defaults.set(layer.rawValue, forKey: "widget.layer") } }
    var isExpanded: Bool { didSet { defaults.set(isExpanded, forKey: "widget.expanded") } }
    var tokensHidden: Bool { didSet { defaults.set(tokensHidden, forKey: "widget.tokensHidden") } }
    var opacity: Double { didSet { defaults.set(opacity, forKey: "widget.opacity") } }
    var appearance: WidgetAppearance { didSet { defaults.set(appearance.rawValue, forKey: "widget.appearance") } }
    var language: WidgetLanguage { didSet { defaults.set(language.rawValue, forKey: "widget.language") } }
    var allSpaces: Bool { didSet { defaults.set(allSpaces, forKey: "widget.allSpaces") } }

    var position: CGPoint? {
        get {
            guard let coordinates = defaults.dictionary(forKey: "widget.position"),
                  let x = coordinates["x"] as? Double, x.isFinite,
                  let top = coordinates["top"] as? Double, top.isFinite
            else { return nil }
            return CGPoint(x: x, y: top)
        }
        nonmutating set {
            defaults.set(newValue.map { ["x": Double($0.x), "top": Double($0.y)] }, forKey: "widget.position")
        }
    }

    init(defaults: UserDefaults) {
        self.defaults = defaults
        layer = defaults.string(forKey: "widget.layer").flatMap(WidgetLayer.init(rawValue:)) ?? .desktop
        isExpanded = defaults.bool(forKey: "widget.expanded")
        tokensHidden = defaults.bool(forKey: "widget.tokensHidden")
        let savedOpacity = defaults.object(forKey: "widget.opacity") as? Double ?? 0.9
        opacity = savedOpacity.isFinite ? min(1, max(0.5, savedOpacity)) : 0.9
        appearance = defaults.string(forKey: "widget.appearance").flatMap(WidgetAppearance.init(rawValue:)) ?? .system
        language = defaults.string(forKey: "widget.language").flatMap(WidgetLanguage.init(rawValue:)) ?? .en
        allSpaces = defaults.object(forKey: "widget.allSpaces") as? Bool ?? true
    }
}

enum DashboardLaunchAgent {
    static func start() async -> Bool {
        guard !Task.isCancelled else { return false }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = ["kickstart", "gui/\(getuid())/local.ai-usage-dashboard"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice

        return await withCheckedContinuation { continuation in
            process.terminationHandler = { process in
                continuation.resume(returning: process.terminationStatus == 0)
            }
            do {
                try process.run()
            } catch {
                process.terminationHandler = nil
                continuation.resume(returning: false)
            }
        }
    }
}

@MainActor
final class WidgetState: ObservableObject {
    enum Connection {
        case waiting, online, offline, invalidResponse
    }

    enum Activity {
        case refreshing, syncing, startingServer
    }

    enum SyncNotice: Equatable {
        case confirmed(Int)
        case unconfirmed
    }

    private enum Operation {
        case refresh(force: Bool)
        case sync
        case startServer
    }

    let endpoint: DashboardEndpoint
    private let client: DashboardConnection
    private let startServer: () async -> Bool
    private let refreshInterval: UInt64

    @Published private(set) var preferences: WidgetPreferences
    @Published private(set) var snapshot: DashboardSnapshot?
    @Published private(set) var connection: Connection = .waiting
    @Published private(set) var activity: Activity?
    @Published private(set) var syncNotice: SyncNotice?
    @Published private(set) var showSetupHint = false
    @Published private(set) var now = Date()

    private var isVisible = false
    private var isAwake = true
    private var refreshLoop: Task<Void, Never>?
    private var request: Task<Void, Never>?
    private var requestID: UUID?

    var canStartServer: Bool { endpoint.port == DashboardEndpoint.defaultPort }
    var language: WidgetLanguage { preferences.language }

    init(
        endpoint: DashboardEndpoint,
        defaults: UserDefaults,
        client: DashboardConnection,
        startServer: @escaping () async -> Bool = DashboardLaunchAgent.start,
        refreshInterval: UInt64 = 30_000_000_000
    ) {
        self.endpoint = endpoint
        self.client = client
        self.startServer = startServer
        self.refreshInterval = refreshInterval
        preferences = WidgetPreferences(defaults: defaults)
    }

    func setVisible(_ visible: Bool) {
        guard visible != isVisible else { return }
        isVisible = visible
        updateRefreshLoop()
    }

    func setAwake(_ awake: Bool) {
        guard awake != isAwake else { return }
        isAwake = awake
        updateRefreshLoop()
    }

    func setLayer(_ layer: WidgetLayer) { preferences.layer = layer }
    func toggleExpanded() { preferences.isExpanded.toggle() }
    func toggleTokenVisibility() { preferences.tokensHidden.toggle() }
    func setOpacity(_ value: Double) { preferences.opacity = value }
    func setAppearance(_ appearance: WidgetAppearance) { preferences.appearance = appearance }
    func toggleAllSpaces() { preferences.allSpaces.toggle() }

    func setLanguage(_ language: WidgetLanguage) {
        guard preferences.language != language else { return }
        preferences.language = language
        snapshot = nil
        connection = .waiting
        guard isVisible, isAwake, activity != .syncing, activity != .startingServer else { return }
        begin(.refresh(force: false))
    }

    func refresh(force: Bool = false) {
        guard isVisible, isAwake, activity == nil else { return }
        begin(.refresh(force: force))
    }

    func sync() {
        guard isVisible, isAwake, activity != .syncing, activity != .startingServer else { return }
        begin(.sync)
    }

    func requestServerStart() {
        guard isVisible, isAwake, canStartServer, connection == .offline,
              activity != .syncing, activity != .startingServer else { return }
        begin(.startServer)
    }

    private func updateRefreshLoop() {
        refreshLoop?.cancel()
        refreshLoop = nil
        requestID = nil
        request?.cancel()
        request = nil
        activity = nil

        guard isVisible, isAwake else { return }
        refresh()
        refreshLoop = Task { [weak self, refreshInterval] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(nanoseconds: refreshInterval)
                } catch {
                    return
                }
                guard let self else { return }
                self.refresh()
            }
        }
    }

    private func begin(_ operation: Operation) {
        request?.cancel()
        let id = UUID()
        requestID = id
        now = Date()

        switch operation {
        case .refresh: activity = .refreshing
        case .sync:
            syncNotice = nil
            activity = .syncing
        case .startServer:
            showSetupHint = false
            activity = .startingServer
        }

        request = Task { [weak self] in
            await self?.perform(operation, id: id)
        }
    }

    private func perform(_ operation: Operation, id: UUID) async {
        defer {
            if requestID == id {
                activity = nil
                request = nil
                requestID = nil
            }
        }
        guard isCurrent(id) else { return }

        switch operation {
        case let .refresh(force):
            await loadSnapshot(force: force, id: id)
        case .sync:
            let response = try? await client.syncQuotas(language: language)
            guard isCurrent(id) else { return }
            syncNotice = response?.confirmedProviders.map(SyncNotice.confirmed) ?? .unconfirmed
            await loadSnapshot(force: false, id: id)
        case .startServer:
            let started = await startServer()
            guard isCurrent(id) else { return }
            await loadSnapshot(force: false, id: id, attempts: started ? 6 : 1)
            if isCurrent(id), connection == .offline || connection == .invalidResponse {
                showSetupHint = true
            }
        }
    }

    private func loadSnapshot(force: Bool, id: UUID, attempts: Int = 1) async {
        var remaining = attempts
        while isCurrent(id) {
            let requestedLanguage = language
            do {
                let newSnapshot = try await client.snapshot(language: requestedLanguage, force: force)
                guard isCurrent(id) else { return }
                guard language == requestedLanguage else { continue }
                snapshot = newSnapshot
                connection = .online
                showSetupHint = false
                now = Date()
                return
            } catch {
                guard isCurrent(id) else { return }
                guard language == requestedLanguage else { continue }
                remaining -= 1
                if remaining == 0 {
                    connection = error is URLError ? .offline : .invalidResponse
                    return
                }
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
        }
    }

    private func isCurrent(_ id: UUID) -> Bool {
        requestID == id && !Task.isCancelled
    }
}
