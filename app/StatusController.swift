import AppKit
import TidemarkCore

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
    /// 市场概况单独交付，慢的时候不拖住自选报价。nil 表示还没取过。
    private var market: MarketOverview?
    private var marketTask: Task<Void, Never>?
    private var jobs: RefreshJobs?
    private var generation = 0

    private var headerItem = NSMenuItem()
    private var breadthItem = NSMenuItem()
    private var turnoverItem = NSMenuItem()
    /// 一只票可能在下拉菜单的几节里各有一行。
    private var rowItems: [String: [NSMenuItem]] = [:]
    private var watchlistWindow: WatchlistWindowController?
    private var settingsWindow: SettingsWindowController?
    private var hotKey: GlobalHotKey?
    private var hotKeyProblem: String?
    private var menuHotKey: GlobalHotKey?
    private var menuHotKeyProblem: String?
    /// 下拉菜单开着没有；展开菜单的快捷键按下时据此决定展开还是收起。
    private var menuIsOpen = false
    private let notifier = Notifier()
    private let structures = StructureCenter()
    private let threeDayLows = ThreeDayLows()
    private var barsTimer: Timer?
    private var barsTask: Task<Void, Never>?
    /// 下一次该补分钟线的时刻；nil 表示这次启动后还没补成过。
    private var barsDue: Date?
    private var structureWindows: [String: StructureWindowController] = [:]
    private var monitor = AlertMonitor()
    /// 隐藏行情期间触发的提醒，等重新显示时再发。
    private var heldAlerts: [(event: AlertEvent, time: Date)] = []

    private let barFont = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
    private let rowFont = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .regular)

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
        notifier.onStatusChange = { [weak self] in self?.settingsWindow?.model.reload() }
        threeDayLows.onChange = { [weak self] in
            self?.updateMenu()
            self?.watchlistWindow?.model.quotesChanged()
        }
        structures.onDailyHistoryChanged = { [weak self] symbol in
            self?.threeDayLows.historyChanged(symbol)
        }
        notifier.setUp()
        DockPresence.icon = settings.appIcon
        registerHotKey()
        registerMenuHotKey()
        renderBar()
        rebuildMenu()
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(systemDidWake),
            name: NSWorkspace.didWakeNotification, object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(structureBatchChanged),
            name: .structureBatchChanged, object: structures)
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(watchlistChangedElsewhere),
            name: WatchlistSync.changedNotification(domain: Bundle.main.bundleIdentifier ?? WatchlistSync.domain),
            object: nil)
        refresh()
        updateBarsIfDue()
    }

    /// tidemark-cli 改了自选（比如写入到价提醒）之后，菜单和打开着的自选管理窗口重新读一遍。
    @objc private func watchlistChangedElsewhere() {
        watchlistChanged(refetch: false)
    }

    /// 注册隐藏行情的全局快捷键；先注销旧的，再按设置注册新的。
    private func registerHotKey() {
        hotKey = nil
        (hotKey, hotKeyProblem) = register(settings.hotKey, name: "隐藏快捷键") { [weak self] in self?.toggleHideQuotes() }
    }

    /// 注册展开、收起下拉菜单的全局快捷键；先注销旧的，再按设置注册新的。
    private func registerMenuHotKey() {
        menuHotKey = nil
        (menuHotKey, menuHotKeyProblem) = register(settings.menuHotKey, name: "展开菜单快捷键") { [weak self] in self?.toggleMenu() }
    }

    /// 关闭时什么也不注册；没注册上（被别的程序占用）时返回说明。录快捷键期间不注册。
    private func register(_ shortcut: Shortcut?, name: String,
                          action: @escaping @MainActor () -> Void) -> (GlobalHotKey?, String?) {
        guard let shortcut, !hotKeysSuspended else { return (nil, nil) }
        guard let hotKey = GlobalHotKey(keyCode: UInt32(shortcut.keyCode), modifiers: shortcut.carbonModifiers, action: action) else {
            NSLog("潮痕：%@ %@ 注册失败", name, shortcut.displayTitle)
            return (nil, "\(shortcut.displayTitle) 已被其他程序占用，请换一个")
        }
        NSLog("潮痕：%@ %@ 已注册", name, shortcut.displayTitle)
        return (hotKey, nil)
    }

    /// 设置窗口录快捷键时先注销两个全局快捷键：不然按下现有的组合会被它们截走，窗口收不到。录完再注册回来。
    private var hotKeysSuspended = false

    private func suspendHotKeys(_ suspended: Bool) {
        guard suspended != hotKeysSuspended else { return }
        hotKeysSuspended = suspended
        registerHotKey()
        registerMenuHotKey()
    }

    /// 菜单没开就展开，开着就收起。展开放到下一轮主循环：菜单打开后会一直占着主循环到关上，
    /// 不在快捷键的事件处理里等它。
    private func toggleMenu() {
        if menuIsOpen {
            menu.cancelTracking()
        } else {
            DispatchQueue.main.async { [weak self] in self?.statusItem.button?.performClick(nil) }
        }
    }

    // MARK: - 刷新

    private func refresh() {
        timer?.invalidate()
        fetchTask?.cancel()
        marketTask?.cancel()
        jobs?.cancel()
        generation += 1
        let current = generation
        let symbols = settings.watchlist.map(\.symbol)
        let jobs = service.refresh(symbols)
        self.jobs = jobs
        fetchTask = Task { [weak self] in
            let outcome: Result<[String: Quote], Error>
            do {
                outcome = .success(try await jobs.quotes.value)
            } catch {
                outcome = .failure(error)
            }
            guard let self, current == self.generation else { return }
            self.apply(outcome, requested: symbols)
            self.scheduleNext()
        }
        marketTask = Task { [weak self] in
            let fresh = await jobs.market.value
            guard let self, current == self.generation else { return }
            self.market = (self.market ?? MarketOverview()).merging(fresh)
            self.updateMenu()
        }
    }

    private func apply(_ outcome: Result<[String: Quote], Error>, requested: [String]) {
        switch outcome {
        case .success(let fresh):
            quotes.merge(fresh) { $1 }
            lastUpdate = Date()
            threeDayLows.update(symbols: settings.watchlist.map(\.symbol), quotes: quotes)
            for (symbol, controller) in structureWindows {
                if let quote = fresh[symbol] { controller.updateQuote(quote) }
            }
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
        updateBarsIfDue()
    }

    /// 收盘后 2 分钟把自选的分钟线取回来并入缓存，只取数、不算结构（用户 2026-12-13）。
    /// 分钟线只能取到最近 800 根，靠每天接一次把历史延续下去。启动时先补一次；
    /// 睡眠时错过的，唤醒后补；没取全的不记成已补，下次启动、唤醒或收盘后再取。
    private func updateBarsIfDue() {
        barsTimer?.invalidate()
        let now = Date()
        let next = MarketClock.nextBarsUpdate(after: now)
        if barsTask == nil, barsDue.map({ now >= $0 }) ?? true {
            let list = settings.watchlist
            barsTask = Task { [weak self] in
                guard let complete = await self?.structures.updateBars(list) else { return }
                self?.barsTask = nil
                if complete { self?.barsDue = next }
            }
        }
        let timer = Timer(fire: next, interval: 0, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.updateBarsIfDue() }
        }
        RunLoop.main.add(timer, forMode: .common)
        barsTimer = timer
    }

    // MARK: - 菜单栏

    private func renderBar() {
        guard let button = statusItem.button else { return }
        let palette = Palette.of(settings.colorStyle)
        let shown = settings.watchlist.filter(\.showInMenuBar)
        if settings.hideQuotes || shown.isEmpty {
            button.attributedTitle = NSAttributedString(string: "")
            button.image = MenuBarIcon.image(tint: palette.iconTint)
            button.contentTintColor = nil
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

    /// 带涨跌意思的数做成色块时的底色，按配色；不分涨跌的配色和平盘用灰色块。下拉菜单和自选管理窗口共用。
    private func chipFill(for direction: Direction) -> NSColor {
        Palette.of(settings.colorStyle).chipFill(for: TickerFormat.tint(direction, style: settings.colorStyle))
    }

    /// 下拉菜单里带涨跌意思的数做成色块。
    private func chip(_ text: String, _ direction: Direction, minWidth: CGFloat = 0) -> NSAttributedString {
        MenuChip.attachment(text, fill: chipFill(for: direction), minWidth: minWidth, alignedTo: rowFont)
    }

    // MARK: - 下拉菜单

    /// 菜单开着时系统不把全局快捷键交给潮痕，而是存着、等菜单关上再交（2026-12-09 实测：开着时按三下，
    /// 要按三次 Esc，每关一次存着的那下又把菜单打开）。所以打开时先注销展开菜单的快捷键，让这个组合作为
    /// 普通按键到菜单里，由隐藏的「收起菜单」项接住；关上后再注册回来。
    func menuWillOpen(_ menu: NSMenu) {
        guard menu === self.menu else { return }
        menuIsOpen = true
        menuHotKey = nil
    }

    func menuDidClose(_ menu: NSMenu) {
        guard menu === self.menu else { return }
        menuIsOpen = false
        registerMenuHotKey()
    }

    @objc private func closeMenu() {
        // 选中菜单项后菜单自己会关上，这里不用做什么。
    }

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

        breadthItem = infoItem(breadthTitle())
        menu.addItem(breadthItem)
        turnoverItem = infoItem(turnoverTitle())
        menu.addItem(turnoverItem)
        menu.addItem(.separator())

        let list = settings.watchlist
        let sections = settings.watchlistGroups.menuSections(list)
        if list.isEmpty || sections.isEmpty {
            let title = list.isEmpty ? "自选列表是空的，点「自选管理…」添加" : "没有显示在下拉菜单的票，在「自选管理…」里勾选「下拉菜单」"
            let empty = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            empty.isEnabled = false
            menu.addItem(empty)
        }
        // 按自选管理窗口顶上分组的顺序，每组只出勾选了「下拉菜单」的票；不在任何分组的放在最后的「未分组」。
        for (index, section) in sections.enumerated() {
            if index > 0 { menu.addItem(.separator()) }
            menu.addItem(sectionHeader(section.title))
            for security in section.members {
                let row = NSMenuItem(title: security.name, action: nil, keyEquivalent: "")
                row.attributedTitle = rowTitle(for: security)
                row.state = security.showInMenuBar ? .on : .off
                row.submenu = rowSubmenu(for: security, in: section)
                rowItems[security.symbol, default: []].append(row)
                menu.addItem(row)
            }
        }

        menu.addItem(.separator())
        menu.addItem(item("自选管理…（添加、分组、排序、提醒）", #selector(showWatchlistWindow), key: "n"))
        if let running = structures.batch {
            let progress = NSMenuItem(title: "正在重算结构 \(running.done)/\(running.total)…", action: nil, keyEquivalent: "")
            progress.isEnabled = false
            menu.addItem(progress)
        } else {
            let recompute = item("重算全部自选的结构", #selector(recomputeAllStructures))
            recompute.isEnabled = list.contains { StructureCenter.supports($0.symbol) }
            menu.addItem(recompute)
        }
        // 异常状态留在菜单里，点了去能处理的地方。
        if notifier.isDenied || hotKeyProblem != nil || menuHotKeyProblem != nil {
            menu.addItem(.separator())
            if notifier.isDenied {
                menu.addItem(item("通知权限已关闭，提醒弹不出来，点这里去系统设置开启", #selector(openNotificationSettings)))
            }
            if hotKeyProblem != nil {
                menu.addItem(item("隐藏快捷键 \(settings.hotKey?.displayTitle ?? "") 已被其他程序占用，点这里去设置里换一个",
                                  #selector(showSettingsWindow)))
            }
            if menuHotKeyProblem != nil {
                menu.addItem(item("展开菜单快捷键 \(settings.menuHotKey?.displayTitle ?? "") 已被其他程序占用，点这里去设置里换一个",
                                  #selector(showSettingsWindow)))
            }
        }

        menu.addItem(.separator())
        menu.addItem(item("设置…", #selector(showSettingsWindow), key: ","))
        // 看不见的一项，快捷键和展开菜单的一样：菜单开着时再按一次，由它收起菜单。
        if let shortcut = settings.menuHotKey, let key = shortcut.menuKeyEquivalent {
            let close = item("收起菜单", #selector(closeMenu), key: key)
            close.keyEquivalentModifierMask = shortcut.menuModifierMask
            close.isHidden = true
            close.allowsKeyEquivalentWhenHidden = true
            menu.addItem(close)
        }
        let quit = NSMenuItem(title: "退出潮痕", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quit.target = NSApp
        menu.addItem(quit)

        // 有勾选的项时菜单留出勾选列，普通项的文字往右挪；市场概况跟着对齐。
        let checked = menu.items.contains { $0.state != .off }
        for item in [breadthItem, turnoverItem] { (item.view as? MenuTextView)?.checkColumn = checked }
    }

    private func updateMenu() {
        headerItem.title = headerText()
        (breadthItem.view as? MenuTextView)?.text = breadthTitle()
        (turnoverItem.view as? MenuTextView)?.text = turnoverTitle()
        for security in settings.watchlist {
            let title = rowTitle(for: security)
            rowItems[security.symbol]?.forEach { $0.attributedTitle = title }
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

    private func sectionHeader(_ title: String) -> NSMenuItem {
        if #available(macOS 14, *) { return .sectionHeader(title: title) }
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }

    /// 只用来看的一行：用自定义视图显示，不被调淡，也不高亮、不响应点击。
    private func infoItem(_ text: NSAttributedString) -> NSMenuItem {
        let item = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        item.isEnabled = false
        let view = MenuTextView()
        view.text = text
        item.view = view
        return item
    }

    /// 市场概况第一行：沪深两市的上涨、下跌家数，家数放在色块里，红涨绿跌跟着配色走。
    private func breadthTitle() -> NSAttributedString {
        let base = marketAttributes()
        guard let breadth = market?.breadth else {
            return NSAttributedString(string: market == nil ? "涨跌家数正在获取…" : "涨跌家数取不到", attributes: base)
        }
        let title = NSMutableAttributedString()
        for (label, count, direction) in [("上涨 ", breadth.up, Direction.up), ("　　下跌 ", breadth.down, .down)] {
            title.append(NSAttributedString(string: label, attributes: base))
            title.append(chip(String(count), direction))
        }
        return title
    }

    /// 市场概况第二行：两市成交额，和昨天同一时刻、昨天全天比。「放量 / 缩量 + 金额」放在色块里，放量算涨、缩量算跌。
    private func turnoverTitle() -> NSAttributedString {
        let base = marketAttributes()
        guard let market, let turnover = market.turnover else {
            return NSAttributedString(string: market == nil ? "两市成交额正在获取…" : "两市成交额取不到", attributes: base)
        }
        let title = NSMutableAttributedString(string: "两市成交 " + TickerFormat.turnover(turnover), attributes: base)
        if let comparison = market.comparison {
            let label = comparison.wholeDay ? "较昨日" : "较昨日同时"
            title.append(NSAttributedString(string: "　" + label + " ", attributes: base))
            title.append(chip(TickerFormat.turnoverChange(now: turnover, previous: comparison.previousSameTime),
                              TickerFormat.turnoverTrend(now: turnover, previous: comparison.previousSameTime)))
            title.append(NSAttributedString(string: "　昨日 " + TickerFormat.turnover(comparison.previousTotal), attributes: base))
        } else {
            title.append(NSAttributedString(string: "　昨日成交取不到", attributes: base))
        }
        return title
    }

    /// 市场概况的文字：和自选行同一字体，颜色写明，自定义视图里不会跟着菜单变灰。
    private func marketAttributes() -> [NSAttributedString.Key: Any] {
        [.font: rowFont, .foregroundColor: NSColor.labelColor]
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
        if security.hasPriceAlert {
            title.append(NSAttributedString(string: " ", attributes: base))
            title.append(AlertBadge.attachment(font: rowFont))
        }
        // 3 日新低随行情出现、消失，放在最后，不挪动前面两个标记的位置。
        if threeDayLows.marked.contains(security.symbol) {
            title.append(NSAttributedString(string: " ", attributes: base))
            title.append(ThreeDayLowBadge.attachment(fill: chipFill(for: .down), font: rowFont))
        }
        guard let quote, quote.hasPrice else {
            title.append(NSAttributedString(string: "\t--", attributes: base))
            return title
        }
        // 现价、涨跌额用菜单的文字颜色，和名称一样亮；涨跌幅放进色块，颜色只在色块上（见 MenuChip）。
        title.append(NSAttributedString(string: "\t\(quote.price)\t", attributes: base))
        title.append(chip(TickerFormat.percent(quote.changePercent), quote.direction, minWidth: MenuChip.percentWidth))
        title.append(NSAttributedString(string: "\t" + TickerFormat.signedChange(quote.change), attributes: base))
        return title
    }

    /// 显示在菜单栏的票，左移、右移按菜单栏上的相邻位置算，跳过隐藏的，点一次就能看到变化；
    /// 不在菜单栏的票，上移、下移在下拉菜单的这一节里算：分组按组内顺序，「未分组」按自选列表的顺序，都跳过这一节里没有的票。
    private func rowSubmenu(for security: Security, in section: MenuSection) -> NSMenu {
        let submenu = NSMenu()
        submenu.autoenablesItems = false
        let symbol = security.symbol
        let row = MenuRow(symbol: symbol, groupID: section.groupID, members: Set(section.members.map(\.symbol)))
        let list = settings.watchlist

        if StructureCenter.supports(symbol) {
            submenu.addItem(item("查看结构", #selector(showStructure(_:)), symbol: symbol))
            submenu.addItem(.separator())
        }

        let toggle = item("显示在菜单栏", #selector(toggleInMenuBar(_:)), symbol: symbol)
        toggle.state = security.showInMenuBar ? .on : .off
        submenu.addItem(toggle)
        submenu.addItem(.separator())

        if security.showInMenuBar {
            let top = item("移到菜单栏最左", #selector(moveToFront(_:)), row: row)
            top.isEnabled = list.first?.symbol != symbol
            submenu.addItem(top)
            let left = item("在菜单栏左移", #selector(shiftLeftInMenuBar(_:)), row: row)
            left.isEnabled = list.shiftedInMenuBar(symbol, by: -1) != list
            submenu.addItem(left)
            let right = item("在菜单栏右移", #selector(shiftRightInMenuBar(_:)), row: row)
            right.isEnabled = list.shiftedInMenuBar(symbol, by: 1) != list
            submenu.addItem(right)
        } else {
            let top = item("移到最前", #selector(moveToFront(_:)), row: row)
            top.isEnabled = section.members.first?.symbol != symbol
            submenu.addItem(top)
            let up = item("上移", #selector(moveUp(_:)), row: row)
            up.isEnabled = section.members.first?.symbol != symbol
            submenu.addItem(up)
            let down = item("下移", #selector(moveDown(_:)), row: row)
            down.isEnabled = section.members.last?.symbol != symbol
            submenu.addItem(down)
        }
        submenu.addItem(.separator())

        // 通达信自编指数在雪球上没有页面。
        if !TdxIndexes.contains(symbol) {
            submenu.addItem(item("在雪球中打开", #selector(openInXueqiu(_:)), symbol: symbol))
            submenu.addItem(.separator())
        }
        submenu.addItem(item("从自选中删除", #selector(removeSecurity(_:)), symbol: symbol))

        // 到价提醒的价格和备注（买入计划）放在最下面，备注再长也不挪动上面各项的位置；自选行上只有铃铛标记。
        if let summary = security.alertSummary {
            let text = security.alertNote.map { summary + "\n" + $0 } ?? summary
            let alertItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
            alertItem.isEnabled = false
            let view = MenuTextView(wrapWidth: 300)
            view.text = NSAttributedString(string: text, attributes: [.font: NSFont.menuFont(ofSize: 0), .foregroundColor: NSColor.labelColor])
            alertItem.view = view
            submenu.addItem(.separator())
            submenu.addItem(alertItem)
        }

        // 备注和普通项的文字左边对齐，同主菜单的市场概况。
        let checked = submenu.items.contains { $0.state != .off }
        for entry in submenu.items { (entry.view as? MenuTextView)?.checkColumn = checked }
        return submenu
    }

    private func item(_ title: String, _ action: Selector, key: String = "", symbol: String? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        item.representedObject = symbol
        return item
    }

    /// 排序用的菜单项要知道是从哪一节点开的：同一只票可能在几个分组里。
    private func item(_ title: String, _ action: Selector, row: MenuRow) -> NSMenuItem {
        let item = item(title, action)
        item.representedObject = row
        return item
    }

    // MARK: - 操作

    @objc private func showWatchlistWindow() {
        if watchlistWindow == nil {
            let access = WatchlistAccess(
                load: { [weak self] in self?.settings.watchlist ?? [] },
                loadGroups: { [weak self] in self?.settings.watchlistGroups ?? WatchlistGroups() },
                quote: { [weak self] symbol in self?.quotes[symbol] },
                chipFill: { [weak self] direction in self?.chipFill(for: direction) ?? .gray },
                isThreeDayLow: { [weak self] symbol in self?.threeDayLows.marked.contains(symbol) ?? false },
                save: { [weak self] list, refetch in self?.saveWatchlist(list, refetch: refetch) },
                saveGroups: { [weak self] groups in self?.saveGroups(groups) },
                recompute: { [weak self] symbols in self?.recomputeStructures(symbols) },
                canRecompute: { StructureCenter.supports($0) },
                openStructure: { [weak self] symbol in self?.openStructure(symbol) })
            watchlistWindow = WatchlistWindowController(model: WatchlistModel(service: service, access: access))
        }
        watchlistWindow?.present()
    }

    /// 主菜单的「设置…」也走这里。
    @objc func showSettingsWindow() {
        if settingsWindow == nil {
            let access = PreferencesAccess(
                load: { [settings] in settings.preferences },
                save: { [weak self] prefs in self?.savePreferences(prefs) },
                hotKeyProblem: { [weak self] in self?.hotKeyProblem },
                menuHotKeyProblem: { [weak self] in self?.menuHotKeyProblem },
                suspendHotKeys: { [weak self] suspended in self?.suspendHotKeys(suspended) },
                notificationsDenied: { [weak self] in self?.notifier.isDenied ?? false },
                sendTestAlert: { [weak self] in self?.sendTestAlert() })
            settingsWindow = SettingsWindowController(model: SettingsModel(access: access))
        }
        notifier.refreshStatus()
        settingsWindow?.present()
    }

    /// 设置窗口里的改动：保存，菜单栏、全局快捷键、刷新定时立即跟着变。
    private func savePreferences(_ new: Preferences) {
        let old = settings.preferences
        settings.nameStyle = new.nameStyle
        settings.colorStyle = new.colorStyle
        settings.refreshSeconds = new.refreshSeconds
        settings.hideQuotes = new.hideQuotes
        settings.hotKey = new.hotKey
        settings.menuHotKey = new.menuHotKey
        settings.appIcon = new.appIcon
        settings.rapidEnabled = new.rapidEnabled
        settings.rapidSettings = new.rapid
        settings.alertSound = new.alertSound
        if new.hotKey != old.hotKey { registerHotKey() }
        if new.menuHotKey != old.menuHotKey { registerMenuHotKey() }
        if new.appIcon != old.appIcon { DockPresence.icon = new.appIcon }
        renderBar()
        // 自选管理窗口里现价的颜色跟着配色走。
        if new.colorStyle != old.colorStyle { watchlistWindow?.model.quotesChanged() }
        if old.hideQuotes, !new.hideQuotes { releaseHeldAlerts() }
        if new.refreshSeconds != old.refreshSeconds { refresh() }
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

    /// 自选管理窗口里改了分组：保存并重画下拉菜单。
    private func saveGroups(_ groups: WatchlistGroups) {
        settings.watchlistGroups = groups
        rebuildMenu()
    }

    // MARK: - 结构

    @objc private func showStructure(_ sender: NSMenuItem) {
        guard let symbol = sender.representedObject as? String else { return }
        openStructure(symbol)
    }

    /// 打开一只票的结构窗口，已经开着的拿到前面。下拉菜单的「查看结构」和自选管理窗口里双击都走这里。
    private func openStructure(_ symbol: String) {
        guard StructureCenter.supports(symbol),
              let security = settings.watchlist.first(where: { $0.symbol == symbol })
        else { return }
        if let open = structureWindows[symbol] {
            open.present()
            return
        }
        let controller = StructureWindowController(security: security, center: structures)
        if let quote = quotes[symbol] { controller.updateQuote(quote) }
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

    @objc private func shiftLeftInMenuBar(_ sender: NSMenuItem) { reorder(sender) { $0.shiftedInMenuBar($1, by: -1) } }
    @objc private func shiftRightInMenuBar(_ sender: NSMenuItem) { reorder(sender) { $0.shiftedInMenuBar($1, by: 1) } }

    /// 显示在菜单栏的票移到菜单栏最左（自选列表最前）；不在菜单栏的移到这一节的最前。
    @objc private func moveToFront(_ sender: NSMenuItem) {
        guard let row = sender.representedObject as? MenuRow else { return }
        let shown = settings.watchlist.first { $0.symbol == row.symbol }?.showInMenuBar ?? false
        if let id = row.groupID, !shown {
            regroup { $0.movingToFront(row.symbol, in: id) }
        } else {
            reorder(sender) { $0.movedToFront($1) }
        }
    }

    @objc private func moveUp(_ sender: NSMenuItem) { shiftInSection(sender, by: -1) }
    @objc private func moveDown(_ sender: NSMenuItem) { shiftInSection(sender, by: 1) }

    private func shiftInSection(_ sender: NSMenuItem, by offset: Int) {
        guard let row = sender.representedObject as? MenuRow else { return }
        if let id = row.groupID {
            regroup { $0.shifting(row.symbol, in: id, by: offset, among: row.members) }
        } else {
            reorder(sender) { $0.shifted($1, by: offset, among: row.members) }
        }
    }

    private func reorder(_ sender: NSMenuItem, _ change: ([Security], String) -> [Security]) {
        guard let symbol = (sender.representedObject as? MenuRow)?.symbol ?? sender.representedObject as? String else { return }
        let list = settings.watchlist
        let reordered = change(list, symbol)
        guard reordered != list else { return }
        settings.watchlist = reordered
        watchlistChanged(refetch: false)
    }

    private func regroup(_ change: (WatchlistGroups) -> WatchlistGroups) {
        let groups = settings.watchlistGroups
        let changed = change(groups)
        guard changed != groups else { return }
        settings.watchlistGroups = changed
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

    /// 全局快捷键按下：隐藏或重新显示行情，开着的设置窗口跟着变。
    private func toggleHideQuotes() {
        settings.hideQuotes.toggle()
        renderBar()
        if !settings.hideQuotes { releaseHeldAlerts() }
        settingsWindow?.model.reload()
    }

    @objc private func openNotificationSettings() {
        Notifier.openNotificationSettings()
    }

    /// 下拉菜单里的改动：刷新菜单栏，并让打开着的自选管理窗口同步。
    private func watchlistChanged(refetch: Bool) {
        renderBar()
        rebuildMenu()
        watchlistWindow?.model.reload()
        if refetch { refresh() }
    }
}

/// 下拉菜单里一只票的一行是从哪一节点开的：groupID 为 nil 是「未分组」；members 是这一节显示的票。
private struct MenuRow {
    let symbol: String
    let groupID: String?
    let members: Set<String>
}

/// 菜单里的文字视图默认跟着菜单的半透明效果混色，画进去的色块会被整体提亮（市场概况的暗红色块显示成粉色，
/// 用户 2026-12-11 截图）；关掉混色，色块和自选行里的一样。
private final class SolidLabel: NSTextField {
    override var allowsVibrancy: Bool { false }
}

/// 下拉菜单里只用来看的一行字。停用的菜单项系统会整行调淡，标题里写明文字颜色也一样（用户 2026-12-09 指出市场概况看不清），
/// 所以放进自定义视图：不调淡，不高亮，点了也不收起菜单。
/// 文字左边和普通菜单项的文字对齐：菜单有勾选列时留 24，没有时留 15（2026-12-09 在 macOS 15 上弹出菜单截图量的）。
private final class MenuTextView: NSView {
    private let label: SolidLabel
    private var leading: NSLayoutConstraint!
    /// 超过这个宽度就换行，行高跟着字数变；nil 时只显示一行。
    private let wrapWidth: CGFloat?

    init(wrapWidth: CGFloat? = nil) {
        self.wrapWidth = wrapWidth
        label = wrapWidth == nil ? SolidLabel(labelWithString: "") : SolidLabel(wrappingLabelWithString: "")
        super.init(frame: NSRect(x: 0, y: 0, width: 200, height: 22))
        autoresizingMask = .width
        label.translatesAutoresizingMaskIntoConstraints = false
        if wrapWidth == nil { label.lineBreakMode = .byClipping }
        addSubview(label)
        leading = label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 24)
        NSLayoutConstraint.activate([leading, label.centerYAnchor.constraint(equalTo: centerYAnchor)])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    var text: NSAttributedString {
        get { label.attributedStringValue }
        set {
            label.attributedStringValue = newValue
            // 短的不撑到换行宽度；NSTextField 左右各留 2 点。
            if let wrapWidth { label.preferredMaxLayoutWidth = min(wrapWidth, ceil(newValue.size().width) + 4) }
            fitWidth()
        }
    }

    var checkColumn = true {
        didSet {
            leading.constant = checkColumn ? 24 : 15
            fitWidth()
        }
    }

    /// 菜单按各项视图的宽度定宽，这一行的字要放得下；换行时上下各留 4 点。
    private func fitWidth() {
        let size = label.fittingSize
        let height = wrapWidth == nil ? frame.height : ceil(size.height) + 8
        setFrameSize(NSSize(width: ceil(leading.constant + size.width + 14), height: height))
    }
}
