// 生成 App 图标，两套图样，在设置窗口里选：
//   AppIcon.icns       低调（默认，也是应用包的图标）：石墨灰底上几道灰色浪纹，最上一道略亮是“潮痕”，不带红绿、不像行情软件。
//   AppIconVivid.icns  醒目：夜色海面上升起的 K 线（红涨绿跌），潮水漫过底部，浪头一道亮线是“潮痕”。
// 改了图样再运行一次：swift app/icon/make-icon.swift [预览 png 所在目录]
import AppKit

let canvas: CGFloat = 1024

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: alpha)
}

func gradient(_ stops: [(UInt32, CGFloat)]) -> CGGradient {
    CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
               colors: stops.map { color($0.0) } as CFArray,
               locations: stops.map(\.1))!
}

/// 横跨图标的浪线，baseline 是平均水位，y 轴向上。菜单栏图标 `app/MenuBarIcon.swift` 用同样的弯度和相位，改了要一起看。
func wave(baseline: CGFloat, amplitude: CGFloat, phase: CGFloat, in rect: CGRect) -> CGMutablePath {
    let path = CGMutablePath()
    let steps = 96
    for i in 0...steps {
        let x = rect.minX + rect.width * CGFloat(i) / CGFloat(steps)
        let t = (x - rect.minX) / rect.width
        let y = baseline + amplitude * sin(t * .pi * 2.6 + phase)
        if i == 0 { path.move(to: CGPoint(x: x, y: y)) } else { path.addLine(to: CGPoint(x: x, y: y)) }
    }
    return path
}

enum Variant: String, CaseIterable { case subtle, vivid }

func drawIcon(_ ctx: CGContext, _ variant: Variant) {
    // macOS 图标网格：1024 画布里 824 见方的圆角主体，四周留给投影。
    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    let shape = CGPath(roundedRect: body, cornerWidth: 185, cornerHeight: 185, transform: nil)

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 28, color: color(0x000000, 0.35))
    ctx.addPath(shape)
    ctx.setFillColor(color(variant == .subtle ? 0x222428 : 0x0B1A33))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(shape)
    ctx.clip()
    switch variant {
    case .subtle: drawSubtle(ctx, body)
    case .vivid: drawVivid(ctx, body)
    }
    ctx.restoreGState()

    // 主体内沿一圈细高光，小尺寸下也能和深色程序坞分开。
    ctx.addPath(CGPath(roundedRect: body.insetBy(dx: 2, dy: 2), cornerWidth: 183, cornerHeight: 183, transform: nil))
    ctx.setStrokeColor(color(0xFFFFFF, 0.10))
    ctx.setLineWidth(4)
    ctx.strokePath()
}

/// 低调：石墨灰底，退潮后沙滩上的几道浪纹，只用灰阶。
func drawSubtle(_ ctx: CGContext, _ body: CGRect) {
    ctx.drawLinearGradient(gradient([(0x3A3D42, 0), (0x1E2023, 1)]),
                           start: CGPoint(x: 0, y: body.maxY), end: CGPoint(x: 0, y: body.minY), options: [])
    // 潮痕以下的湿沙略深一层。
    let mark = wave(baseline: 560, amplitude: 30, phase: 0.6, in: body)
    let wet = mark.mutableCopy()!
    wet.addLine(to: CGPoint(x: body.maxX, y: body.minY))
    wet.addLine(to: CGPoint(x: body.minX, y: body.minY))
    wet.closeSubpath()
    ctx.addPath(wet)
    ctx.setFillColor(color(0x000000, 0.18))
    ctx.fillPath()

    ctx.setLineCap(.round)
    // 下面几道旧浪纹越往下越淡。
    for (baseline, phase, alpha) in [(450.0, 1.3, 0.30), (350.0, 2.0, 0.20), (250.0, 2.7, 0.12)] as [(CGFloat, CGFloat, CGFloat)] {
        ctx.addPath(wave(baseline: baseline, amplitude: 24, phase: phase, in: body))
        ctx.setStrokeColor(color(0xC8CCD1, alpha))
        ctx.setLineWidth(14)
        ctx.strokePath()
    }
    ctx.addPath(mark)
    ctx.setStrokeColor(color(0xD9DDE2, 0.85))
    ctx.setLineWidth(22)
    ctx.strokePath()
}

func drawVivid(_ ctx: CGContext, _ body: CGRect) {
    // 夜空：上深蓝、下偏青，右上一点月光。
    ctx.drawLinearGradient(gradient([(0x0A1630, 0), (0x123A5A, 1)]),
                           start: CGPoint(x: 0, y: body.maxY), end: CGPoint(x: 0, y: body.minY), options: [])
    ctx.drawRadialGradient(
        CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                   colors: [color(0x5FA8C8, 0.35), color(0x5FA8C8, 0)] as CFArray, locations: [0, 1])!,
        startCenter: CGPoint(x: 760, y: 800), startRadius: 0,
        endCenter: CGPoint(x: 760, y: 800), endRadius: 420, options: [])

    // K 线：一路走高，红涨绿跌。(中心 x, 实体下沿, 实体上沿, 影线下沿, 影线上沿, 涨?)
    let candles: [(CGFloat, CGFloat, CGFloat, CGFloat, CGFloat, Bool)] = [
        (287, 320, 470, 280, 520, true),
        (437, 370, 520, 330, 575, false),
        (587, 400, 640, 360, 690, true),
        (737, 520, 780, 470, 830, true),
    ]
    let bodyWidth: CGFloat = 88
    let wickWidth: CGFloat = 16
    for (x, low, high, wickLow, wickHigh, up) in candles {
        let fill = up ? color(0xF0524A) : color(0x2FBF71)
        ctx.setFillColor(fill)
        ctx.addPath(CGPath(roundedRect: CGRect(x: x - wickWidth / 2, y: wickLow, width: wickWidth, height: wickHigh - wickLow),
                           cornerWidth: wickWidth / 2, cornerHeight: wickWidth / 2, transform: nil))
        ctx.fillPath()
        ctx.addPath(CGPath(roundedRect: CGRect(x: x - bodyWidth / 2, y: low, width: bodyWidth, height: high - low),
                           cornerWidth: 14, cornerHeight: 14, transform: nil))
        ctx.fillPath()
    }

    // 潮水：后一层浅、前一层深，漫过 K 线底部。
    func water(baseline: CGFloat, amplitude: CGFloat, phase: CGFloat, top: UInt32, bottom: UInt32, alpha: CGFloat) {
        let crest = wave(baseline: baseline, amplitude: amplitude, phase: phase, in: body)
        let fillPath = crest.mutableCopy()!
        fillPath.addLine(to: CGPoint(x: body.maxX, y: body.minY))
        fillPath.addLine(to: CGPoint(x: body.minX, y: body.minY))
        fillPath.closeSubpath()
        ctx.saveGState()
        ctx.setAlpha(alpha)
        ctx.addPath(fillPath)
        ctx.clip()
        ctx.drawLinearGradient(gradient([(top, 0), (bottom, 1)]),
                               start: CGPoint(x: 0, y: baseline + amplitude), end: CGPoint(x: 0, y: body.minY), options: [])
        ctx.restoreGState()
    }
    water(baseline: 350, amplitude: 22, phase: 1.4, top: 0x3FB8C4, bottom: 0x14607A, alpha: 0.55)
    water(baseline: 305, amplitude: 26, phase: 0.2, top: 0x2BA3B4, bottom: 0x0B3B57, alpha: 0.96)

    // 潮痕：前浪浪头上的亮线。
    ctx.addPath(wave(baseline: 305, amplitude: 26, phase: 0.2, in: body))
    ctx.setStrokeColor(color(0xE6FBFF, 0.9))
    ctx.setLineWidth(14)
    ctx.setLineCap(.round)
    ctx.strokePath()
}

func png(size: Int, _ variant: Variant) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let ctx = NSGraphicsContext(bitmapImageRep: rep)!.cgContext
    ctx.interpolationQuality = .high
    ctx.scaleBy(x: CGFloat(size) / canvas, y: CGFloat(size) / canvas)
    drawIcon(ctx, variant)
    return rep.representation(using: .png, properties: [:])!
}

let here = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
for variant in Variant.allCases {
    let name = variant == .subtle ? "AppIcon" : "AppIconVivid"
    let iconset = FileManager.default.temporaryDirectory.appendingPathComponent("\(name).iconset")
    try? FileManager.default.removeItem(at: iconset)
    try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
    for base in [16, 32, 128, 256, 512] {
        try png(size: base, variant).write(to: iconset.appendingPathComponent("icon_\(base)x\(base).png"))
        try png(size: base * 2, variant).write(to: iconset.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
    }
    if CommandLine.arguments.count > 1 {
        let preview = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent("\(name).png")
        try png(size: 1024, variant).write(to: preview)
    }
    let output = here.appendingPathComponent("\(name).icns")
    let iconutil = Process()
    iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
    iconutil.arguments = ["-c", "icns", iconset.path, "-o", output.path]
    try iconutil.run()
    iconutil.waitUntilExit()
    precondition(iconutil.terminationStatus == 0, "iconutil 失败")
    print("已生成 \(output.path)")
}
