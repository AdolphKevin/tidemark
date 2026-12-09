import AppKit
import TidemarkCore
import SwiftUI

/// 提醒相关的设置：异动提醒开关和规则、提醒时是否出声。
struct AlertPreferences: Equatable {
    var rapidEnabled: Bool
    var rapid: RapidMoveRule
    var sound: Bool

    static let standard = AlertPreferences(rapidEnabled: true, rapid: .defaultRule, sound: false)
}

/// 自选管理窗口读写提醒设置、发测试提醒的入口，由 StatusController 提供。
struct AlertSettingsAccess {
    let load: () -> AlertPreferences
    let save: (AlertPreferences) -> Void
    let notificationsDenied: () -> Bool
    let sendTest: () -> Void
}

/// 「自选管理」窗口的数据：上面搜索添加，中间是自选列表，拖动排序、设到价提醒、勾选是否显示在菜单栏、删除；
/// 下面是提醒设置。自选列表和设置都存在 Settings 里，这里通过闭包读写，保存后菜单栏立即刷新。
@MainActor
final class WatchlistModel: ObservableObject {
    @Published var query = "" {
        didSet { if query != oldValue { scheduleSearch() } }
    }
    @Published private(set) var results: [SearchResult] = []
    @Published private(set) var message: String?
    @Published private(set) var items: [Security] = []
    @Published private(set) var alertPrefs: AlertPreferences
    @Published private(set) var notificationsDenied = false
    /// 每取到一轮行情加一，让列表里的现价和涨跌跟着刷新。
    @Published private(set) var quotesVersion = 0
    /// 结构重算的进度说明，由 StatusController 更新。
    @Published var structureNote: String?

    private let service: QuoteService
    private let load: () -> [Security]
    private let quote: (String) -> Quote?
    private let tint: (Direction) -> NSColor?
    private let save: (_ list: [Security], _ refetch: Bool) -> Void
    private let alerts: AlertSettingsAccess
    private let recompute: (Set<String>) -> Void
    private let canRecompute: (String) -> Bool
    private var task: Task<Void, Never>?

    init(service: QuoteService,
         load: @escaping () -> [Security],
         quote: @escaping (String) -> Quote?,
         tint: @escaping (Direction) -> NSColor?,
         save: @escaping (_ list: [Security], _ refetch: Bool) -> Void,
         alerts: AlertSettingsAccess,
         recompute: @escaping (Set<String>) -> Void = { _ in },
         canRecompute: @escaping (String) -> Bool = { _ in false }) {
        self.service = service
        self.load = load
        self.quote = quote
        self.tint = tint
        self.save = save
        self.alerts = alerts
        self.recompute = recompute
        self.canRecompute = canRecompute
        self.items = load()
        self.alertPrefs = alerts.load()
        self.notificationsDenied = alerts.notificationsDenied()
    }

    // MARK: 提醒设置

    func reloadAlerts() {
        alertPrefs = alerts.load()
        notificationsDenied = alerts.notificationsDenied()
    }

    func setRapidEnabled(_ enabled: Bool) {
        updateAlerts { $0.rapidEnabled = enabled }
    }

    /// 输入框里改了分钟数或幅度；超出范围的收进范围再保存。
    func setRapid(minutes: Int? = nil, percent: Double? = nil) {
        updateAlerts {
            $0.rapid = RapidMoveRule.clamped(minutes: minutes ?? $0.rapid.minutes, percent: percent ?? $0.rapid.percent)
        }
    }

    func setSound(_ sound: Bool) {
        updateAlerts { $0.sound = sound }
    }

    func sendTestAlert() {
        alerts.sendTest()
    }

    private func updateAlerts(_ change: (inout AlertPreferences) -> Void) {
        var prefs = alertPrefs
        change(&prefs)
        guard prefs != alertPrefs else { return }
        alertPrefs = prefs
        alerts.save(prefs)
    }

    // MARK: 自选

    func quotesChanged() {
        quotesVersion += 1
    }

    /// 列表里显示的现价和涨跌幅，没取到时为「--」；颜色和下拉菜单一致，nil 表示不着色。
    func priceLine(_ symbol: String) -> (text: String, color: NSColor?) {
        let quote = quote(symbol)
        return (TickerFormat.priceAndPercent(quote), tint(quote?.direction ?? .flat))
    }

    /// 最近一次取到的现价；停牌、未取到时为 nil。
    func currentPrice(_ symbol: String) -> Double? {
        guard let quote = quote(symbol), quote.hasPrice else { return nil }
        return Double(quote.price)
    }

    func setAlerts(_ symbol: String, rise: Double?, fall: Double?, floor: Double?, note: String?) {
        let updated = items.settingPriceAlert(symbol, rise: rise, fall: fall, floor: floor, note: note)
        guard updated != items else { return }
        items = updated
        save(items, false)
    }

    /// 自选在别处（下拉菜单、到价提醒触发后自动清除）被改过后，重新读一遍。
    func reload() {
        items = load()
        reloadAlerts()
    }

    func isAdded(_ result: SearchResult) -> Bool {
        items.contains { $0.symbol == result.symbol }
    }

    func add(_ result: SearchResult) {
        guard !isAdded(result) else { return }
        items = items.adding(result)
        save(items, true)
    }

    func addFirstAvailable() {
        if let first = results.first(where: { !isAdded($0) }) { add(first) }
    }

    func move(from source: IndexSet, to destination: Int) {
        items.move(fromOffsets: source, toOffset: destination)
        save(items, false)
    }

    func setShownInMenuBar(_ symbol: String, _ shown: Bool) {
        guard let index = items.firstIndex(where: { $0.symbol == symbol }) else { return }
        items[index].showInMenuBar = shown
        save(items, false)
    }

    /// 选中的票里能算结构的（通达信自编指数不算）。
    func structureTargets(_ selection: Set<String>) -> Set<String> {
        Set(items.map(\.symbol).filter { selection.contains($0) && canRecompute($0) })
    }

    func recomputeStructures(_ selection: Set<String>) {
        let targets = structureTargets(selection)
        guard !targets.isEmpty else { return }
        recompute(targets)
    }

    func remove(_ symbol: String) {
        items.removeAll { $0.symbol == symbol }
        save(items, false)
    }

    func resetSearch() {
        task?.cancel()
        query = ""
        results = []
        message = nil
    }

    private func scheduleSearch() {
        task?.cancel()
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            results = []
            message = nil
            return
        }
        task = Task { [weak self, service] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled else { return }
            let outcome: Result<[SearchResult], Error>
            do {
                outcome = .success(try await service.search(text))
            } catch {
                outcome = .failure(error)
            }
            guard !Task.isCancelled, let self else { return }
            switch outcome {
            case .success(let found):
                self.results = found
                self.message = found.isEmpty ? "没有找到沪深京市场的股票、指数或基金" : nil
            case .failure(let error):
                self.results = []
                self.message = "搜索失败：" + error.localizedDescription
            }
        }
    }
}

struct WatchlistView: View {
    @ObservedObject var model: WatchlistModel
    @FocusState private var searchFocused: Bool
    @State private var editingAlert: String?
    @State private var selection = Set<String>()

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("添加：输入代码、名称或拼音首字母，如 600519、茅台、gzmt", text: $model.query)
                .textFieldStyle(.roundedBorder)
                .focused($searchFocused)
                .onSubmit { model.addFirstAvailable() }

            if !model.query.isEmpty {
                searchResults
            }

            HStack(alignment: .firstTextBaseline) {
                Text("我的自选").font(.headline)
                Spacer()
                Text("拖动调整顺序；勾选「菜单栏」的按这个顺序显示在菜单栏")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 8) {
                let targets = model.structureTargets(selection)
                Button(targets.isEmpty ? "重算所选的结构" : "重算所选的结构（\(targets.count)）") {
                    model.recomputeStructures(selection)
                }
                .disabled(targets.isEmpty)
                if let note = model.structureNote {
                    Text(note)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            if model.items.isEmpty {
                Text("还没有自选，在上面搜索添加。")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(selection: $selection) {
                    ForEach(model.items, id: \.symbol) { item in
                        row(item)
                    }
                    .onMove { model.move(from: $0, to: $1) }
                }
                .listStyle(.inset)
            }

            AlertSettingsSection(model: model)
        }
        .padding(14)
        .frame(width: 580, height: 680)
        .onAppear { searchFocused = true }
    }

    private var searchResults: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let message = model.message {
                Text(message)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            List(model.results, id: \.symbol) { result in
                HStack(spacing: 8) {
                    Text(result.name)
                    boardBadge(result.symbol)
                    Text(result.symbol.uppercased())
                        .font(.system(.callout, design: .monospaced))
                        .foregroundStyle(.secondary)
                    Text(result.kind)
                        .font(.caption)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(.quaternary, in: Capsule())
                    Spacer()
                    if model.isAdded(result) {
                        Text("已添加").foregroundStyle(.secondary)
                    } else {
                        Button("添加") { model.add(result) }
                    }
                }
            }
            .listStyle(.inset)
            .frame(height: 150)
            Text("回车添加第一条结果。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func row(_ item: Security) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "line.3.horizontal")
                .foregroundStyle(.tertiary)
            Text(item.name)
            boardBadge(item.symbol)
            Text(item.symbol.uppercased())
                .font(.system(.callout, design: .monospaced))
                .foregroundStyle(.secondary)
            Spacer()
            priceText(item.symbol)
            if let summary = alertSummary(item) {
                Text(summary)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            Button {
                editingAlert = item.symbol
            } label: {
                Image(systemName: item.hasPriceAlert ? "bell.fill" : "bell")
            }
            .buttonStyle(.borderless)
            .popover(isPresented: Binding(
                get: { editingAlert == item.symbol },
                set: { if !$0 { editingAlert = nil } })) {
                AlertEditor(item: item, currentPrice: model.currentPrice(item.symbol)) { rise, fall, floor, note in
                    model.setAlerts(item.symbol, rise: rise, fall: fall, floor: floor, note: note)
                } onClose: {
                    editingAlert = nil
                }
            }
            Toggle("菜单栏", isOn: Binding(
                get: { item.showInMenuBar },
                set: { model.setShownInMenuBar(item.symbol, $0) }))
                .toggleStyle(.checkbox)
            Button {
                model.remove(item.symbol)
            } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.borderless)
        }
        .padding(.vertical, 2)
    }

    /// 创业板、科创板、北交所的标记，和下拉菜单里的是同一张图；主板和非股票不画。
    @ViewBuilder
    private func boardBadge(_ symbol: String) -> some View {
        if let image = BoardBadge.image(for: symbol) {
            Image(nsImage: image)
                .accessibilityLabel(ListingBoard(symbol: symbol)?.title ?? "")
        }
    }

    private func priceText(_ symbol: String) -> some View {
        let line = model.priceLine(symbol)
        return Text(line.text)
            .font(.callout.monospacedDigit())
            .foregroundStyle(line.color.map { Color(nsColor: $0) } ?? .primary)
    }
}

/// 如「↑18.26 ↓17.00–17.30」；进了区间、只剩跌破时是「破17.00」。
private func alertSummary(_ item: Security) -> String? {
    var parts: [String] = []
    if let rise = item.alertRise { parts.append("↑" + TickerFormat.price(rise)) }
    switch (item.alertFall, item.alertFloor) {
    case let (fall?, floor?): parts.append("↓" + TickerFormat.price(floor) + "–" + TickerFormat.price(fall))
    case let (fall?, nil): parts.append("↓" + TickerFormat.price(fall))
    case let (nil, floor?): parts.append("破" + TickerFormat.price(floor))
    case (nil, nil): break
    }
    return parts.isEmpty ? nil : parts.joined(separator: " ")
}

/// 窗口底部的提醒设置：异动提醒（几分钟内涨跌超过多少，自己填）、提醒时出声、发测试提醒。
struct AlertSettingsSection: View {
    @ObservedObject var model: WatchlistModel
    @State private var minutesText = ""
    @State private var percentText = ""
    @FocusState private var focus: Field?

    private enum Field { case minutes, percent }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("提醒").font(.headline)
            HStack(spacing: 6) {
                Toggle("异动提醒：", isOn: Binding(
                    get: { model.alertPrefs.rapidEnabled },
                    set: { model.setRapidEnabled($0) }))
                    .toggleStyle(.checkbox)
                TextField("5", text: $minutesText)
                    .frame(width: 44)
                    .multilineTextAlignment(.trailing)
                    .focused($focus, equals: .minutes)
                    .onSubmit(commitFields)
                    .disabled(!model.alertPrefs.rapidEnabled)
                Text("分钟内涨跌超过")
                TextField("2", text: $percentText)
                    .frame(width: 52)
                    .multilineTextAlignment(.trailing)
                    .focused($focus, equals: .percent)
                    .onSubmit(commitFields)
                    .disabled(!model.alertPrefs.rapidEnabled)
                Text("%")
                Spacer()
            }
            .textFieldStyle(.roundedBorder)
            HStack {
                Toggle("提醒时播放声音", isOn: Binding(
                    get: { model.alertPrefs.sound },
                    set: { model.setSound($0) }))
                    .toggleStyle(.checkbox)
                Spacer()
                if model.notificationsDenied {
                    Button("通知权限已关闭，去系统设置开启") { Notifier.openNotificationSettings() }
                } else {
                    Button("发送测试提醒") { model.sendTestAlert() }
                }
            }
            Text("分钟可填 1–30，幅度可填 0.1–20。按行情时间算：现价比这几分钟内的最低价涨了、或比最高价跌了这么多就提醒，"
                 + "同一只票同一方向 \(Int(AlertMonitor.rapidCooldown / 60)) 分钟内只提醒一次。到价提醒点每只票右边的铃铛设置。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
        .onAppear(perform: showSavedValues)
        .onDisappear(perform: commitFields)
        .onChange(of: focus) { _ in commitFields() }
        .onChange(of: minutesText) { text in
            if let minutes = RapidMoveRule.parseMinutes(text) { model.setRapid(minutes: minutes) }
        }
        .onChange(of: percentText) { text in
            if let percent = RapidMoveRule.parsePercent(text) { model.setRapid(percent: percent) }
        }
        .onChange(of: model.alertPrefs.rapid) { _ in
            if focus == nil { showSavedValues() }
        }
    }

    /// 输入框改成实际保存的值：超出范围的显示收进范围后的数，填错的恢复成原来的数。
    private func commitFields() {
        showSavedValues()
    }

    private func showSavedValues() {
        minutesText = String(model.alertPrefs.rapid.minutes)
        percentText = model.alertPrefs.rapid.percentText
    }
}

/// 设置一只票的到价提醒：涨到、跌到、跌破三个价，可以只填其中几个；备注写买入计划，随提醒一起显示。
struct AlertEditor: View {
    let item: Security
    let currentPrice: Double?
    let onSave: (_ rise: Double?, _ fall: Double?, _ floor: Double?, _ note: String?) -> Void
    let onClose: () -> Void

    @State private var rise: String
    @State private var fall: String
    @State private var floor: String
    @State private var note: String
    @State private var problem: String?

    init(item: Security, currentPrice: Double?,
         onSave: @escaping (_ rise: Double?, _ fall: Double?, _ floor: Double?, _ note: String?) -> Void,
         onClose: @escaping () -> Void) {
        self.item = item
        self.currentPrice = currentPrice
        self.onSave = onSave
        self.onClose = onClose
        _rise = State(initialValue: item.alertRise.map(TickerFormat.price) ?? "")
        _fall = State(initialValue: item.alertFall.map(TickerFormat.price) ?? "")
        _floor = State(initialValue: item.alertFloor.map(TickerFormat.price) ?? "")
        _note = State(initialValue: item.alertNote ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(item.name).font(.headline)
                Spacer()
                Text(currentPrice.map { "现价 " + TickerFormat.price($0) } ?? "暂无现价")
                    .foregroundStyle(.secondary)
            }
            priceRow("涨到", text: $rise, suffix: "时提醒")
            priceRow("跌到", text: $fall, suffix: "时提醒")
            priceRow("跌破", text: $floor, suffix: "时提醒")
            HStack(alignment: .firstTextBaseline) {
                Text("备注")
                TextField("不填", text: $note, axis: .vertical)
                    .lineLimit(2...4)
            }
            if let problem {
                Text(problem)
                    .font(.callout)
                    .foregroundStyle(.red)
            }
            Text("「跌到」和「跌破」之间是买入区间：跌进区间时提醒，跌破时再提醒一次。每条提醒触发一次后自动关闭，留空表示不提醒；备注随提醒一起显示。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("清除提醒") {
                    onSave(nil, nil, nil, nil)
                    onClose()
                }
                .disabled(!item.hasPriceAlert)
                Spacer()
                Button("取消", action: onClose)
                    .keyboardShortcut(.cancelAction)
                Button("保存", action: save)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(14)
        .frame(width: 340)
    }

    private func priceRow(_ label: String, text: Binding<String>, suffix: String) -> some View {
        HStack {
            Text(label)
            TextField("不提醒", text: text).frame(width: 100)
            Text(suffix)
        }
    }

    private func save() {
        var values: [Double?] = []
        for (label, text) in [("涨到", rise), ("跌到", fall), ("跌破", floor)] {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            let value = TickerFormat.parsePrice(trimmed)
            if !trimmed.isEmpty && value == nil {
                problem = "「\(label)」请填大于 0 的数字"
                return
            }
            values.append(value)
        }
        if let message = PriceAlertCheck.problem(rise: values[0], fall: values[1], floor: values[2],
                                                 note: note, current: currentPrice) {
            problem = message
            return
        }
        onSave(values[0], values[1], values[2], note)
        onClose()
    }
}

@MainActor
final class WatchlistWindowController: NSWindowController {
    let model: WatchlistModel

    init(model: WatchlistModel) {
        self.model = model
        let window = NSWindow(contentViewController: NSHostingController(rootView: WatchlistView(model: model)))
        window.title = "自选管理"
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.setContentSize(NSSize(width: 580, height: 680))
        super.init(window: window)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func present() {
        model.resetSearch()
        model.reload()
        if window?.isVisible != true { window?.center() }
        DockPresence.show()
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }
}
