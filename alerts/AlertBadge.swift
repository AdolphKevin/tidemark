import AppKit

/// 设了到价提醒的票在下拉菜单里名称后面的标记：和上市板块标记一样大的圆角色块，里面一个白色铃铛。
/// 提醒的价格和备注在这只票的二级菜单里，自选行上不写，免得挤占现价（用户 2026-12-10）。
enum AlertBadge {
    static let image: NSImage = {
        let side = BoardBadge.side
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            // 石墨灰：避开红绿涨跌色、板块标记的琥珀紫青和菜单选中时的蓝。
            NSColor(srgbRed: 0.50, green: 0.50, blue: 0.53, alpha: 1).setFill()
            NSBezierPath(roundedRect: rect, xRadius: 3.5, yRadius: 3.5).fill()
            let config = NSImage.SymbolConfiguration(pointSize: 9, weight: .semibold)
                .applying(.init(paletteColors: [.white]))
            if let bell = NSImage(systemSymbolName: "bell.fill", accessibilityDescription: nil)?.withSymbolConfiguration(config) {
                let size = bell.size
                bell.draw(in: NSRect(x: (rect.width - size.width) / 2, y: (rect.height - size.height) / 2,
                                     width: size.width, height: size.height))
            }
            return true
        }
        image.accessibilityDescription = "到价提醒"
        return image
    }()

    static func attachment(font: NSFont) -> NSAttributedString {
        BoardBadge.attachment(image, font: font)
    }
}
