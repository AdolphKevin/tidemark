import AppKit

/// 下拉菜单里带涨跌意思的数（自选行的涨跌幅、涨跌家数、放量缩量）：实心胶囊色块上的半粗白字。
/// 自选管理窗口的涨跌幅用同一张图，两处看起来一样（用户 2026-12-15）。
/// 下拉菜单是半透明的，深色菜单叠在白底网页上时底色成了中灰，彩色和灰色的字都和底色差不多亮（用户 2026-12-11 截图：
/// 涨跌数字被系统淡化成 #799B84，底色 #929292）。色块是自己画的实底，白字的对比度不随菜单后面的内容变，
/// 和板块标记一样在什么背景上都看得清。
enum MenuChip {
    static let height: CGFloat = 16
    private static let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
    private static let padding: CGFloat = 7

    /// 自选行涨跌幅那一列的色块一样宽，放得下「+20.00%」，数字靠右对齐；更长的（新股上市首日）按字加宽。
    static let percentWidth: CGFloat = ceil(textWidth("+20.00%") + padding * 2)

    static func image(_ text: String, fill: NSColor, minWidth: CGFloat = 0) -> NSImage {
        let string = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: NSColor.white])
        let width = max(minWidth, ceil(string.size().width + padding * 2))
        let image = NSImage(size: NSSize(width: width, height: height), flipped: false) { rect in
            fill.setFill()
            NSBezierPath(roundedRect: rect, xRadius: height / 2, yRadius: height / 2).fill()
            // 数字的字高在色块里上下居中：基线放在 (高 - 字高) / 2，draw(at:) 的点在基线下方一个下伸部。
            let baseline = ((rect.height - font.capHeight) / 2).rounded()
            string.draw(at: NSPoint(x: rect.maxX - padding - string.size().width, y: baseline + font.descender))
            return true
        }
        image.accessibilityDescription = text
        return image
    }

    /// 接在行文字里的色块，按行文字的字高居中。
    static func attachment(_ text: String, fill: NSColor, minWidth: CGFloat = 0, alignedTo rowFont: NSFont) -> NSAttributedString {
        let attachment = NSTextAttachment()
        attachment.image = image(text, fill: fill, minWidth: minWidth)
        let size = attachment.image!.size
        attachment.bounds = CGRect(x: 0, y: ((rowFont.capHeight - height) / 2).rounded(), width: size.width, height: height)
        return NSAttributedString(attachment: attachment)
    }

    private static func textWidth(_ text: String) -> CGFloat {
        NSAttributedString(string: text, attributes: [.font: font]).size().width
    }
}
