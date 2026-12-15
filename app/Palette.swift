import AppKit
import TidemarkCore

/// 菜单栏和下拉菜单用的颜色。菜单栏的文字颜色里，低调配色随系统深浅色切换：
/// 深色（黑色菜单栏）上用暗灰和压低饱和度、亮度的红绿，亮度和灰色相近，彩色的那只不会比别的更跳；
/// 浅色菜单栏上用中灰和偏深的红绿。
/// 下拉菜单和自选管理窗口不用这些文字颜色：现价、涨跌额用文字颜色，带涨跌意思的数放进色块（见 MenuChip），色块的颜色在这里。
struct Palette {
    let name: NSColor
    let neutral: NSColor
    let red: NSColor
    let green: NSColor
    let stale: NSColor
    /// 隐藏行情时图标的颜色；nil 表示用模板图、由系统按菜单栏着色。有颜色时图标直接用它画（见 MenuBarIcon）。
    let iconTint: NSColor?
    /// 下拉菜单和自选管理窗口色块的底色，上面是白字，对比度都在 4.5 以上；深浅色菜单用同一组。
    /// 低调用深红深绿：白底页面上菜单底色是中灰，深色块比和底色一样亮的中间色清楚、不发闷，深色背景上也不跳（用户 2026-12-11）。
    let chipRed: NSColor
    let chipGreen: NSColor

    func color(for tint: TickerFormat.Tint?) -> NSColor {
        switch tint {
        case .red: return red
        case .green: return green
        case nil: return neutral
        }
    }

    /// 不分涨跌的配色和平盘用石墨灰色块。
    func chipFill(for tint: TickerFormat.Tint?) -> NSColor {
        switch tint {
        case .red: return chipRed
        case .green: return chipGreen
        case nil: return Self.chipNeutral
        }
    }

    private static let chipNeutral = rgb(0x5C5C60)

    static func of(_ style: ColorStyle) -> Palette {
        style.isSubtle ? subtle : standard
    }

    static let standard = Palette(
        name: .labelColor,
        neutral: .labelColor,
        red: .systemRed,
        green: .systemGreen,
        stale: .secondaryLabelColor,
        iconTint: nil,
        chipRed: rgb(0xC8403A),
        chipGreen: rgb(0x1F7F48))

    static let subtle = Palette(
        name: dynamic(dark: 0x646464, light: 0x8A8A8A),
        neutral: dynamic(dark: 0x7C7C7C, light: 0x6E6E6E),
        red: dynamic(dark: 0xA6716B, light: 0xA0574F),
        green: dynamic(dark: 0x678B71, light: 0x4D7558),
        stale: dynamic(dark: 0x484848, light: 0xB4B4B4),
        iconTint: dynamic(dark: 0x6A6A6A, light: 0x8A8A8A),
        chipRed: rgb(0x8C3F38),
        chipGreen: rgb(0x2E5E3E))

    private static func dynamic(dark: Int, light: Int) -> NSColor {
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? rgb(dark) : rgb(light)
        }
    }

    private static func rgb(_ hex: Int) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
                green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255,
                alpha: 1)
    }
}
