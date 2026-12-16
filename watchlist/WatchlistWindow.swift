import AppKit
import TidemarkCore
import SwiftUI

/// 自选管理窗口读写自选和分组、打开结构窗口的入口，由 StatusController 提供；保存后菜单栏和下拉菜单立即刷新。
struct WatchlistAccess {
    let load: () -> [Security]
    let loadGroups: () -> WatchlistGroups
    let quote: (String) -> Quote?
    /// 涨跌幅色块的底色，和下拉菜单同一组（见 Palette.chipFill）。
    let chipFill: (Direction) -> NSColor
    /// 当天创了 3 日新低（见 ThreeDayLows），名称后面和下拉菜单一样画标记。
    let isThreeDayLow: (String) -> Bool
    let save: (_ list: [Security], _ refetch: Bool) -> Void
    let saveGroups: (WatchlistGroups) -> Void
    let recompute: (Set<String>) -> Void
    let canRecompute: (String) -> Bool
    let openStructure: (String) -> Void
}

/// 窗口顶上的一个标签：「全部」或一个分组。
enum WatchlistTab: Hashable {
    case all
    case group(String)

    var groupID: String? {
        if case .group(let id) = self { return id }
        return nil
    }
}

/// 一条搜索结果相对正在看的标签：能添加、已在自选里但不在这个分组（能加入本组）、已经在了。
enum AddState {
    case available, joinable, added
}

/// 「自选管理」窗口的数据：上面搜索添加，顶上一排标签是「全部」和各个分组，下面是这个标签里的票。
/// 「全部」按自选列表的顺序，勾选「菜单栏」的按这个顺序显示在菜单栏；分组有自己的顺序，一只票可以在几个分组里。
@MainActor
final class WatchlistModel: ObservableObject {
    @Published var query = "" {
        didSet { if query != oldValue { scheduleSearch() } }
    }
    @Published private(set) var results: [SearchResult] = []
    @Published private(set) var message: String?
    @Published private(set) var items: [Security] = []
    @Published private(set) var groups = WatchlistGroups()
    /// 正在看的标签；关了窗口再打开仍停在这里。
    @Published var tab: WatchlistTab = .all
    /// 每取到一轮行情加一，让列表里的现价和涨跌跟着刷新。
    @Published private(set) var quotesVersion = 0
    /// 结构重算的进度说明，由 StatusController 更新。
    @Published var structureNote: String?

    private let service: QuoteService
    private let access: WatchlistAccess
    private var task: Task<Void, Never>?

    init(service: QuoteService, access: WatchlistAccess) {
        self.service = service
        self.access = access
        items = access.load()
        groups = access.loadGroups()
        tab = groups.groups.first.map { .group($0.id) } ?? .all
    }

    // MARK: 标签

    var tabs: [WatchlistTab] {
        [.all] + groups.groups.map { .group($0.id) }
    }

    func title(_ tab: WatchlistTab) -> String {
        tab.groupID.flatMap { groups.group($0)?.name } ?? WatchlistGroups.allTitle
    }

    func count(_ tab: WatchlistTab) -> Int {
        tab.groupID.map { groups.group($0)?.symbols.count ?? 0 } ?? items.count
    }

    var currentGroup: WatchlistGroup? {
        tab.groupID.flatMap { groups.group($0) }
    }

    /// 正在看的标签里的票，按这个标签的顺序。
    var tabItems: [Security] {
        guard let group = currentGroup else { return items }
        let bySymbol = Dictionary(items.map { ($0.symbol, $0) }, uniquingKeysWith: { first, _ in first })
        return group.symbols.compactMap { bySymbol[$0] }
    }

    // MARK: 分组

    func nameProblem(_ name: String, excluding id: String? = nil) -> String? {
        groups.nameProblem(name, excluding: id)
    }

    /// 新建分组并切过去，带上 symbols 里的票（右键「加入分组」里新建时）。
    func createGroup(_ name: String, with symbols: [String]) {
        let id = UUID().uuidString
        updateGroups { $0.creating(name, id: id, symbols: symbols) }
        if groups.group(id) != nil { tab = .group(id) }
    }

    func renameGroup(_ id: String, to name: String) {
        updateGroups { $0.renaming(id, to: name) }
    }

    func deleteGroup(_ id: String) {
        updateGroups { $0.deleting(id) }
        if tab == .group(id) { tab = .all }
    }

    func canShiftGroup(_ id: String, by offset: Int) -> Bool {
        groups.shiftingGroup(id, by: offset) != groups
    }

    func shiftGroup(_ id: String, by offset: Int) {
        updateGroups { $0.shiftingGroup(id, by: offset) }
    }

    /// 「全部」里每只票后面写它在哪几个分组里。
    func groupNames(containing symbol: String) -> [String] {
        groups.groups.filter { $0.symbols.contains(symbol) }.map(\.name)
    }

    /// 选中的票是不是都在这个分组里。
    func isMember(_ symbols: Set<String>, of id: String) -> Bool {
        guard let group = groups.group(id), !symbols.isEmpty else { return false }
        return symbols.isSubset(of: group.symbols)
    }

    func setMember(_ symbols: Set<String>, of id: String, _ member: Bool) {
        if member {
            updateGroups { $0.adding(ordered(symbols), to: id) }
        } else {
            updateGroups { $0.removing(symbols, from: id) }
        }
    }

    /// 从正在看的分组里移出，票仍在自选里。
    func removeFromCurrentGroup(_ symbols: Set<String>) {
        guard let id = tab.groupID else { return }
        updateGroups { $0.removing(symbols, from: id) }
    }

    /// 选中的票按正在看的标签里的顺序排好。
    func ordered(_ symbols: Set<String>) -> [String] {
        tabItems.map(\.symbol).filter { symbols.contains($0) }
    }

    private func updateGroups(_ change: (WatchlistGroups) -> WatchlistGroups) {
        let next = change(groups)
        guard next != groups else { return }
        groups = next
        access.saveGroups(next)
    }

    // MARK: 自选

    func quotesChanged() {
        quotesVersion += 1
    }

    /// 列表里显示的现价、涨跌幅和涨跌幅色块的颜色，和下拉菜单一致；停牌、未取到现价时为 nil。
    func priceLine(_ symbol: String) -> (price: String, percent: String, fill: NSColor)? {
        guard let quote = access.quote(symbol), quote.hasPrice else { return nil }
        return (quote.price, TickerFormat.percent(quote.changePercent), access.chipFill(quote.direction))
    }

    /// 当天创了 3 日新低的票，名称后面的标记；底色和下拉菜单一样按配色取「跌」。
    func threeDayLowBadge(_ symbol: String) -> NSImage? {
        access.isThreeDayLow(symbol) ? ThreeDayLowBadge.image(fill: access.chipFill(.down)) : nil
    }

    /// 最近一次取到的现价；停牌、未取到时为 nil。
    func currentPrice(_ symbol: String) -> Double? {
        guard let quote = access.quote(symbol), quote.hasPrice else { return nil }
        return Double(quote.price)
    }

    func setAlerts(_ symbol: String, rise: Double?, fall: Double?, floor: Double?, note: String?) {
        let updated = items.settingPriceAlert(symbol, rise: rise, fall: fall, floor: floor, note: note)
        guard updated != items else { return }
        items = updated
        access.save(items, false)
    }

    /// 自选在别处（下拉菜单、到价提醒触发后自动清除、tidemark-cli）被改过后，重新读一遍。
    func reload() {
        items = access.load()
        groups = access.loadGroups()
        if let id = tab.groupID, groups.group(id) == nil { tab = .all }
    }

    func addState(_ result: SearchResult) -> AddState {
        guard items.contains(where: { $0.symbol == result.symbol }) else { return .available }
        guard let group = currentGroup else { return .added }
        return group.symbols.contains(result.symbol) ? .added : .joinable
    }

    /// 加进自选；正在看一个分组时同时加进这个分组。已在自选里的只加进分组。
    func add(_ result: SearchResult) {
        if !items.contains(where: { $0.symbol == result.symbol }) {
            items = items.adding(result)
            access.save(items, true)
        }
        if let id = tab.groupID {
            updateGroups { $0.adding([result.symbol], to: id) }
        }
    }

    func addFirstAvailable() {
        if let first = results.first(where: { addState($0) != .added }) { add(first) }
    }

    /// 拖动排序：「全部」里改自选列表的顺序（也是菜单栏的顺序），分组里只改组内顺序。
    func move(from source: IndexSet, to destination: Int) {
        if let id = tab.groupID {
            updateGroups { $0.moving(in: id, from: source, to: destination) }
        } else {
            items = items.moving(from: source, to: destination)
            access.save(items, false)
        }
    }

    func allShownInMenuBar(_ symbols: Set<String>) -> Bool {
        let chosen = items.filter { symbols.contains($0.symbol) }
        return !chosen.isEmpty && chosen.allSatisfy(\.showInMenuBar)
    }

    func setShownInMenuBar(_ symbols: Set<String>, _ shown: Bool) {
        updateItems(symbols) { $0.showInMenuBar = shown }
    }

    func allShownInMenu(_ symbols: Set<String>) -> Bool {
        let chosen = items.filter { symbols.contains($0.symbol) }
        return !chosen.isEmpty && chosen.allSatisfy(\.showInMenu)
    }

    func setShownInMenu(_ symbols: Set<String>, _ shown: Bool) {
        updateItems(symbols) { $0.showInMenu = shown }
    }

    private func updateItems(_ symbols: Set<String>, _ change: (inout Security) -> Void) {
        var list = items
        for index in list.indices where symbols.contains(list[index].symbol) {
            change(&list[index])
        }
        guard list != items else { return }
        items = list
        access.save(items, false)
    }

    /// 选中的票里能算结构的。
    func structureTargets(_ selection: Set<String>) -> Set<String> {
        Set(items.map(\.symbol).filter { selection.contains($0) && access.canRecompute($0) })
    }

    func recomputeStructures(_ selection: Set<String>) {
        let targets = structureTargets(selection)
        guard !targets.isEmpty else { return }
        access.recompute(targets)
    }

    /// 双击、回车或右键「查看结构」：按列表顺序打开选中的票的结构窗口。
    func openStructures(_ selection: Set<String>) {
        for symbol in ordered(selection) where access.canRecompute(symbol) {
            access.openStructure(symbol)
        }
    }

    /// 从自选中删除，同时离开所有分组。
    func remove(_ symbols: Set<String>) {
        items.removeAll { symbols.contains($0.symbol) }
        access.save(items, false)
        groups = access.loadGroups()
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
    @State private var selection = Set<String>()
    @State private var editingAlert: String?
    /// 新建分组的输入框开着时，是新建后要放进去的票（从右键「加入分组」里新建时有，点 ＋ 新建时为空）。
    @State private var creatingGroup: [String]?
    @State private var renamingGroup: String?
    @State private var deletingGroup: WatchlistGroup?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField(searchPrompt, text: $model.query)
                .textFieldStyle(.roundedBorder)
                .focused($searchFocused)
                .onSubmit { model.addFirstAvailable() }

            if !model.query.isEmpty {
                searchResults
            }

            tabBar

            HStack(spacing: 8) {
                Spacer()
                if let note = model.structureNote {
                    Text(note)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                let targets = model.structureTargets(selection)
                Button(targets.isEmpty ? "重算所选的结构" : "重算所选的结构（\(targets.count)）") {
                    model.recomputeStructures(selection)
                }
                .disabled(targets.isEmpty)
            }

            list

            Text(model.tab == .all
                 ? "拖动调整顺序，勾选「菜单栏」的按这个顺序显示在菜单栏；勾选「下拉菜单」的显示在下拉菜单里它所在的分组。双击看结构，右键加入分组、设提醒、删除。"
                 : "拖动调整组内顺序，下拉菜单里这一组按这个顺序。双击看结构，右键加入其他分组、设提醒、移出本组。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(14)
        .frame(minWidth: 700, idealWidth: 760, maxWidth: .infinity, minHeight: 460, idealHeight: 600, maxHeight: .infinity)
        .onAppear { searchFocused = true }
        .onChange(of: model.tab) { _ in selection = [] }
        .confirmationDialog(
            "删除分组「\(deletingGroup?.name ?? "")」？",
            isPresented: Binding(get: { deletingGroup != nil }, set: { if !$0 { deletingGroup = nil } }),
            presenting: deletingGroup
        ) { group in
            Button("删除分组", role: .destructive) { model.deleteGroup(group.id) }
            Button("取消", role: .cancel) {}
        } message: { _ in
            Text("组里的票仍留在「全部」和其他分组里。")
        }
    }

    private var searchPrompt: String {
        let hint = "输入代码、名称或拼音首字母，如 600519、茅台、gzmt"
        return model.currentGroup.map { "添加到「\($0.name)」：" + hint } ?? "添加：" + hint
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
                    switch model.addState(result) {
                    case .added:
                        Text(model.tab == .all ? "已添加" : "已在本组").foregroundStyle(.secondary)
                    case .joinable:
                        Button("加入本组") { model.add(result) }
                    case .available:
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

    // MARK: 标签

    private var tabBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(model.tabs, id: \.self) { tab in
                    tabButton(tab)
                }
                Button {
                    creatingGroup = []
                } label: {
                    Image(systemName: "plus")
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("新建分组")
                .popover(isPresented: Binding(get: { creatingGroup != nil }, set: { if !$0 { creatingGroup = nil } }),
                         arrowEdge: .bottom) {
                    GroupNameEditor(title: "新建分组", name: "", confirm: "新建",
                                    problem: { model.nameProblem($0) }) { name in
                        model.createGroup(name, with: creatingGroup ?? [])
                        creatingGroup = nil
                    } onCancel: {
                        creatingGroup = nil
                    }
                }
            }
            .padding(.vertical, 2)
        }
    }

    private func tabButton(_ tab: WatchlistTab) -> some View {
        let selected = model.tab == tab
        return Button {
            model.tab = tab
        } label: {
            HStack(spacing: 5) {
                Text(model.title(tab))
                    .foregroundStyle(selected ? .primary : .secondary)
                Text("\(model.count(tab))")
                    .monospacedDigit()
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(selected ? Color.primary.opacity(0.1) : Color.clear, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .contextMenu { tabMenu(tab) }
        .popover(isPresented: Binding(
            get: { tab.groupID != nil && renamingGroup == tab.groupID },
            set: { if !$0 { renamingGroup = nil } }), arrowEdge: .bottom) {
            if let id = tab.groupID {
                GroupNameEditor(title: "重命名分组", name: model.title(tab), confirm: "保存",
                                problem: { model.nameProblem($0, excluding: id) }) { name in
                    model.renameGroup(id, to: name)
                    renamingGroup = nil
                } onCancel: {
                    renamingGroup = nil
                }
            }
        }
    }

    @ViewBuilder
    private func tabMenu(_ tab: WatchlistTab) -> some View {
        if let id = tab.groupID, let group = model.groups.group(id) {
            Button("重命名…") { later { renamingGroup = id } }
            Button("左移") { model.shiftGroup(id, by: -1) }
                .disabled(!model.canShiftGroup(id, by: -1))
            Button("右移") { model.shiftGroup(id, by: 1) }
                .disabled(!model.canShiftGroup(id, by: 1))
            Divider()
            Button("删除分组") {
                if group.symbols.isEmpty { model.deleteGroup(id) } else { later { deletingGroup = group } }
            }
        }
    }

    // MARK: 列表

    @ViewBuilder
    private var list: some View {
        let rows = model.tabItems
        if rows.isEmpty {
            Text(model.tab == .all ? "还没有自选，在上面搜索添加。" : "这个分组还没有票：在上面搜索添加，或在「全部」里选中后右键加入分组。")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List(selection: $selection) {
                ForEach(rows, id: \.symbol) { item in
                    row(item)
                }
                .onMove { model.move(from: $0, to: $1) }
            }
            .listStyle(.inset)
            .contextMenu(forSelectionType: String.self) { ids in
                rowMenu(ids)
            } primaryAction: { ids in
                model.openStructures(ids)
            }
            .onDeleteCommand {
                if model.currentGroup != nil {
                    model.removeFromCurrentGroup(selection)
                } else {
                    model.remove(selection)
                }
                selection = []
            }
        }
    }

    @ViewBuilder
    private func rowMenu(_ ids: Set<String>) -> some View {
        if !ids.isEmpty {
            Button("查看结构") { model.openStructures(ids) }
                .disabled(model.structureTargets(ids).isEmpty)
            Button("重算结构") { model.recomputeStructures(ids) }
                .disabled(model.structureTargets(ids).isEmpty)
            if ids.count == 1, let symbol = ids.first {
                Button("到价提醒…") { later { editingAlert = symbol } }
            }
            Divider()
            Toggle("显示在菜单栏", isOn: Binding(
                get: { model.allShownInMenuBar(ids) },
                set: { model.setShownInMenuBar(ids, $0) }))
            Toggle("显示在下拉菜单", isOn: Binding(
                get: { model.allShownInMenu(ids) },
                set: { model.setShownInMenu(ids, $0) }))
            Menu("加入分组") {
                ForEach(model.groups.groups) { group in
                    Toggle(group.name, isOn: Binding(
                        get: { model.isMember(ids, of: group.id) },
                        set: { model.setMember(ids, of: group.id, $0) }))
                }
                if !model.groups.groups.isEmpty { Divider() }
                Button("新建分组…") {
                    let symbols = model.ordered(ids)
                    later { creatingGroup = symbols }
                }
            }
            Divider()
            if let group = model.currentGroup {
                Button("从「\(group.name)」移出") {
                    model.removeFromCurrentGroup(ids)
                    selection.subtract(ids)
                }
            }
            Button("从自选中删除") {
                model.remove(ids)
                selection.subtract(ids)
            }
        }
    }

    /// 菜单收起之后再弹出输入框，菜单还开着时弹不出来。
    private func later(_ action: @escaping () -> Void) {
        DispatchQueue.main.async(execute: action)
    }

    private func row(_ item: Security) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "line.3.horizontal")
                .foregroundStyle(.tertiary)
            Text(item.name)
            boardBadge(item.symbol)
            threeDayLowBadge(item.symbol)
            Text(item.symbol.uppercased())
                .font(.system(.callout, design: .monospaced))
                .foregroundStyle(.secondary)
            if model.tab == .all {
                let names = model.groupNames(containing: item.symbol)
                if !names.isEmpty {
                    Text(names.joined(separator: "、"))
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            // 提醒价写在现价左边：长短不一，放在右边会把各行的涨跌幅色块挤得对不齐。
            if let summary = item.alertSummary {
                Text(summary)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            priceText(item.symbol)
            Button {
                editingAlert = item.symbol
            } label: {
                Image(systemName: item.hasPriceAlert ? "bell.fill" : "bell")
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("到价提醒")
            .popover(isPresented: Binding(
                get: { editingAlert == item.symbol },
                set: { if !$0 { editingAlert = nil } })) {
                AlertEditor(item: item, currentPrice: model.currentPrice(item.symbol)) { rise, fall, floor, note in
                    model.setAlerts(item.symbol, rise: rise, fall: fall, floor: floor, note: note)
                } onClose: {
                    editingAlert = nil
                }
            }
            Toggle("下拉菜单", isOn: Binding(
                get: { item.showInMenu },
                set: { model.setShownInMenu([item.symbol], $0) }))
                .toggleStyle(.checkbox)
            Toggle("菜单栏", isOn: Binding(
                get: { item.showInMenuBar },
                set: { model.setShownInMenuBar([item.symbol], $0) }))
                .toggleStyle(.checkbox)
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

    /// 3 日新低的标记，和下拉菜单里的是同一张图；随行情出现、消失。
    @ViewBuilder
    private func threeDayLowBadge(_ symbol: String) -> some View {
        if let image = model.threeDayLowBadge(symbol) {
            Image(nsImage: image)
                .accessibilityLabel("3 日新低")
        }
    }

    /// 现价用文字颜色，涨跌幅放进和下拉菜单同一张的实心色块（见 MenuChip）；色块一样宽，各行上下对齐。
    /// 没有现价时写「--」，色块的位置空着。
    private func priceText(_ symbol: String) -> some View {
        HStack(spacing: 6) {
            if let line = model.priceLine(symbol) {
                Text(line.price)
                    .font(.callout.monospacedDigit())
                Image(nsImage: MenuChip.image(line.percent, fill: line.fill, minWidth: MenuChip.percentWidth))
                    .accessibilityLabel(line.percent)
            } else {
                Text("--")
                    .font(.callout.monospacedDigit())
                Color.clear
                    .frame(width: MenuChip.percentWidth, height: MenuChip.height)
            }
        }
        // 窄的时候让名称和提醒价让位，现价不折行。
        .fixedSize()
    }
}

/// 新建或重命名分组时填名字。名字不能用时在下面写明原因。
struct GroupNameEditor: View {
    let title: String
    let confirm: String
    let problem: (String) -> String?
    let onSave: (String) -> Void
    let onCancel: () -> Void

    @State private var name: String
    @State private var shownProblem: String?
    @FocusState private var focused: Bool

    init(title: String, name: String, confirm: String, problem: @escaping (String) -> String?,
         onSave: @escaping (String) -> Void, onCancel: @escaping () -> Void) {
        self.title = title
        self.confirm = confirm
        self.problem = problem
        self.onSave = onSave
        self.onCancel = onCancel
        _name = State(initialValue: name)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline)
            TextField("分组名", text: $name)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .onSubmit(save)
                .frame(width: 220)
            if let shownProblem {
                Text(shownProblem)
                    .font(.callout)
                    .foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("取消", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button(confirm, action: save)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(14)
        .onAppear { focused = true }
    }

    private func save() {
        if let reason = problem(name) {
            shownProblem = reason
            return
        }
        onSave(name)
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
        window.styleMask = [.titled, .closable, .resizable]
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 700, height: 460)
        window.setContentSize(NSSize(width: 760, height: 600))
        window.setFrameAutosaveName("WatchlistWindow")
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
