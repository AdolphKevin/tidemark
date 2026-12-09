import AppKit

/// 隐藏行情或菜单栏上没有勾选的票时，菜单栏上显示的图标（用户 2026-12-09 选定）。
///
/// 取低调 App 图标的浪纹（`app/icon/make-icon.swift` 的 `wave`，同样的弯度和相位）：三道横向浪线，
/// 最上一道粗而实是潮痕，下面两道越往下越淡。不带坐标轴、箭头和红绿，看不出是行情软件。
/// 不指定颜色时画成模板图，由系统按深色、浅色菜单栏着色；指定颜色（低调配色）时直接用那个颜色画、不做模板图：
/// 模板图加 `contentTintColor` 在菜单栏上会被系统的混合效果压成近黑（2026-12-09 实测，比菜单栏底色还暗）。
/// 改了浪纹，App 图标也要一起看。
enum MenuBarIcon {
    static let template = make(tint: nil)

    /// tint 可以是随深浅色变化的动态颜色，画的时候按菜单栏当时的外观取值。
    static func image(tint: NSColor?) -> NSImage {
        tint.map { make(tint: $0) } ?? template
    }

    private static func make(tint: NSColor?) -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            let base = tint ?? .black
            for line in lines {
                ctx.addPath(wave(baseline: line.baseline, phase: line.phase, in: rect))
                ctx.setStrokeColor(base.withAlphaComponent(line.alpha).cgColor)
                ctx.setLineWidth(line.width)
                ctx.strokePath()
            }
            return true
        }
        image.isTemplate = tint == nil
        image.accessibilityDescription = "潮痕"
        return image
    }

    /// 自上而下：潮痕，两道旧浪纹。baseline 从画布底边量起（pt）。
    private static let lines: [(baseline: CGFloat, width: CGFloat, alpha: CGFloat, phase: CGFloat)] = [
        (12.5, 1.8, 1.0, 0.6),
        (8.5, 1.3, 0.7, 1.3),
        (4.5, 1.3, 0.5, 2.0),
    ]

    private static let amplitude: CGFloat = 1.3
    private static let inset: CGFloat = 2

    private static func wave(baseline: CGFloat, phase: CGFloat, in rect: CGRect) -> CGPath {
        let path = CGMutablePath()
        let steps = 48
        for i in 0...steps {
            let t = CGFloat(i) / CGFloat(steps)
            let x = rect.minX + inset + (rect.width - inset * 2) * t
            let y = rect.minY + baseline + amplitude * sin(t * .pi * 2.6 + phase)
            if i == 0 { path.move(to: CGPoint(x: x, y: y)) } else { path.addLine(to: CGPoint(x: x, y: y)) }
        }
        return path
    }
}
