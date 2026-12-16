import AppKit
import TidemarkCore
import WebKit

/// 一只票的结构窗口：原生窗口里嵌入 chart/web 的图表页（K 线、均线、成交量、MACD、笔、线段、中枢、画图与导出）。
/// 打开时先显示上次算好的结果；没有就算一次。页面里点「重算」、导出画图都通过消息回到这里处理。
/// 沪深京 K 线随报价更新，通达信自编指数每 5 秒刷新。只重算均线、MACD。
/// Tab 由页面自己处理；Caps Lock 的灯由这里读系统状态告诉页面：灯灭显示结构，灯亮隐藏。
@MainActor
final class StructureWindowController: NSWindowController, NSWindowDelegate, WKNavigationDelegate {
    let security: Security
    private let center: StructureCenter
    private let webView: WKWebView
    private var pageReady = false
    private var hasView = false
    private var pending: Data?
    /// 页面上正在显示的结构；最新 K 线接在它后面。
    private var view: Data?
    /// 每次换上新的结构加一，取回来时结构已换掉的最新 K 线丢掉不用。
    private var generation = 0
    private var level = "30m"
    /// 通达信自编指数休市时每个级别只取一次。
    private var liveFetched: Set<String> = []
    private var liveInFlight = false
    /// 取数途中切了级别或换了结构：这次取完马上再取一次。
    private var liveAgain = false
    private var liveTimer: Timer?
    private var usesQuote: Bool { !TdxIndexes.contains(security.symbol) }
    private var visible: Bool { window?.occlusionState.contains(.visible) == true }
    private var quote: Quote?
    private var minutes: LiveMinutes?
    private var minuteTask: Task<Void, Never>?
    private var checkDailyOnOpen = true
    private var dailyInFlight = false
    private var dailyPending = false
    private var dailyFetchedAt: Date?
    private var openingFailure: String?
    private var dailyNote: String?
    private var levelNote: String?
    private static let liveInterval: TimeInterval = 5
    private var flagsMonitor: Any?
    private var observers: [NSObjectProtocol] = []
    var onClose: (() -> Void)?

    private static let background = NSColor(srgbRed: 0x17 / 255.0, green: 0x18 / 255.0, blue: 0x1A / 255.0, alpha: 1)

    init(security: Security, center: StructureCenter) {
        self.security = security
        self.center = center

        let contents = WKUserContentController()
        let configuration = WKWebViewConfiguration()
        configuration.userContentController = contents
        webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 1200, height: 760), configuration: configuration)
        webView.isHidden = true  // 页面画好前先不显示，免得闪一下白底

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1200, height: 760),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false)
        window.title = "\(security.name) · 结构"
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = Self.background
        window.minSize = NSSize(width: 760, height: 480)
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.contentView = webView
        super.init(window: window)

        window.delegate = self
        webView.navigationDelegate = self
        contents.add(MessageProxy { [weak self] body in self?.receive(body) }, name: "tidemark")
        observe()
        loadPage()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func present() {
        if window?.isVisible != true {
            window?.setFrameAutosaveName("TidemarkStructureWindow")
            if window?.frameAutosaveName.isEmpty != false { window?.center() }
        }
        DockPresence.show()
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(webView)
    }

    // MARK: - 页面

    private func loadPage() {
        guard let index = Self.pageURL() else {
            webView.isHidden = false
            webView.loadHTMLString("<body style='background:#17181a;color:#cfd0d2;font:13px -apple-system'>找不到结构页面文件</body>", baseURL: nil)
            return
        }
        webView.loadFileURL(index, allowingReadAccessTo: index.deletingLastPathComponent())
    }

    /// 打包后的页面在 app 的 Resources/chart/web；直接从源码运行时用仓库里的 chart/web。
    private static func pageURL() -> URL? {
        let fm = FileManager.default
        if let resources = Bundle.main.resourceURL {
            let bundled = resources.appendingPathComponent("chart/web/index.html")
            if fm.fileExists(atPath: bundled.path) { return bundled }
        }
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("web/index.html")
        return fm.fileExists(atPath: source.path) ? source : nil
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        webView.isHidden = false
        window?.makeFirstResponder(webView)
    }

    private func receive(_ body: Any) {
        guard let message = body as? [String: Any], let type = message["type"] as? String else { return }
        switch type {
        case "ready":
            pageReady = true
            syncCapsLock()
            if let data = pending ?? center.lastView(security.symbol) {
                pending = nil
                show(data)
            } else {
                status("正在取数并计算结构…")
                recompute()
            }
        case "recompute":
            recompute()
        case "level":
            if let key = message["level"] as? String, key != level {
                level = key
                levelNote = nil
                showLiveNote()
                refreshLive()
            }
        case "export":
            export(fileName: message["fileName"] as? String, json: message["json"] as? String)
        default:
            break
        }
    }

    private func show(_ data: Data) {
        guard pageReady, visible else {
            pending = data
            return
        }
        guard let json = String(data: data, encoding: .utf8) else { return }
        hasView = true
        view = data
        generation += 1
        liveFetched = []
        dailyPending = true
        dailyNote = nil
        levelNote = nil
        openingFailure = nil
        webView.callAsyncJavaScript("TidemarkChart.load(JSON.parse(payload))",
                                    arguments: ["payload": json], in: nil, in: .page, completionHandler: nil)
        startLive()
    }

    // MARK: - 最新 K 线

    func updateQuote(_ quote: Quote) {
        guard usesQuote else { return }
        self.quote = quote
        dailyPending = true
        refreshDaily()
        refreshMinutes()
    }

    /// 只在打开窗口后的第一份报价检查缺口。后续报价、切级别、露出窗口都只读缓存。
    private func refreshDaily() {
        guard usesQuote, dailyPending, !dailyInFlight, let view, pageReady, visible else { return }
        dailyPending = false
        dailyInFlight = true
        let generation = self.generation
        let symbol = security.symbol
        let quote = self.quote
        Task { [weak self, center] in
            guard self?.visible == true else {
                self?.dailyInFlight = false
                self?.dailyPending = true
                return
            }
            do {
                if let quote, quote.time != nil, self?.checkDailyOnOpen == true {
                    self?.checkDailyOnOpen = false
                    do {
                        self?.dailyFetchedAt = try await center.fillDailyGap(for: quote)
                    } catch {
                        self?.openingFailure = StructureCenter.message(for: error)
                        throw error
                    }
                }
                let data = try await center.live(symbol, level: "1d", view: view, quote: quote)
                if let self, generation == self.generation, self.visible {
                    self.updateLevel("1d", data, fetchedAt: self.dailyFetchedAt)
                    self.dailyFetchedAt = nil
                    self.openingFailure = nil
                    self.dailyNote = quote?.time == nil ? "没有取到报价时间" : nil
                }
            } catch {
                if let self, generation == self.generation {
                    self.dailyNote = self.openingFailure ?? StructureCenter.message(for: error)
                }
            }
            guard let self else { return }
            self.dailyInFlight = false
            self.showLiveNote()
            self.refreshDaily()
        }
    }

    private func updateLevel(_ key: String, _ data: Data, fetchedAt: Date? = nil) {
        if let json = String(data: data, encoding: .utf8) {
            liveCall("TidemarkChart.updateLevel(key, JSON.parse(payload), fetchedAt)",
                     ["key": key, "payload": json, "fetchedAt": fetchedAt.map { $0.timeIntervalSince1970 * 1000 } ?? NSNull()])
        }
    }

    private func showLiveNote() {
        guard visible else { return }
        let note = levelNote ?? dailyNote.map { level == "1d" ? $0 : "日线（\($0)）" }
        liveCall("TidemarkChart.setLiveNote(text)", ["text": note.map { "最新 K 线没取到：" + $0 } ?? NSNull()])
    }

    private func startLive() {
        if !usesQuote && liveTimer == nil {
            liveTimer = Timer.scheduledTimer(withTimeInterval: Self.liveInterval, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshIndex(again: false) }
            }
        }
        refreshLive()
    }

    /// 打开、切级别、换结构、重新可见时重新取一份。旧任务即使稍后返回也不能更新页面。
    private func refreshLive() {
        guard usesQuote else { return refreshIndex() }
        stopMinutes()
        guard visible, pageReady, view != nil else { return }
        refreshDaily()
        minutes = LiveMinutes(symbol: security.symbol, level: level)
        refreshMinutes(fetch: true)
    }

    private func stopMinutes() {
        minuteTask?.cancel()
        minuteTask = nil
        minutes = nil
    }

    /// 同一时刻只处理一份报价。请求途中来的报价等接口校正后再拼，不重复发请求。
    private func refreshMinutes(fetch: Bool = false) {
        guard minuteTask == nil, visible, var minutes, let view else { return }
        let key = level
        let quote = self.quote
        minuteTask = Task { [weak self] in
            do {
                var shouldFetch = fetch
                if !fetch, let quote {
                    let update = try await minutes.apply(quote)
                    shouldFetch = update.refetch
                    if update.render {
                        await self?.renderMinutes(minutes, level: key, view: view)
                    }
                }
                if shouldFetch {
                    guard !Task.isCancelled, self?.visible == true else { return }
                    let fetchedAt = try await minutes.fetch(at: quote)
                    await self?.renderMinutes(minutes, level: key, view: view, fetchedAt: fetchedAt)
                }
            } catch {
                guard !Task.isCancelled else { return }
                self?.levelNote = StructureCenter.message(for: error)
                self?.showLiveNote()
            }
            guard !Task.isCancelled, let self else { return }
            self.minutes = minutes
            self.minuteTask = nil
            if self.quote != quote { self.refreshMinutes() }
        }
    }

    /// 临时拼出的一根接不上结构也要按时取数。只有接口校正成功才能清掉之前的取数错误。
    private func renderMinutes(_ minutes: LiveMinutes, level: String, view: Data, fetchedAt: Date? = nil) async {
        guard !Task.isCancelled, visible else { return }
        do {
            let data = try await center.live(security.symbol, level: level, view: view, minutes: minutes)
            guard !Task.isCancelled, visible else { return }
            updateLevel(level, data, fetchedAt: fetchedAt)
            if fetchedAt != nil {
                levelNote = nil
                showLiveNote()
            }
        } catch {
            guard !Task.isCancelled else { return }
            levelNote = StructureCenter.message(for: error)
            showLiveNote()
        }
    }

    /// 通达信自编指数交易时段（含收盘后 90 秒）每次都取；休市时每个级别只取一次。
    /// 正在取时，定时器这一拍跳过；切级别、换结构、窗口露出来时等这次取完马上再取。
    private func refreshIndex(again: Bool = true) {
        if liveInFlight {
            if again { liveAgain = true }
            return
        }
        guard let view, pageReady, visible else { return }
        let now = Date()
        let trading = MarketClock.isTradingTime(now) || MarketClock.isTradingTime(now.addingTimeInterval(-90))
        let levels = level == "1d" ? ["1d"] : [level, "1d"]
        let keys = levels.filter { trading || !liveFetched.contains($0) }
        guard !keys.isEmpty else { return }
        liveInFlight = true
        let symbol = security.symbol
        let generation = self.generation
        let requested = level
        Task { [weak self, center] in
            var note: String?
            for key in keys {
                do {
                    let data = try await center.live(symbol, level: key, view: view)
                    guard let self, self.generation == generation, self.visible else { break }
                    self.liveFetched.insert(key)
                    self.updateLevel(key, data, fetchedAt: Date())
                } catch {
                    if key == keys.first { note = StructureCenter.message(for: error) }
                }
            }
            guard let self else { return }
            self.liveInFlight = false
            if self.generation == generation, self.level == requested {
                self.levelNote = note
                self.showLiveNote()
            }
            if self.liveAgain {
                self.liveAgain = false
                self.refreshIndex()
            }
        }
    }

    private func liveCall(_ script: String, _ arguments: [String: Any]) {
        guard pageReady else { return }
        webView.callAsyncJavaScript(script, arguments: arguments, in: nil, in: .page, completionHandler: nil)
    }

    private func status(_ text: String?) {
        guard pageReady else { return }
        webView.callAsyncJavaScript("TidemarkChart.setStatus(text)",
                                    arguments: ["text": text ?? NSNull()], in: nil, in: .page, completionHandler: nil)
    }

    private func toast(_ text: String) {
        guard pageReady else { return }
        webView.callAsyncJavaScript("TidemarkChart.toast(text)",
                                    arguments: ["text": text], in: nil, in: .page, completionHandler: nil)
    }

    // MARK: - 重算与导出

    private func recompute() {
        if center.isComputing(security.symbol) {
            toast("正在算，稍等")
            return
        }
        if hasView { toast("正在取数重算…") }
        let security = self.security
        Task { [center] in try? await center.compute(security) }
    }

    /// 结果统一从通知回来：窗口里点的重算、菜单里的重算全部、加入自选时的计算都走这条路。
    private func observe() {
        let symbol = security.symbol
        observers.append(NotificationCenter.default.addObserver(
            forName: .structureViewUpdated, object: nil, queue: .main
        ) { [weak self] note in
            guard (note.object as? String) == symbol, let data = note.userInfo?["data"] as? Data else { return }
            MainActor.assumeIsolated {
                guard let self else { return }
                let refreshed = self.hasView
                self.show(data)
                if refreshed { self.toast("已重算") }
            }
        })
        observers.append(NotificationCenter.default.addObserver(
            forName: .structureViewFailed, object: nil, queue: .main
        ) { [weak self] note in
            guard (note.object as? String) == symbol else { return }
            let message = note.userInfo?["message"] as? String ?? "结构没算成"
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.hasView {
                    self.toast("重算失败：" + message)
                } else {
                    self.status("结构没算成：" + message + "\n可点右上角「重算」再试")
                }
            }
        })
        flagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            if event.window === self?.window { self?.syncCapsLock(event.modifierFlags) }
            return event
        }
    }

    private func export(fileName: String?, json: String?) {
        guard let json, !json.isEmpty else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(json, forType: .string)

        let name = Self.safeFileName(fileName ?? "\(security.symbol)_画图.json")
        let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads")
        let target = downloads.appendingPathComponent(name)
        do {
            try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
            try Data(json.utf8).write(to: target, options: .atomic)
            toast("已存到「下载」\(name)，并复制到剪贴板")
        } catch {
            toast("已复制到剪贴板（存文件失败：\(error.localizedDescription)）")
        }
    }

    private static func safeFileName(_ name: String) -> String {
        let cleaned = name.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: ":", with: "_")
        return cleaned.hasSuffix(".json") ? cleaned : cleaned + ".json"
    }

    // MARK: - Caps Lock 与窗口

    private func syncCapsLock(_ flags: NSEvent.ModifierFlags = NSEvent.modifierFlags) {
        guard pageReady else { return }
        let show = !flags.contains(.capsLock)
        webView.callAsyncJavaScript("TidemarkChart.setStructureVisible(show)",
                                    arguments: ["show": show], in: nil, in: .page, completionHandler: nil)
    }

    func windowDidBecomeKey(_ notification: Notification) {
        syncCapsLock()
    }

    func windowDidChangeOcclusionState(_ notification: Notification) {
        if !visible {
            stopMinutes()
            dailyPending = true
        } else if pageReady, let pending {
            self.pending = nil
            show(pending)
        } else if minutes == nil {
            refreshLive()
        }
    }

    func windowWillClose(_ notification: Notification) {
        stopMinutes()
        liveTimer?.invalidate()
        liveTimer = nil
        if let flagsMonitor { NSEvent.removeMonitor(flagsMonitor) }
        flagsMonitor = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "tidemark")
        onClose?()
    }
}

/// WKUserContentController 会强引用消息处理者，中间隔一层，窗口才能正常释放。
private final class MessageProxy: NSObject, WKScriptMessageHandler {
    private let handler: @MainActor (Any) -> Void

    init(_ handler: @escaping @MainActor (Any) -> Void) {
        self.handler = handler
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        let body = message.body
        MainActor.assumeIsolated { handler(body) }
    }
}
