import AppKit
import SwiftUI

@MainActor
struct WidgetView: View {
    @ObservedObject var model: WidgetState
    let menu: NSMenu
    let reportHeight: (CGFloat) -> Void
    let drag: (CGSize) -> Void
    let endDrag: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
    private var language: WidgetLanguage { model.language }
    private var expanded: Bool { model.preferences.isExpanded }
    private var tokensHidden: Bool { model.preferences.tokensHidden }

    var body: some View {
        ZStack {
            WindowMaterial()
                .accessibilityHidden(true)
            Color(nsColor: .windowBackgroundColor)
                .opacity(colorScheme == .dark ? 0.44 : 0.56)
                .accessibilityHidden(true)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    header
                    Divider().padding(.top, expanded ? 12 : 8)
                    ForEach(model.snapshot?.visibleProviders ?? []) { provider in
                        providerSection(provider).padding(.vertical, expanded ? 12 : 5)
                        Divider()
                    }
                    status.padding(.top, expanded ? 12 : 8)
                }
                .padding(expanded ? 16 : 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background {
                    GeometryReader { geometry in
                        Color.clear.preference(key: WidgetContentHeight.self, value: geometry.size.height)
                    }
                }
            }
            .accessibilityIdentifier("widget.scroll")
        }
        .clipShape(shape)
        .overlay { shape.strokeBorder(.primary.opacity(0.16), lineWidth: 1).allowsHitTesting(false) }
        .contentShape(shape)
        .simultaneousGesture(
            DragGesture(minimumDistance: 4)
                .onChanged { drag($0.translation) }
                .onEnded { _ in endDrag() }
        )
        .onPreferenceChange(WidgetContentHeight.self, perform: reportHeight)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text(language.text("Total Tokens Today", "今日の合計トークン", "今日总 Token"))
                    .font(.system(size: expanded ? 13 : 12, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer()
                iconButton(
                    "arrow.clockwise",
                    title: language.text("Refresh Now", "今すぐ更新", "立即刷新"),
                    id: "widget.refresh",
                    action: { model.refresh() }
                )
                iconButton(
                    expanded ? "chevron.up" : "chevron.down",
                    title: expanded
                        ? language.text("Collapse Details", "詳細を閉じる", "收起详情")
                        : language.text("Show Details", "詳細を表示", "显示详情"),
                    id: "widget.disclosure",
                    action: model.toggleExpanded
                )
                PanelMenuButton(menu: menu, title: language.text("Widget Menu", "ウィジェットメニュー", "小组件菜单"))
                    .frame(width: 24, height: 22)
                    .background(.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 6))
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    todayValue
                    Spacer(minLength: 0)
                    todayTurns.fixedSize()
                    tokenVisibilityButton
                }
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        todayValue
                        Spacer(minLength: 0)
                        tokenVisibilityButton
                    }
                    todayTurns
                }
            }
        }
    }

    private var tokenVisibilityButton: some View {
        iconButton(
            tokensHidden ? "eye.slash" : "eye",
            title: tokensHidden
                ? language.text("Show Token Counts", "トークン数を表示", "显示 Token 数")
                : language.text("Hide Token Counts", "トークン数を隠す", "隐藏 Token 数"),
            id: "widget.tokenVisibility",
            action: model.toggleTokenVisibility
        )
        .fixedSize()
    }

    private var todayValue: some View {
        Text(WidgetFormat.tokens(model.snapshot?.todayStats?.combined?.totalTokens, hidden: tokensHidden))
            .font(.system(size: 31, weight: .semibold, design: .monospaced))
            .lineLimit(1)
            .minimumScaleFactor(0.62)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("widget.today.value")
    }

    private var todayTurns: some View {
        Text(WidgetFormat.turns(model.snapshot?.todayStats?.combined?.turns, in: language))
            .font(.system(size: expanded ? 12 : 11, design: .monospaced))
            .foregroundStyle(.secondary)
    }

    private func iconButton(
        _ icon: String,
        title: String,
        id: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .semibold))
                .frame(width: 24, height: 22)
                .background(.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel(title)
        .accessibilityIdentifier(id)
    }

    private func providerSection(_ provider: Provider) -> some View {
        let quota = model.snapshot?.quotaStatus?[provider]
        let today = model.snapshot?.todayStats?[provider]
        let usage = model.snapshot?.subscriptionUsage(for: provider)
            ?? SubscriptionUsage(totalTokens: nil, topModel: nil)
        let prefix = "widget.provider.\(provider.rawValue)"

        return VStack(alignment: .leading, spacing: expanded ? 8 : 5) {
            HStack(spacing: 7) {
                ProviderMark(provider: provider)
                Text(provider.name)
                    .font(.system(size: expanded ? 14 : 13, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .accessibilityIdentifier(prefix)
                Spacer(minLength: 4)
                HStack(spacing: 4) {
                    Text(language.text("Today", "今日", "今日"))
                        .font(.system(size: expanded ? 11 : 10, weight: .medium))
                        .foregroundStyle(.secondary)
                    Text(WidgetFormat.tokens(usage.totalTokens, hidden: tokensHidden))
                        .font(.system(size: expanded ? 13 : 12, weight: .semibold, design: .monospaced))
                        .lineLimit(1)
                        .minimumScaleFactor(tokensHidden ? 0.65 : 0.8)
                        .accessibilityIdentifier("\(prefix).todayTokens")
                }
            }
            Text(usage.topModel.map { language.text("Top: \($0)", "最多: \($0)", "最多: \($0)") }
                ?? language.text("No model activity", "利用モデルなし", "无模型使用"))
                .font(.system(size: expanded ? 11 : 10, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .accessibilityIdentifier("\(prefix).topModel")
            if expanded {
                Text(quota?.displayPlan ?? language.text("Plan not detected", "プラン未検出", "未检测到套餐"))
                    .font(.system(size: 12, weight: .medium))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("\(prefix).plan")
                if let monthlyPrice = quota?.monthlyPriceUsd {
                    let price = WidgetFormat.dollars(monthlyPrice)
                    Text("\(price) / \(language.text("month", "月", "月"))")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack(alignment: .top, spacing: 10) {
                quotaCell(quota?.fiveHour, label: "5h", id: "\(prefix).fiveHour")
                quotaCell(quota?.sevenDay, label: "7d", id: "\(prefix).sevenDay")
            }
            if expanded {
                HStack(alignment: .top, spacing: 10) {
                    detail(
                        label: language.text("Today", "今日", "今日"),
                        value: WidgetFormat.dollars(today?.costUsd),
                        note: WidgetFormat.turns(today?.turns, in: language)
                    )
                    detail(
                        label: language.text("30-Day Value", "30日利用価値", "30日用量价值"),
                        value: WidgetFormat.dollars(quota?.thirtyDay?.costUsd),
                        note: "ROI \(WidgetFormat.percent(quota?.thirtyDay?.percent, in: language))"
                    )
                }
                let syncTime = WidgetFormat.date(quota?.lastSync, in: language, includeDay: true)
                Text(language.text("Official quota last synced \(syncTime)", "公式枠の最終同期 \(syncTime)", "官方额度最后同步 \(syncTime)"))
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("\(prefix).syncedAt")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func quotaCell(_ window: QuotaWindow?, label: String, id: String) -> some View {
        let remaining = window?.remaining
        let level = QuotaLevel(remaining: remaining)
        let tint = level.color(in: colorScheme)
        let noOfficialWindow = window?.hasNoOfficialWindow == true
        let amount = noOfficialWindow
            ? language.text("No official quota", "公式枠なし", "无官方额度")
            : WidgetFormat.percent(remaining, in: language)
        let countdown = WidgetFormat.countdown(window: window, now: model.now, in: language)

        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Text(label)
                    .font(.system(size: expanded ? 11 : 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Text(amount)
                    .font(.system(size: (noOfficialWindow ? 10 : 12) + (expanded ? 1 : 0),
                                  weight: .semibold, design: .monospaced))
                    .foregroundStyle(tint)
                    .lineLimit(1)
                    .accessibilityLabel(remaining == 0
                        ? language.text("\(amount), exhausted", "\(amount)、残量なし", "\(amount)，额度已用尽")
                        : level.accessibilityLabel(for: amount, in: language))
            }
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(remaining == 0 ? tint.opacity(0.18) : .primary.opacity(0.10))
                    Capsule()
                        .fill(tint)
                        .frame(width: geometry.size.width * (remaining ?? 0) / 100)
                }
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: remaining)
            }
            .frame(height: expanded ? 4 : 3)
            .accessibilityHidden(true)
            if !noOfficialWindow {
                Text(countdown)
                    .font(.system(size: expanded ? 11 : 10, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            if expanded {
                let value = WidgetFormat.dollars(noOfficialWindow ? nil : window?.costUsd)
                Text(language.text("Usage value \(value)", "利用価値 \(value)", "用量价值 \(value)"))
                    .font(.system(size: 11, design: .monospaced))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(id)
    }

    private func detail(label: String, value: String, note: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.system(size: 11)).foregroundStyle(.secondary)
            Text(value).font(.system(size: 16, weight: .semibold, design: .monospaced))
            Text(note).font(.system(size: 12, design: .monospaced)).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var status: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Circle().fill(statusColor).frame(width: 6, height: 6)
                    .accessibilityHidden(true)
                Text(statusTitle)
                    .font(.system(size: expanded ? 12 : 10, weight: .medium))
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("widget.status")
                Spacer(minLength: 2)
                if model.activity != nil {
                    ProgressView().controlSize(.small).scaleEffect(0.78).frame(width: 14, height: 14)
                        .accessibilityHidden(true)
                }
            }
            .frame(minHeight: 14)
            if model.activity == nil && (model.connection == .offline || model.connection == .invalidResponse) {
                HStack(spacing: 6) {
                    Button(language.text("Retry", "再試行", "重试")) { model.refresh() }
                        .accessibilityIdentifier("widget.retry")
                    if model.connection == .offline && model.canStartServer {
                        Button(language.text("Start Server", "サーバーを起動", "启动服务器"), action: model.requestServerStart)
                            .accessibilityIdentifier("widget.startServer")
                    }
                }
                .controlSize(.small)
                if model.showSetupHint || !model.canStartServer {
                    let command = model.canStartServer ? "./scripts/macos-ctl.sh start" : "PORT=\(model.endpoint.port) npm start"
                    Text(language.text("Run \(command) in the project directory", "リポジトリで \(command) を実行", "在项目目录运行 \(command)"))
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }
            if let notice = model.syncNotice, model.activity != .syncing {
                Text(syncTitle(notice))
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("widget.syncResult")
            }
        }
    }

    private var statusTitle: String {
        switch model.activity {
        case .syncing: return language.text("Syncing official quotas…", "公式枠を同期中…", "正在同步官方额度…")
        case .startingServer: return language.text("Starting server…", "サーバーを起動中…", "正在启动服务器…")
        default: break
        }
        switch model.connection {
        case .waiting:
            return language.text("Connecting…", "接続中…", "正在连接…")
        case .online:
            let time = WidgetFormat.date(model.snapshot?.generatedDate, in: language, includeDay: expanded)
            return language.text("Last updated \(time)", "最終更新 \(time)", "最后更新 \(time)")
        case .offline:
            return model.snapshot == nil
                ? language.text("Cannot connect to the dashboard", "ダッシュボードに接続できません", "无法连接仪表盘")
                : language.text("Offline · showing last data", "オフライン · 前回のデータ", "离线 · 上次获取的数据")
        case .invalidResponse:
            return model.snapshot == nil
                ? language.text("Cannot load data", "データを取得できません", "无法读取数据")
                : language.text("Refresh failed · showing last data", "更新できません · 前回のデータ", "刷新失败 · 上次获取的数据")
        }
    }

    private var statusColor: Color {
        if model.activity == .syncing || model.activity == .startingServer { return .orange }
        switch model.connection {
        case .waiting: return .secondary
        case .online: return Color(red: 0.20, green: 0.60, blue: 0.41)
        case .offline, .invalidResponse: return .orange
        }
    }

    private func syncTitle(_ notice: WidgetState.SyncNotice) -> String {
        switch notice {
        case .confirmed(0):
            language.text("Could not confirm any official quotas", "公式枠を確認できませんでした", "未能确认官方额度")
        case let .confirmed(count):
            count == 1
                ? language.text("Confirmed 1 official quota", "公式枠の同期を確認 \(count)", "已确认官方额度同步 \(count)")
                : language.text("Confirmed \(count) official quotas", "公式枠の同期を確認 \(count)", "已确认官方额度同步 \(count)")
        case .unconfirmed:
            language.text("Could not confirm the sync result", "公式同期の結果を確認できませんでした", "未能确认官方同步结果")
        }
    }
}

private struct WidgetContentHeight: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

private struct PanelMenuButton: NSViewRepresentable {
    let menu: NSMenu
    let title: String

    func makeCoordinator() -> Coordinator { Coordinator(menu: menu) }

    func makeNSView(context: Context) -> NSButton {
        let button = NSButton()
        button.title = ""
        button.isBordered = false
        button.imagePosition = .imageOnly
        button.image = NSImage(systemSymbolName: "ellipsis", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .semibold))
        button.target = context.coordinator
        button.action = #selector(Coordinator.openMenu(_:))
        button.setAccessibilityIdentifier("widget.menu")
        return button
    }

    func updateNSView(_ button: NSButton, context: Context) {
        button.toolTip = title
        button.setAccessibilityLabel(title)
    }

    @MainActor
    final class Coordinator: NSObject {
        private let menu: NSMenu

        init(menu: NSMenu) { self.menu = menu }

        @objc func openMenu(_ button: NSButton) {
            let y = button.isFlipped ? button.bounds.maxY + 4 : button.bounds.minY - 4
            menu.popUp(positioning: nil, at: NSPoint(x: button.bounds.minX, y: y), in: button)
        }
    }
}

private struct WindowMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .popover
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

private struct ProviderMark: View {
    let provider: Provider

    private static let logos: [Provider: NSImage] = Provider.allCases.reduce(into: [:]) { logos, provider in
        let resource = provider == .gpt ? "openai" : provider.rawValue
        if let url = Bundle.main.url(forResource: resource, withExtension: "png"),
           let logo = NSImage(contentsOf: url) {
            logo.isTemplate = provider == .gpt
            logos[provider] = logo
        }
    }

    var body: some View {
        Group {
            if let logo = Self.logos[provider] {
                Image(nsImage: logo)
                    .renderingMode(provider == .gpt ? .template : .original)
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(.primary)
            } else {
                Text(provider == .gpt ? "O" : provider == .claude ? "C" : "A")
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(provider.accent.opacity(0.18), in: RoundedRectangle(cornerRadius: 4))
            }
        }
        .frame(width: 18, height: 18)
        .accessibilityHidden(true)
    }
}

private extension Provider {
    var accent: Color {
        switch self {
        case .claude: Color(red: 217 / 255, green: 119 / 255, blue: 87 / 255)
        case .gpt: Color(red: 0.15, green: 0.61, blue: 0.49)
        case .antigravity: Color(red: 0.34, green: 0.48, blue: 0.89)
        }
    }
}

private extension QuotaLevel {
    func color(in scheme: ColorScheme) -> Color {
        switch (self, scheme) {
        case (.unknown, _): .secondary
        case (.critical, .dark): Color(red: 1, green: 0.45, blue: 0.47)
        case (.critical, _): Color(red: 0.71, green: 0.17, blue: 0.21)
        case (.caution, .dark): Color(red: 1, green: 0.71, blue: 0.36)
        case (.caution, _): Color(red: 0.59, green: 0.31, blue: 0.06)
        case (.normal, .dark): Color(red: 0.40, green: 0.78, blue: 0.57)
        case (.normal, _): Color(red: 0.11, green: 0.42, blue: 0.29)
        }
    }

    func accessibilityLabel(for amount: String, in language: WidgetLanguage) -> String {
        switch self {
        case .critical: language.text("\(amount), critically low", "\(amount)、残りわずか", "\(amount)，剩余极少")
        case .caution: language.text("\(amount), low", "\(amount)、残量少なめ", "\(amount)，剩余较少")
        case .normal, .unknown: amount
        }
    }
}

enum WidgetFormat {
    static func tokens(_ value: Int?, hidden: Bool = false) -> String {
        if hidden { return "---,--- tokens" }
        guard let value else { return "—" }
        return value.formatted(.number.locale(Locale(identifier: "en_US")))
    }

    static func dollars(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "—" }
        return value.formatted(.currency(code: "USD").locale(Locale(identifier: "en_US")))
    }

    static func percent(_ value: Double?, in language: WidgetLanguage = .en) -> String {
        guard let value, value.isFinite else { return "—" }
        return value.formatted(.number.locale(Locale(identifier: language.localeID)).precision(.fractionLength(0...1))) + "%"
    }

    static func turns(_ value: Int?, in language: WidgetLanguage) -> String {
        guard let value else { return "—" }
        let amount = value.formatted(.number.locale(Locale(identifier: language.localeID)))
        return language.text(
            "\(amount) \(value == 1 ? "turn" : "turns")",
            "\(amount) 回",
            "\(amount) 轮"
        )
    }

    static func date(_ date: Date?, in language: WidgetLanguage, includeDay: Bool) -> String {
        guard let date else { return "—" }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: language.localeID)
        formatter.timeZone = TimeZone(identifier: language.timeZoneID)
        formatter.dateStyle = includeDay ? .short : .none
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }

    static func countdown(window: QuotaWindow?, now: Date, in language: WidgetLanguage) -> String {
        guard let reset = window?.resetDate else { return "—" }
        let seconds = reset.timeIntervalSince(now)
        guard seconds > 0 else { return language.text("Reset time has passed", "リセット時刻を経過", "已到重置时间") }
        let minutes = Int(min(seconds / 60, Double(Int32.max)))
        let remaining: String
        if minutes >= 1_440 {
            let days = minutes / 1_440
            let hours = minutes / 60 % 24
            remaining = language.text(
                "\(days)d \(hours)h",
                "\(days)日 \(hours)時間",
                "\(days)天 \(hours)小时"
            )
        } else if minutes >= 60 {
            let hours = minutes / 60
            let remainder = minutes % 60
            remaining = language.text(
                "\(hours)h \(remainder)m",
                "\(hours)時間 \(remainder)分",
                "\(hours)小时 \(remainder)分"
            )
        } else if minutes > 0 {
            remaining = language.text(
                "\(minutes)m",
                "\(minutes)分",
                "\(minutes)分钟"
            )
        } else {
            remaining = language.text("<1m", "1分未満", "不到1分钟")
        }
        return window?.resetSource == "estimated"
            ? language.text("≈\(remaining)", "約 \(remaining)", "约 \(remaining)")
            : remaining
    }
}
