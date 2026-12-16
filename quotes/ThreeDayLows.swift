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
/// 前两天的日线每只票每天取一次，一只一只取；报价每刷新一轮重新判断一次，比较交给 Rust。
/// 取不到或判断不了的票不标，写进日志，过几分钟随下一轮报价重取。
@MainActor
final class ThreeDayLows {
    private let service = StructureService()
    private var symbols: [String] = []
    private var quotes: [String: Quote] = [:]
    private var references: [String: ThreeDayLowReference] = [:]
    private var retryAfter: [String: Date] = [:]
    /// 判断出错已经记过日志的票，换了前两天的日线再记。
    private var reported: Set<String> = []
    private var loader: Task<Void, Never>?
    private static let retryDelay: TimeInterval = 5 * 60

    private(set) var marked: Set<String> = []
    /// 标记有变化时调用，菜单和自选管理窗口据此重画。
    var onChange: (() -> Void)?

    /// 自选或报价变了：先用手上的日线重新判断，再取缺的和过期的。
    func update(symbols: [String], quotes: [String: Quote]) {
        self.symbols = symbols.filter(StructureService.supportsStructure(symbol:))
        self.quotes = quotes
        let kept = Set(self.symbols)
        references = references.filter { kept.contains($0.key) }
        evaluate()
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
        let now = Date()
        let pending = symbols.filter { symbol in
            references[symbol]?.isCurrent(at: now) != true && (retryAfter[symbol] ?? .distantPast) <= now
        }
        guard !pending.isEmpty else { return }
        loader = Task { [weak self, service] in
            for symbol in pending {
                if Task.isCancelled { break }
                let result: Result<ThreeDayLowReference, Error>
                do {
                    result = .success(try await service.threeDayLowReference(symbol: symbol))
                } catch {
                    result = .failure(error)
                }
                guard let self else { return }
                switch result {
                case .success(let reference):
                    references[symbol] = reference
                    retryAfter[symbol] = nil
                    reported.remove(symbol)
                    evaluate()
                case .failure(let error):
                    retryAfter[symbol] = Date().addingTimeInterval(Self.retryDelay)
                    NSLog("潮痕：%@ 前两天的日线没取到，不标 3 日新低：%@", symbol, error.localizedDescription)
                }
            }
            // 取的时候新加进自选的票接着取；没取成的要等重试时间，不会在这里打转。
            self?.loader = nil
            self?.loadMissing()
        }
    }
}
