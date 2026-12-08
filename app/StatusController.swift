import AppKit
import TidemarkCore
import ServiceManagement

/// 菜单栏上的行情和点开后的下拉菜单。
@MainActor
final class StatusController: NSObject, NSMenuDelegate {
    private let settings: Settings
    private let service: QuoteService
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let menu = NSMenu()

    private var quotes: [String: Quote] = [:]
    private var lastUpdate: Date?
    private var problem: String?
    private var timer: Timer?
    private var fetchTask: Task<Void, Never>?
    private var generation = 0

    private var headerItem = NSMenuItem()
    private var rowItems: [String: NSMenuItem] = [:]
    private var watchlistWindow: WatchlistWindowController?
    private var hotKey: GlobalHotKey?
    private var hotKeyProblem: String?
    private let notifier = Notifier()
    private let structures = StructureCenter()
    private var structureWindows: [String: StructureWindowController] = [:]
    private var monitor = AlertMonitor()
    /// 隐藏行情期间触发的提醒，等重新显示时再发。
    private var heldAlerts: [(event: AlertEvent, time: Date)] = []

    private let barFont = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
    private let rowFont = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .regular)

    private static let icon: NSImage? = {
        let image = NSImage(systemSymbolName: "chart.line.uptrend.xyaxis", accessibilityDescription: "潮痕")
        image?.isTemplate = true
        return image
    }()

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "Asia/Shanghai")
        f.dateFormat = "MM-dd HH:mm:ss"
        return f
    }()

    init(settings: Settings, service: QuoteService) {
        self.settings = settings
        self.service = service
        super.init()
    }

    func start() {
        statusItem.autosaveName = "tidemark.quotes"
        menu.delegate = self
        menu.autoenablesItems = false
        statusItem.menu = menu
        notifier.onStatusChange = { [weak self] in self?.watchlistWindow?.model.reloadAlerts() }
        notifier.setUp()
        registerHotKey()
        renderBar()
        rebuildMenu()
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(systemDidWake),
            name: NSWorkspace.didWakeNotification, object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(structureBatchChanged),
            name: .structureBatchChanged, object: structures)
        refresh()
    }

    /// 注册隐藏行情的全局快捷键；先注销旧的，再按设置注册新的。
    private func registerHotKey() {
        hotKey = nil
        hotKeyProblem = nil
        let choice = settings.hotKey
        guard let keyCode = choice.keyCode else { return }
        hotKey = GlobalHotKey(keyCode: keyCode, modifiers: HotKeyChoice.carbonModifiers) { [weak self] in
            self?.toggleHideQuotes()
        }
        if hotKey == nil {
            hotKeyProblem = "\(choice.title) 已被其他程序占用，请换一个"
            NSLog("潮痕：全局快捷键 %@ 注册失败", choice.title)
        } else {
            NSLog("潮痕：全局快捷键 %@ 已注册", choice.title)
        }
    }

    // MARK: - 刷新

    private func refresh() {
        timer?.invalidate()
        fetchTask?.cancel()
        generation += 1
        let current = generation
        let symbols = settings.watchlist.map(\.symbol)
        fetchTask = Task { [weak self, service] in
            let outcome: Result<[String: Quote], Error>
            do {
                outcome = .success(try await service.quotes(for: symbols))
            } catch {
                outcome = .failure(error)
            }
            guard let self, current == self.generation else { return }
            self.apply(outcome, requested: symbols)
            self.scheduleNext()
        }
    }

    private func apply(_ outcome: Result<[String: Quote], Error>, requested: [String]) {
        switch outcome {
        case .success(let fresh):
            quotes.merge(fresh) { $1 }
            lastUpdate = Date()
            let missing = requested.filter { fresh[$0] == nil }.count
            problem = missing > 0 ? "\(missing) 只没有取到报价" : nil
            syncNames(with: fresh)
            checkAlerts(fresh)
        case .failure(let error):
            problem = "获取失败：" + error.localizedDescription
        }
        renderBar()
        updateMenu()
        watchlistWindow?.model.quotesChanged()
    }

    /// 用这一轮新报价判断到价提醒和异动提醒；触发过的到价提醒从自选里清除。
    private func checkAlerts(_ fresh: [String: Quote]) {
        let result = monitor.process(fresh, watchlist: settings.watchlist, rapid: settings.rapidRule)
        if result.watchlist != settings.watchlist {
            settings.watchlist = result.watchlist
            watchlistWindow?.model.reload()
        }
        for event in result.events {
            if settings.hideQuotes {
                heldAlerts.append((event, Date()))
            } else {
                notifier.post(event, sound: settings.alertSound)
            }
        }
    }

    /// 重新显示行情时，把隐藏期间暂存的提醒按触发顺序发出去。
    private func releaseHeldAlerts() {
        let held = heldAlerts
        heldAlerts = []
        for (event, time) in held {
            notifier.post(event, sound: settings.alertSound, heldSince: time)
        }
    }

    /// 证券改名（比如戴帽摘帽）后，自选列表里的名称跟着行情源更新。
    private func syncNames(with fresh: [String: Quote]) {
        var list = settings.watchlist
        var changed = false
        for index in list.indices {
            if let quote = fresh[list[index].symbol], quote.name != list[index].name {
                list[index].name = quote.name
                changed = true
            }
        }
        if changed { settings.watchlist = list }
    }

    /// 只在交易时段内按间隔刷新；时段外不刷新，定时到下一个时段开始。
    /// 启动、睡眠唤醒、添加股票、改刷新间隔时会另外取一次，好显示最新的收盘价。
    private func scheduleNext() {
        let next = MarketClock.nextRefresh(after: Date(), interval: TimeInterval(settings.refreshSeconds))
        let timer = Timer(fire: next, interval: 0, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// 交易时段里超过一分钟没刷新成功，菜单栏的数字改成灰色，免得把旧价格当成实时价格。
    private var isStale: Bool {
        guard let lastUpdate else { return false }
        return MarketClock.isTradingTime() && Date().timeIntervalSince(lastUpdate) > 60
    }

    @objc private func systemDidWake() {
        refresh()
    }

    // MARK: - 菜单栏

    private func renderBar() {
        guard let button = statusItem.button else { return }
        let palette = Palette.of(settings.colorStyle)
        let shown = settings.watchlist.filter(\.showInMenuBar)
        if settings.hideQuotes || shown.isEmpty {
            button.attributedTitle = NSAttributedString(string: "")
            button.image = Self.icon
            button.contentTintColor = palette.iconTint
            button.toolTip = nil
            return
        }

        button.image = nil
        button.contentTintColor = nil
        let stale = isStale
        let text = NSMutableAttributedString()
        // 低调配色下数字变灰不显眼，另加一个标记，不靠颜色也能看出是旧价格。
        if stale { text.append(barSegment("⚠︎ ", color: palette.neutral)) }
        for (index, security) in shown.enumerated() {
            if index > 0 { text.append(barSegment("   ", color: palette.name)) }
            let quote = quotes[security.symbol]
            let name = TickerFormat.displayName(quote?.name ?? security.name, style: settings.nameStyle)
            if !name.isEmpty { text.append(barSegment(name + " ", color: palette.name)) }
            let tint = TickerFormat.tint(quote?.direction ?? .flat, style: settings.colorStyle)
            let numbersColor = stale ? palette.stale : palette.color(for: tint)
            text.append(barSegment(TickerFormat.priceAndPercent(quote), color: numbersColor))
        }
        button.attributedTitle = text
        button.toolTip = stale ? "超过一分钟没有刷新成功，显示的是旧价格" : nil
    }

    private func barSegment(_ string: String, color: NSColor) -> NSAttributedString {
        NSAttributedString(string: string, attributes: [.font: barFont, .foregroundColor: color])
    }

    /// 下拉菜单里数字的颜色；nil 表示用菜单默认的文字颜色。
    private func color(for direction: Direction) -> NSColor? {
        guard let tint = TickerFormat.tint(direction, style: settings.colorStyle) else { return nil }
        return Palette.of(settings.colorStyle).color(for: tint)
    }

    // MARK: - 下拉菜单

    func menuNeedsUpdate(_ menu: NSMenu) {
        notifier.refreshStatus()
        rebuildMenu()
    }

    private func rebuildMenu() {
        menu.removeAllItems()
        rowItems.removeAll()

        headerItem = NSMenuItem(title: headerText(), action: nil, keyEquivalent: "")
        headerItem.isEnabled = false
        menu.addItem(headerItem)
        menu.addItem(.separator())

        let list = settings.watchlist
        if list.isEmpty {
            let empty = NSMenuItem(title: "自选列表是空的，点「自选管理…」添加", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            menu.addItem(empty)
        }
        for (index, security) in list.enumerated() {
            let row = NSMenuItem(title: security.name, action: nil, keyEquivalent: "")
            row.attributedTitle = rowTitle(for: security)
            row.state = security.showInMenuBar ? .on : .off
            row.submenu = rowSubmenu(for: security, index: index, count: list.count)
            rowItems[security.symbol] = row
            menu.addItem(row)
        }

        menu.addItem(.separator())
        menu.addItem(item("自选管理…（添加、排序、提醒）", #selector(showWatchlistWindow), key: "n"))
        if let running = structures.batch {
            let progress = NSMenuItem(title: "正在重算结构 \(running.done)/\(running.total)…", action: nil, keyEquivalent: "")
            progress.isEnabled = false
            menu.addItem(progress)
        } else {
            let recompute = item("重算全部自选的结构", #selector(recomputeAllStructures))
            recompute.isEnabled = list.contains { StructureCenter.supports($0.symbol) }
            menu.addItem(recompute)
        }
        menu.addItem(.separator())
        menu.addItem(choiceItem("名称显示", choices: [
            ("全称", NameStyle.full.rawValue),
            ("简称（前两个字）", NameStyle.short.rawValue),
            ("不显示名称", NameStyle.hidden.rawValue),
        ], current: settings.nameStyle.rawValue, action: #selector(chooseNameStyle(_:))))
        menu.addItem(choiceItem("颜色", choices: [
            ("低调：暗灰，涨跌微带红绿", ColorStyle.subtle.rawValue),
            ("低调：暗灰，不分涨跌", ColorStyle.subtleMono.rawValue),
            ("醒目：红涨绿跌", ColorStyle.redUp.rawValue),
            ("醒目：绿涨红跌", ColorStyle.greenUp.rawValue),
            ("醒目：白色，不分涨跌", ColorStyle.none.rawValue),
        ], current: settings.colorStyle.rawValue, action: #selector(chooseColorStyle(_:))))
        let refreshItem = choiceItem("刷新间隔", choices: Settings.refreshChoices.map { ("\($0) 秒", String($0)) },
                                     current: String(settings.refreshSeconds), action: #selector(chooseRefresh(_:)))
        let note = NSMenuItem(title: "只在 9:25–11:30、13:00–15:00 内刷新，其他时间不刷新", action: nil, keyEquivalent: "")
        note.isEnabled = false
        refreshItem.submenu?.addItem(.separator())
        refreshItem.submenu?.addItem(note)
        menu.addItem(refreshItem)
        let hide = item("隐藏菜单栏行情", #selector(toggleHideQuotes), key: settings.hotKey.letter ?? "")
        hide.keyEquivalentModifierMask = HotKeyChoice.menuModifiers
        hide.state = settings.hideQuotes ? .on : .off
        menu.addItem(hide)
        menu.addItem(choiceItem("隐藏快捷键（全局）", choices: HotKeyChoice.allCases.map { ($0.title, $0.rawValue) },
                                current: settings.hotKey.rawValue, action: #selector(chooseHotKey(_:))))
        if let hotKeyProblem {
            let note = NSMenuItem(title: hotKeyProblem, action: nil, keyEquivalent: "")
            note.isEnabled = false
            menu.addItem(note)
        }

        if notifier.isDenied {
            menu.addItem(.separator())
            menu.addItem(item("通知权限已关闭，提醒弹不出来，点这里去系统设置开启", #selector(openNotificationSettings)))
        }

        menu.addItem(.separator())
        let login = item("开机自动启动", #selector(toggleLaunchAtLogin))
        switch SMAppService.mainApp.status {
        case .enabled: login.state = .on
        case .requiresApproval: login.state = .mixed
        default: login.state = .off
        }
        menu.addItem(login)
        let quit = NSMenuItem(title: "退出潮痕", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quit.target = NSApp
        menu.addItem(quit)
    }

    private func updateMenu() {
        headerItem.title = headerText()
        for security in settings.watchlist {
            rowItems[security.symbol]?.attributedTitle = rowTitle(for: security)
        }
    }

    private func headerText() -> String {
        var parts: [String] = []
        let symbols = Set(settings.watchlist.map(\.symbol))
        if let latest = quotes.values.filter({ symbols.contains($0.symbol) }).compactMap(\.time).max() {
            parts.append("行情时间 " + Self.timeFormatter.string(from: latest))
        }
        parts.append(MarketClock.isTradingTime() ? "交易时段" : "休市")
        if let problem { parts.append(problem) }
        return parts.joined(separator: " · ")
    }

    private func rowTitle(for security: Security) -> NSAttributedString {
        let quote = quotes[security.symbol]
        let paragraph = NSMutableParagraphStyle()
        paragraph.tabStops = [
            NSTextTab(textAlignment: .right, location: 250),
            NSTextTab(textAlignment: .right, location: 330),
            NSTextTab(textAlignment: .right, location: 400),
        ]
        let base: [NSAttributedString.Key: Any] = [.font: rowFont, .paragraphStyle: paragraph]
        let title = NSMutableAttributedString(string: quote?.name ?? security.name, attributes: base)
        if let badge = BoardBadge.attachment(for: security.symbol, font: rowFont) {
            title.append(NSAttributedString(string: " ", attributes: base))
            title.append(badge)
        }
        guard let quote, quote.hasPrice else {
            title.append(NSAttributedString(string: "\t--", attributes: base))
            return title
        }
        var numbers = base
        if let tint = color(for: quote.direction) { numbers[.foregroundColor] = tint }
        let columns = "\t\(quote.price)\t\(TickerFormat.percent(quote.changePercent))\t\(TickerFormat.signedChange(quote.change))"
        title.append(NSAttributedString(string: columns, attributes: numbers))
        if let summary = alertSummary(security) {
            var dim = base
            dim[.foregroundColor] = NSColor.secondaryLabelColor
            title.append(NSAttributedString(string: "    " + summary, attributes: dim))
        }
        return title
    }

    /// 到价提醒的简写，如「↑31.00 ↓29.00」；没设返回 nil。
    private func alertSummary(_ security: Security) -> String? {
        var parts: [String] = []
        if let rise = security.alertRise { parts.append("↑" + TickerFormat.price(rise)) }
        if let fall = security.alertFall { parts.append("↓" + TickerFormat.price(fall)) }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    /// 显示在菜单栏的票，左移、右移按菜单栏上的相邻位置算，跳过隐藏的，点一次就能看到变化；
    /// 不在菜单栏的票，上移、下移按整个列表算。
    private func rowSubmenu(for security: Security, index: Int, count: Int) -> NSMenu {
        let submenu = NSMenu()
        submenu.autoenablesItems = false
        let symbol = security.symbol
        let list = settings.watchlist

        if StructureCenter.supports(symbol) {
            submenu.addItem(item("查看结构", #selector(showStructure(_:)), symbol: symbol))
            submenu.addItem(.separator())
        }

        let toggle = item("显示在菜单栏", #selector(toggleInMenuBar(_:)), symbol: symbol)
        toggle.state = security.showInMenuBar ? .on : .off
        submenu.addItem(toggle)
        submenu.addItem(.separator())

        let top = item(security.showInMenuBar ? "移到菜单栏最左" : "移到最前", #selector(moveToFront(_:)), symbol: symbol)
        top.isEnabled = index > 0
        submenu.addItem(top)
        if security.showInMenuBar {
            let left = item("在菜单栏左移", #selector(shiftLeftInMenuBar(_:)), symbol: symbol)
            left.isEnabled = list.shiftedInMenuBar(symbol, by: -1) != list
            submenu.addItem(left)
            let right = item("在菜单栏右移", #selector(shiftRightInMenuBar(_:)), symbol: symbol)
            right.isEnabled = list.shiftedInMenuBar(symbol, by: 1) != list
            submenu.addItem(right)
        } else {
            let up = item("上移", #selector(moveUp(_:)), symbol: symbol)
            up.isEnabled = index > 0
            submenu.addItem(up)
            let down = item("下移", #selector(moveDown(_:)), symbol: symbol)
            down.isEnabled = index < count - 1
            submenu.addItem(down)
        }
        submenu.addItem(.separator())

        // 通达信自编指数在雪球上没有页面。
        if !TdxIndexes.contains(symbol) {
            submenu.addItem(item("在雪球中打开", #selector(openInXueqiu(_:)), symbol: symbol))
            submenu.addItem(.separator())
        }
        submenu.addItem(item("从自选中删除", #selector(removeSecurity(_:)), symbol: symbol))
        return submenu
    }

    private func item(_ title: String, _ action: Selector, key: String = "", symbol: String? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        item.representedObject = symbol
        return item
    }

    private func choiceItem(_ title: String, choices: [(String, String)], current: String, action: Selector) -> NSMenuItem {
        let parent = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let submenu = NSMenu()
        submenu.autoenablesItems = false
        for (label, value) in choices {
            let choice = item(label, action, symbol: value)
            choice.state = value == current ? .on : .off
            submenu.addItem(choice)
        }
        parent.submenu = submenu
        return parent
    }

    // MARK: - 操作

    @objc private func showWatchlistWindow() {
        if watchlistWindow == nil {
            let alerts = AlertSettingsAccess(
                load: { [weak self] in self?.alertPreferences() ?? .standard },
                save: { [weak self] prefs in self?.saveAlertPreferences(prefs) },
                notificationsDenied: { [weak self] in self?.notifier.isDenied ?? false },
                sendTest: { [weak self] in self?.sendTestAlert() })
            let model = WatchlistModel(
                service: service,
                load: { [weak self] in self?.settings.watchlist ?? [] },
                quote: { [weak self] symbol in self?.quotes[symbol] },
                tint: { [weak self] direction in self?.color(for: direction) },
                save: { [weak self] list, refetch in self?.saveWatchlist(list, refetch: refetch) },
                alerts: alerts,
                recompute: { [weak self] symbols in self?.recomputeStructures(symbols) },
                canRecompute: { StructureCenter.supports($0) })
            watchlistWindow = WatchlistWindowController(model: model)
        }
        notifier.refreshStatus()
        watchlistWindow?.present()
    }

    private func alertPreferences() -> AlertPreferences {
        AlertPreferences(rapidEnabled: settings.rapidEnabled, rapid: settings.rapidSettings, sound: settings.alertSound)
    }

    private func saveAlertPreferences(_ prefs: AlertPreferences) {
        settings.rapidEnabled = prefs.rapidEnabled
        settings.rapidSettings = prefs.rapid
        settings.alertSound = prefs.sound
    }

    private func sendTestAlert() {
        notifier.postTest(sound: settings.alertSound)
    }

    /// 自选管理窗口里的改动：保存并刷新菜单栏，但不回头重载窗口（窗口自己已经是最新的）。
    private func saveWatchlist(_ list: [Security], refetch: Bool) {
        let before = Set(settings.watchlist.map(\.symbol))
        let added = list.filter { !before.contains($0.symbol) }
        let kept = Set(list.map(\.symbol))
        quotes = quotes.filter { kept.contains($0.key) }
        settings.watchlist = list
        renderBar()
        rebuildMenu()
        if refetch { refresh() }
        // 新加的票在后台先算一次结构，之后由用户点重算。
        structures.enqueue(added)
    }

    // MARK: - 结构

    @objc private func showStructure(_ sender: NSMenuItem) {
        guard let symbol = sender.representedObject as? String,
              let security = settings.watchlist.first(where: { $0.symbol == symbol })
        else { return }
        if let open = structureWindows[symbol] {
            open.present()
            return
        }
        let controller = StructureWindowController(security: security, center: structures)
        controller.onClose = { [weak self] in self?.structureWindows[symbol] = nil }
        structureWindows[symbol] = controller
        controller.present()
    }

    @objc private func recomputeAllStructures() {
        structures.enqueue(settings.watchlist)
    }

    private func recomputeStructures(_ symbols: Set<String>) {
        structures.enqueue(settings.watchlist.filter { symbols.contains($0.symbol) })
    }

    @objc private func structureBatchChanged() {
        watchlistWindow?.model.structureNote = structures.batchNote()
        rebuildMenu()
    }

    @objc private func toggleInMenuBar(_ sender: NSMenuItem) {
        guard let symbol = sender.representedObject as? String else { return }
        var list = settings.watchlist
        guard let index = list.firstIndex(where: { $0.symbol == symbol }) else { return }
        list[index].showInMenuBar.toggle()
        settings.watchlist = list
        watchlistChanged(refetch: false)
    }

    @objc private func moveToFront(_ sender: NSMenuItem) { reorder(sender) { $0.movedToFront($1) } }
    @objc private func shiftLeftInMenuBar(_ sender: NSMenuItem) { reorder(sender) { $0.shiftedInMenuBar($1, by: -1) } }
    @objc private func shiftRightInMenuBar(_ sender: NSMenuItem) { reorder(sender) { $0.shiftedInMenuBar($1, by: 1) } }
    @objc private func moveUp(_ sender: NSMenuItem) { reorder(sender) { $0.shifted($1, by: -1) } }
    @objc private func moveDown(_ sender: NSMenuItem) { reorder(sender) { $0.shifted($1, by: 1) } }

    private func reorder(_ sender: NSMenuItem, _ change: ([Security], String) -> [Security]) {
        guard let symbol = sender.representedObject as? String else { return }
        let list = settings.watchlist
        let reordered = change(list, symbol)
        guard reordered != list else { return }
        settings.watchlist = reordered
        watchlistChanged(refetch: false)
    }

    @objc private func removeSecurity(_ sender: NSMenuItem) {
        guard let symbol = sender.representedObject as? String else { return }
        settings.watchlist = settings.watchlist.filter { $0.symbol != symbol }
        quotes[symbol] = nil
        watchlistChanged(refetch: false)
    }

    @objc private func openInXueqiu(_ sender: NSMenuItem) {
        guard let symbol = sender.representedObject as? String,
              let url = URL(string: "https://xueqiu.com/S/" + symbol.uppercased())
        else { return }
        NSWorkspace.shared.open(url)
    }

    @objc private func chooseNameStyle(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let style = NameStyle(rawValue: raw) else { return }
        settings.nameStyle = style
        renderBar()
    }

    @objc private func chooseColorStyle(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let style = ColorStyle(rawValue: raw) else { return }
        settings.colorStyle = style
        renderBar()
    }

    @objc private func chooseRefresh(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let seconds = Int(raw) else { return }
        settings.refreshSeconds = seconds
        refresh()
    }

    @objc private func toggleHideQuotes() {
        settings.hideQuotes.toggle()
        renderBar()
        if !settings.hideQuotes { releaseHeldAlerts() }
    }

    @objc private func openNotificationSettings() {
        Notifier.openNotificationSettings()
    }

    @objc private func chooseHotKey(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let choice = HotKeyChoice(rawValue: raw) else { return }
        settings.hotKey = choice
        registerHotKey()
        renderBar()
    }

    @objc private func toggleLaunchAtLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            let alert = NSAlert()
            alert.messageText = "无法更改开机自动启动"
            alert.informativeText = error.localizedDescription
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
        }
        if SMAppService.mainApp.status == .requiresApproval {
            SMAppService.openSystemSettingsLoginItems()
        }
    }

    /// 下拉菜单里的改动：刷新菜单栏，并让打开着的自选管理窗口同步。
    private func watchlistChanged(refetch: Bool) {
        renderBar()
        rebuildMenu()
        watchlistWindow?.model.reload()
        if refetch { refresh() }
    }
}
