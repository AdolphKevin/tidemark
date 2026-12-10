import AppKit
import TidemarkCore

/// 创业板、科创板、北交所的标记：圆角色块上一个白字。下拉菜单和自选管理窗口共用这一张图，主板和非股票没有标记。
enum BoardBadge {
    static let side: CGFloat = 15

    private static let fills: [ListingBoard: NSColor] = [
        .chiNext: NSColor(srgbRed: 0.82, green: 0.48, blue: 0.24, alpha: 1),  // 创：琥珀
        .star: NSColor(srgbRed: 0.49, green: 0.40, blue: 0.80, alpha: 1),     // 科：紫，避开菜单选中时的蓝
        .beijing: NSColor(srgbRed: 0.24, green: 0.59, blue: 0.53, alpha: 1),  // 北：青
    ]

    private static var cache: [ListingBoard: NSImage] = [:]

    static func image(for symbol: String) -> NSImage? {
        guard let board = ListingBoard(symbol: symbol) else { return nil }
        return image(for: board)
    }

    static func image(for board: ListingBoard) -> NSImage? {
        if let cached = cache[board] { return cached }
        guard let mark = board.mark, let fill = fills[board] else { return nil }
        let size = NSSize(width: side, height: side)
        let image = NSImage(size: size, flipped: false) { rect in
            fill.setFill()
            NSBezierPath(roundedRect: rect, xRadius: 3.5, yRadius: 3.5).fill()
            let text = NSAttributedString(string: mark, attributes: [
                .font: NSFont.systemFont(ofSize: 10.5, weight: .semibold),
                .foregroundColor: NSColor.white,
            ])
            let bounds = text.boundingRect(with: rect.size, options: [.usesLineFragmentOrigin, .usesFontLeading])
            text.draw(at: NSPoint(x: (rect.width - bounds.width) / 2, y: (rect.height - bounds.height) / 2))
            return true
        }
        image.accessibilityDescription = board.title
        cache[board] = image
        return image
    }

    /// 接在下拉菜单行文字后面的标记，按行文字的字高居中。
    static func attachment(for symbol: String, font: NSFont) -> NSAttributedString? {
        image(for: symbol).map { attachment($0, font: font) }
    }

    /// 同样大小的其他标记（如到价提醒的铃铛）也这样接在行文字后面。
    static func attachment(_ image: NSImage, font: NSFont) -> NSAttributedString {
        let attachment = NSTextAttachment()
        attachment.image = image
        attachment.bounds = CGRect(x: 0, y: ((font.capHeight - side) / 2).rounded(), width: side, height: side)
        return NSAttributedString(attachment: attachment)
    }
}
