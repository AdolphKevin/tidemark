import AppKit
import TidemarkCore

/// 3 日新低的标记：和上市板块、到价提醒的标记一样大的圆角色块，里面一个白色的「↓ 到底线」。
/// 底色用配色里「跌」的色块颜色（低调是深绿），和涨跌幅色块的意思一致；不分涨跌的配色用石墨灰。
enum ThreeDayLowBadge {
    static func image(fill: NSColor) -> NSImage {
        let side = BoardBadge.side
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            fill.setFill()
            NSBezierPath(roundedRect: rect, xRadius: 3.5, yRadius: 3.5).fill()
            let config = NSImage.SymbolConfiguration(pointSize: 9, weight: .bold)
                .applying(.init(paletteColors: [.white]))
            if let arrow = NSImage(systemSymbolName: "arrow.down.to.line", accessibilityDescription: nil)?
                .withSymbolConfiguration(config) {
                let size = arrow.size
                arrow.draw(in: NSRect(x: (rect.width - size.width) / 2, y: (rect.height - size.height) / 2,
                                      width: size.width, height: size.height))
            }
            return true
        }
        image.accessibilityDescription = "3 日新低"
        return image
    }

    static func attachment(fill: NSColor, font: NSFont) -> NSAttributedString {
        BoardBadge.attachment(image(fill: fill), font: font)
    }
}

/// 哪些自选当天创了 3 日新低：当天最低价低于前两个交易日的最低价（用户 2026-12-16）。
/// 报价换日或收盘后再读日线缓存。自动补的次数和全局 30 分钟暂停由日线缓存统一记录，
/// 暂停期间照常处理其他票的本地日线和收盘报价。通达信自编指数仍每天取一次。
@MainActor
final class ThreeDayLows {
    private let service = StructureService()
    private var symbols: [String] = []
    private var quotes: [String: Quote] = [:]
    private var references: [String: ThreeDayLowReference] = [:]
    private var latest: [String: ThreeDayLowReference.Key] = [:]
    private var processed: [String: ThreeDayLowReference.Key] = [:]
    /// 因暂停还没有发出补缺请求的票，到期随报价再处理。
    private var deferred: [String: Date] = [:]
    /// 判断出错已经记过日志的票，换了前两天的日线再记。
    private var reported: Set<String> = []
    private var loader: Task<Void, Never>?

    private(set) var marked: Set<String> = []
    /// 标记有变化时调用，菜单和自选管理窗口据此重画。
    var onChange: (() -> Void)?

    /// 自选或报价变了：先用手上的日线重新判断，再取缺的和过期的。
    func update(symbols: [String], quotes: [String: Quote]) {
        self.symbols = symbols.filter(StructureService.supportsStructure(symbol:))
        self.quotes = quotes
        let kept = Set(self.symbols)
        processed = processed.filter { kept.contains($0.key) }
        deferred = deferred.filter { kept.contains($0.key) }
        references = references.filter { kept.contains($0.key) }
        let now = Date()
        latest = quotes.mapValues { ThreeDayLowReference.Key($0, at: now) }
        for symbol in self.symbols {
            guard let key = latest[symbol] else { continue }
            if processed[symbol]?.sharesHistory(with: key) != true { references[symbol] = nil }
            if let until = deferred[symbol], until <= now {
                processed[symbol] = nil
                deferred[symbol] = nil
            }
        }
        evaluate()
        loadMissing()
    }

    /// 手动操作补全缓存后立即恢复判断，休市时也不必等下一次报价。
    func historyChanged(_ symbol: String) {
        guard !TdxIndexes.contains(symbol) else { return }
        processed[symbol] = nil
        deferred[symbol] = nil
        loadMissing()
    }

    private func evaluate() {
        var next: Set<String> = []
        for symbol in symbols {
            guard let reference = references[symbol], reference.isCurrent(), let quote = quotes[symbol] else { continue }
            do {
                if try reference.isNewLow(quote) == true { next.insert(symbol) }
            } catch {
                if reported.insert(symbol).inserted {
                    NSLog("潮痕：%@ 判断不了 3 日新低：%@", symbol, error.localizedDescription)
                }
            }
        }
        guard next != marked else { return }
        marked = next
        onChange?()
    }

    private func loadMissing() {
        guard loader == nil else { return }
        let pending = symbols.filter { latest[$0] != nil && processed[$0] != latest[$0] }
        guard !pending.isEmpty else { return }
        loader = Task { [weak self, service] in
            for symbol in pending {
                guard let self, !Task.isCancelled else { return }
                guard let quote = quotes[symbol], let key = latest[symbol], symbols.contains(symbol) else { continue }
                processed[symbol] = key
                deferred[symbol] = nil
                do {
                    let reference = try await service.threeDayLowReference(for: quote)
                    guard processed[symbol] == key, latest[symbol] == key else { continue }
                    references[symbol] = reference
                    reported.remove(symbol)
                } catch {
                    guard processed[symbol] == key, latest[symbol] == key else { continue }
                    references[symbol] = nil
                    if let pause = error as? DailyFillPaused {
                        deferred[symbol] = pause.until
                    } else {
                        if TdxIndexes.contains(symbol) { deferred[symbol] = Date().addingTimeInterval(30 * 60) }
                        NSLog("潮痕：%@ 前两天的日线没取到，不标 3 日新低：%@", symbol, error.localizedDescription)
                    }
                }
                evaluate()
            }
            // 取数过程中有新自选、换日、收盘或手动补全，再处理一次最新报价。
            self?.loader = nil
            self?.loadMissing()
        }
    }
}
