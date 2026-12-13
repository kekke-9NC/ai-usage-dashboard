import AppKit

@main
enum AIUsageWidgetApp {
    @MainActor
    static func main() {
        let identity = WidgetIdentity(bundle: .main)
        let arguments = CommandLine.arguments
        switch arguments.dropFirst().first {
        case "--widget-status":
            let running = !identity.runningApplications().isEmpty
            print(running ? "Widget is running." : "Widget is stopped.")
            exit(running ? 0 : 1)
        case "--widget-stop":
            let stopped = identity.stopRunningApplications()
            print(stopped ? "Widget is stopped." : "Widget could not be stopped.")
            exit(stopped ? 0 : 1)
        default:
            break
        }

        guard let lock = WidgetInstanceLock(identifier: identity.identifier) else {
            DistributedNotificationCenter.default().postNotificationName(
                identity.reopenNotification,
                object: nil,
                userInfo: nil,
                deliverImmediately: true
            )
            return
        }

        let app = NSApplication.shared
        let endpoint = DashboardEndpoint(arguments: arguments, environment: ProcessInfo.processInfo.environment)
        let model = WidgetState(endpoint: endpoint, defaults: .standard, client: DashboardClient(endpoint: endpoint))
        let delegate = WidgetAppDelegate(model: model, reopenNotification: identity.reopenNotification)
        app.setActivationPolicy(.accessory)
        app.delegate = delegate
        withExtendedLifetime((lock, delegate)) { app.run() }
    }
}

private struct WidgetIdentity {
    let identifier: String
    private let bundleURL: URL?

    init(bundle: Bundle) {
        identifier = bundle.bundleIdentifier ?? "local.ai-usage-dashboard.widget"
        bundleURL = bundle.bundleURL.pathExtension == "app" ? Self.canonical(bundle.bundleURL) : nil
    }

    var reopenNotification: Notification.Name { Notification.Name("\(identifier).reopen") }

    func runningApplications() -> [NSRunningApplication] {
        guard let bundleURL else { return [] }
        return NSRunningApplication.runningApplications(withBundleIdentifier: identifier).filter { application in
            application.processIdentifier != getpid() &&
                !application.isTerminated &&
                application.bundleURL.map(Self.canonical) == bundleURL
        }
    }

    func stopRunningApplications() -> Bool {
        for application in runningApplications() {
            _ = application.terminate()
        }
        let deadline = ProcessInfo.processInfo.systemUptime + 5
        while !runningApplications().isEmpty {
            guard ProcessInfo.processInfo.systemUptime < deadline else { return false }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        return true
    }

    private static func canonical(_ url: URL) -> URL {
        url.resolvingSymlinksInPath().standardizedFileURL
    }
}

private final class WidgetInstanceLock {
    private let descriptor: Int32

    init?(identifier: String) {
        guard identifier.utf8.allSatisfy({ byte in
            (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte) || byte == 45 || byte == 46
        }), let directory = Self.userTemporaryDirectory() else { return nil }

        let path = directory.appendingPathComponent("\(identifier).instance.lock")
        let descriptor = path.withUnsafeFileSystemRepresentation { pointer -> Int32 in
            guard let pointer else { return -1 }
            return open(pointer, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK, S_IRUSR | S_IWUSR)
        }
        guard descriptor >= 0 else { return nil }
        var info = stat()
        guard fstat(descriptor, &info) == 0,
              info.st_uid == getuid(),
              info.st_mode & S_IFMT == S_IFREG,
              flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            close(descriptor)
            return nil
        }
        self.descriptor = descriptor
    }

    deinit { close(descriptor) }

    private static func userTemporaryDirectory() -> URL? {
        let capacity = Int(PATH_MAX)
        var buffer = [CChar](repeating: 0, count: capacity)
        let length = confstr(_CS_DARWIN_USER_TEMP_DIR, &buffer, capacity)
        guard length > 1, length <= capacity else { return nil }
        return buffer.withUnsafeBufferPointer { pointer in
            pointer.baseAddress.map { URL(fileURLWithFileSystemRepresentation: $0, isDirectory: true, relativeTo: nil) }
        }
    }
}

@MainActor
private final class WidgetAppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let model: WidgetState
    private let reopenNotification: Notification.Name
    private let menu = NSMenu()
    private var statusItem: NSStatusItem?
    private var panel: WidgetPanelController?

    private var language: WidgetLanguage { model.language }

    init(model: WidgetState, reopenNotification: Notification.Name) {
        self.model = model
        self.reopenNotification = reopenNotification
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        panel = WidgetPanelController(model: model, menu: menu)
        installStatusItem()
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(reopen(_:)), name: reopenNotification, object: nil
        )
        let workspaceNotifications = NSWorkspace.shared.notificationCenter
        workspaceNotifications.addObserver(self, selector: #selector(sleep(_:)), name: NSWorkspace.willSleepNotification, object: nil)
        workspaceNotifications.addObserver(self, selector: #selector(wake(_:)), name: NSWorkspace.didWakeNotification, object: nil)
        panel?.show()
    }

    func applicationWillTerminate(_ notification: Notification) {
        model.setVisible(false)
        DistributedNotificationCenter.default().removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        panel?.show(focus: true)
        return false
    }

    func applicationDidChangeScreenParameters(_ notification: Notification) {
        panel?.displayConfigurationChanged()
    }

    private func installStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "chart.bar.xaxis", accessibilityDescription: "AI Usage Widget")
        item.button?.image?.isTemplate = true
        item.button?.setAccessibilityIdentifier("widget.menu")
        item.button?.toolTip = "AI Usage Widget"
        menu.delegate = self
        menu.autoenablesItems = false
        item.menu = menu
        statusItem = item
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        let preferences = model.preferences
        let visible = panel?.isVisible == true

        menu.removeAllItems()
        menu.addItem(item(
            visible ? language.text("Hide", "隠す", "隐藏") : language.text("Show", "表示", "显示"),
            #selector(toggleVisibility), id: "visibility"
        ))
        addSubmenu(language.text("Position", "配置", "位置"), id: "layer", items: WidgetLayer.allCases.map { layer in
            item(layer.title(in: language), #selector(selectLayer(_:)), id: "layer.\(layer.rawValue)",
                 value: layer.rawValue, checked: preferences.layer == layer)
        })
        menu.addItem(item(
            preferences.isExpanded
                ? language.text("Collapse Details", "詳細を閉じる", "收起详情")
                : language.text("Show Details", "詳細を表示", "显示详情"),
            #selector(toggleDetails), id: "details"
        ))
        menu.addItem(item(
            language.text("Show on All Spaces", "すべての操作スペースに表示", "在所有空间显示"),
            #selector(toggleAllSpaces), id: "allSpaces", checked: preferences.allSpaces
        ))
        menu.addItem(.separator())
        addSubmenu(language.text("Appearance", "外観", "外观"), id: "appearance", items: WidgetAppearance.allCases.map { appearance in
            item(appearance.title(in: language), #selector(selectAppearance(_:)), id: "appearance.\(appearance.rawValue)",
                 value: appearance.rawValue, checked: preferences.appearance == appearance)
        })
        addSubmenu(language.text("Opacity", "不透明度", "不透明度"), id: "opacity", items: stride(from: 50, through: 100, by: 10).map { percent in
            item("\(percent)%", #selector(selectOpacity(_:)), id: "opacity.\(percent)",
                 value: percent, checked: Int((preferences.opacity * 100).rounded()) == percent)
        })
        addSubmenu(language.text("Language", "言語", "语言"), id: "language", items: WidgetLanguage.allCases.map { language in
            item(language.name, #selector(selectLanguage(_:)), id: "language.\(language.rawValue)",
                 value: language.rawValue, checked: preferences.language == language)
        })
        menu.addItem(.separator())
        menu.addItem(item(language.text("Refresh Now", "今すぐ更新", "立即刷新"), #selector(refresh), id: "refresh", enabled: model.activity == nil))
        menu.addItem(item(
            language.text("Sync Official Quotas", "公式枠を同期", "同步官方额度"), #selector(sync), id: "sync",
            enabled: model.activity != .syncing && model.activity != .startingServer
        ))
        menu.addItem(item(language.text("Open Web Dashboard", "Webダッシュボードを開く", "打开网页仪表盘"), #selector(openDashboard), id: "web"))
        menu.addItem(item(language.text("How to Add to Login Items", "ログイン項目への追加方法", "如何添加为登录项"), #selector(showLoginHelp), id: "login"))
        menu.addItem(.separator())
        menu.addItem(item(language.text("Quit", "終了", "退出"), #selector(quit), id: "quit"))
    }

    private func item(
        _ title: String,
        _ action: Selector?,
        id: String,
        value: Any? = nil,
        checked: Bool = false,
        enabled: Bool = true
    ) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.identifier = NSUserInterfaceItemIdentifier("widget.menu.\(id)")
        item.target = self
        item.representedObject = value
        item.state = checked ? .on : .off
        item.isEnabled = enabled
        return item
    }

    private func addSubmenu(_ title: String, id: String, items: [NSMenuItem]) {
        let root = item(title, nil, id: id)
        let submenu = NSMenu(title: title)
        submenu.autoenablesItems = false
        items.forEach(submenu.addItem)
        root.submenu = submenu
        menu.addItem(root)
    }

    @objc private func toggleVisibility() {
        if panel?.isVisible == true { panel?.hide() } else { panel?.show(focus: true) }
    }

    @objc private func toggleDetails() { model.toggleExpanded() }

    @objc private func toggleAllSpaces() {
        model.toggleAllSpaces()
        panel?.applyPreferences()
    }

    @objc private func selectLayer(_ item: NSMenuItem) {
        guard let value = item.representedObject as? String, let layer = WidgetLayer(rawValue: value) else { return }
        model.setLayer(layer)
        panel?.applyPreferences()
    }

    @objc private func selectAppearance(_ item: NSMenuItem) {
        guard let value = item.representedObject as? String, let appearance = WidgetAppearance(rawValue: value) else { return }
        model.setAppearance(appearance)
        panel?.applyPreferences()
    }

    @objc private func selectOpacity(_ item: NSMenuItem) {
        guard let percent = item.representedObject as? Int else { return }
        model.setOpacity(Double(percent) / 100)
        panel?.applyPreferences()
    }

    @objc private func selectLanguage(_ item: NSMenuItem) {
        guard let value = item.representedObject as? String, let language = WidgetLanguage(rawValue: value) else { return }
        model.setLanguage(language)
    }

    @objc private func refresh() {
        if panel?.isVisible == false { panel?.show(focus: true) }
        model.refresh()
    }

    @objc private func sync() {
        if panel?.isVisible == false { panel?.show(focus: true) }
        model.sync()
    }

    @objc private func openDashboard() {
        NSWorkspace.shared.open(model.endpoint.websiteURL(language: language))
    }

    @objc private func showLoginHelp() {
        let alert = NSAlert()
        alert.messageText = language.text("How to Add to Login Items", "ログイン項目への追加方法", "如何添加为登录项")
        alert.informativeText = language.text(
            "Open Login Items under General in System Settings, click +, and add AI Usage Widget.app.",
            "システム設定の「一般」から「ログイン項目」を開き、＋を押して AI Usage Widget.app を追加します。",
            "在系统设置的「通用」中打开「登录项」，点击「+」并添加 AI Usage Widget.app。"
        )
        alert.addButton(withTitle: language.text("Close", "閉じる", "关闭"))
        alert.window.level = .floating
        alert.runModal()
    }

    @objc private func quit() { NSApp.terminate(nil) }
    @objc private func reopen(_ notification: Notification) { panel?.show(focus: true) }
    @objc private func sleep(_ notification: Notification) { model.setAwake(false) }
    @objc private func wake(_ notification: Notification) {
        panel?.displayConfigurationChanged()
        model.setAwake(true)
    }
}
