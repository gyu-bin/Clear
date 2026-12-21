// Render the app icons and menu bar templates from the same source.
// Usage: swift scripts/generate-icon.swift [optional preview directory]
import AppKit

let catalog = "Clear/Resources/Assets.xcassets"
let output = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? "\(catalog)/AppIcon.appiconset")
let space = CGColorSpace(name: CGColorSpace.sRGB)!

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255,
            blue: CGFloat(hex & 255) / 255, alpha: alpha)
}

func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat) -> CGPath {
    CGPath(roundedRect: CGRect(x: x, y: y, width: w, height: h),
           cornerWidth: r, cornerHeight: r, transform: nil)
}

extension CGContext {
    func paint(_ path: CGPath, _ colors: [CGColor], from: CGPoint, to: CGPoint, stops: [CGFloat]? = nil) {
        saveGState()
        addPath(path)
        clip()
        let shading = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: stops)!
        drawLinearGradient(shading, start: from, end: to, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        restoreGState()
    }

    func fill(_ path: CGPath, _ ink: CGColor) {
        addPath(path)
        setFillColor(ink)
        fillPath()
    }

    func shadow(_ path: CGPath, _ ink: CGColor, scale: CGFloat, offset: CGFloat, blur: CGFloat) {
        saveGState()
        setShadow(offset: CGSize(width: 0, height: -offset * scale), blur: blur * scale, color: ink)
        fill(path, ink)
        restoreGState()
    }
}

func plate() -> CGPath {
    let path = CGMutablePath()
    path.move(to: CGPoint(x: -135, y: 412))
    for n in 0..<4 {
        let t = CGAffineTransform(rotationAngle: -.pi / 2 * CGFloat(n))
        path.addLine(to: CGPoint(x: 135, y: 412), transform: t)
        path.addCurve(to: CGPoint(x: 353, y: 353), control1: CGPoint(x: 264, y: 412),
                      control2: CGPoint(x: 306, y: 400), transform: t)
        path.addCurve(to: CGPoint(x: 412, y: 135), control1: CGPoint(x: 400, y: 306),
                      control2: CGPoint(x: 412, y: 264), transform: t)
    }
    path.closeSubpath()
    return path
}
// The drive follows the standard icon grid so macOS can use its outline directly.
func shell(bottom: CGFloat) -> CGPath {
    let p = CGMutablePath()
    p.move(to: CGPoint(x: -412, y: 430))
    p.addLine(to: CGPoint(x: 412, y: 430))
    p.addLine(to: CGPoint(x: 412, y: bottom + 166))
    p.addCurve(to: CGPoint(x: 223, y: bottom), control1: CGPoint(x: 412, y: bottom + 44), control2: CGPoint(x: 363, y: bottom))
    p.addLine(to: CGPoint(x: -223, y: bottom))
    p.addCurve(to: CGPoint(x: -412, y: bottom + 166), control1: CGPoint(x: -363, y: bottom), control2: CGPoint(x: -412, y: bottom + 44))
    p.closeSubpath()
    return p
}

func drive(_ ctx: CGContext, scale: CGFloat, small: Bool) {
    let chassis = plate()
    ctx.shadow(chassis, color(0x0C1421, 0.34), scale: scale, offset: 13, blur: 23)
    ctx.saveGState()
    defer { ctx.restoreGState() }
    ctx.addPath(chassis)
    ctx.clip()
    ctx.paint(chassis, [color(0x15181D), color(0x43494F), color(0x33383D), color(0x373C42), color(0x16191D)],
              from: CGPoint(x: -408, y: 0), to: CGPoint(x: 408, y: 0), stops: [0, 0.12, 0.36, 0.84, 1])
    ctx.paint(chassis, [color(0x000000, 0), color(0x000000, 0.42)],
              from: CGPoint(x: 0, y: -362), to: CGPoint(x: 0, y: -412))
    let lip = shell(bottom: -251)
    ctx.shadow(lip, color(0x08090A, 0.55), scale: scale, offset: 10, blur: 12)
    ctx.paint(lip, [color(0x717780), color(0xD2D7DB), color(0x969DA4), color(0x9A9FA5), color(0xC3C7CC), color(0x545A64)],
              from: CGPoint(x: -412, y: 0), to: CGPoint(x: 412, y: 0), stops: [0, 0.065, 0.18, 0.81, 0.92, 1])
    let top = shell(bottom: -219)
    ctx.paint(top, [color(0xE7EBEE), color(0xFFFFFF), color(0xCED3D8)],
              from: CGPoint(x: -93, y: 391), to: CGPoint(x: 93, y: -219))
    if !small {
        ctx.saveGState()
        ctx.addPath(top)
        ctx.clip()
        ctx.setLineWidth(9)
        ctx.setStrokeColor(color(0xFFFFFF, 0.8))
        ctx.addPath(top)
        ctx.strokePath()
        ctx.restoreGState()
    }

    let h: CGFloat = small ? 54 : 32
    let rail = rect(-265, -326 - h/2, 530, h, h/2)
    ctx.shadow(rail, color(0xFFFFFF, 0.25), scale: scale, offset: 2, blur: 1)
    ctx.fill(rail, color(0x13171B))
    let indicator = rect(-261, -326 - h/2 + 4, 358, h - 8, h/2 - 4)
    ctx.paint(indicator, [color(0x2BB6AE), color(0x8FF7E7)],
              from: CGPoint(x: 0, y: -326 + h/2), to: CGPoint(x: 0, y: -326 - h/2))
}

// A flared hand brush, drawn in local coordinates with the handle pointing up.
func brush(_ ctx: CGContext, scale: CGFloat, small: Bool, template: Bool) {
    ctx.saveGState()
    defer { ctx.restoreGState() }
    ctx.translateBy(x: template ? 42 : 15, y: template ? -2 : 94)
    let factor: CGFloat = template ? 1.46 : (small ? 0.97 : 0.94)
    ctx.scaleBy(x: factor, y: factor * 0.91)
    ctx.rotate(by: -.pi * 0.218)
    let handle = CGMutablePath()
    handle.move(to: CGPoint(x: -170, y: -30))
    handle.addCurve(to: CGPoint(x: -120, y: 60), control1: CGPoint(x: -170, y: 27), control2: CGPoint(x: -158, y: 51))
    handle.addCurve(to: CGPoint(x: -68, y: 125), control1: CGPoint(x: -78, y: 70), control2: CGPoint(x: -65, y: 82))
    handle.addLine(to: CGPoint(x: -82, y: 275))
    handle.addCurve(to: CGPoint(x: 82, y: 275), control1: CGPoint(x: -92, y: 396), control2: CGPoint(x: 92, y: 396))
    handle.addLine(to: CGPoint(x: 68, y: 125))
    handle.addCurve(to: CGPoint(x: 120, y: 60), control1: CGPoint(x: 65, y: 82), control2: CGPoint(x: 78, y: 70))
    handle.addCurve(to: CGPoint(x: 170, y: -30), control1: CGPoint(x: 158, y: 51), control2: CGPoint(x: 170, y: 27))
    handle.closeSubpath()

    let head = CGMutablePath()
    head.move(to: CGPoint(x: -160, y: -60))
    head.addCurve(to: CGPoint(x: -223, y: -234), control1: CGPoint(x: -166, y: -125), control2: CGPoint(x: -191, y: -193))
    head.addQuadCurve(to: CGPoint(x: -213, y: -264), control: CGPoint(x: -236, y: -253))
    head.addCurve(to: CGPoint(x: 213, y: -264), control1: CGPoint(x: -125, y: -302), control2: CGPoint(x: 125, y: -302))
    head.addQuadCurve(to: CGPoint(x: 223, y: -234), control: CGPoint(x: 236, y: -253))
    head.addCurve(to: CGPoint(x: 160, y: -60), control1: CGPoint(x: 191, y: -193), control2: CGPoint(x: 166, y: -125))
    head.closeSubpath()
    if template {
        // Leave the ferrule open so it stays legible at menu bar size.
        ctx.addPath(handle)
        ctx.addEllipse(in: CGRect(x: -37, y: 233, width: 74, height: 74))
        ctx.fillPath(using: .evenOdd)
        ctx.clip(to: CGRect(x: -256, y: -336, width: 512, height: 246))
        ctx.fill(head, color(0x000000))
        return
    }
    let band = rect(-178, -102, 356, 99, 23)
    ctx.setShadow(offset: CGSize(width: 0, height: -14 * scale), blur: 21 * scale, color: color(0x0A2731,0.32))
    ctx.beginTransparencyLayer(auxiliaryInfo: nil)
    ctx.paint(handle, [color(0x45C5B4), color(0x159B90), color(0x086B6A), color(0x064948)],
              from: CGPoint(x: -84, y: 225), to: CGPoint(x: 110, y: 179), stops: [0, 0.24, 0.75, 1])
    if !small {
        ctx.saveGState()
        ctx.addPath(handle)
        ctx.clip()
        ctx.setLineWidth(11)
        ctx.setStrokeColor(color(0xFFFFFF,0.19))
        ctx.addPath(handle)
        ctx.strokePath()
        ctx.restoreGState()
        ctx.fill(rect(-29, 247, 58, 58, 29), color(0x8ACAC4))
        ctx.fill(rect(-29, 251, 58, 58, 29), color(0x064D4D))
        ctx.fill(rect(-24, 251, 48, 45, 22), color(0xDFE4E5))
    }
    ctx.paint(head, [color(0x053B3C), color(0x0C766F), color(0x20A99B), color(0x4ABAA9)],
              from: CGPoint(x: 0, y: -75), to: CGPoint(x: 0, y: -300))
    ctx.saveGState()
    ctx.addPath(head)
    ctx.clip()
    let count = small ? 2 : 4
    for i in -count...count {
        let d = CGFloat(i) / CGFloat(count)
        let line = CGMutablePath()
        line.move(to: CGPoint(x: d * 133, y: -100))
        line.addQuadCurve(to: CGPoint(x: d * 202 - 8, y: -308), control: CGPoint(x: d * 148, y: -208))
        line.addLine(to: CGPoint(x: d * 202 + 8, y: -308))
        line.addQuadCurve(to: CGPoint(x: d * 133, y: -100), control: CGPoint(x: d * 152, y: -208))
        ctx.fill(line, color(0x003B3E,0.40))
    }
    ctx.restoreGState()
    ctx.shadow(band, color(0x091C22,0.30), scale: scale, offset: 6, blur: 9)
    ctx.paint(band, [color(0x7F898E), color(0xF8FFFF), color(0xCFD6DA), color(0xADB8BE), color(0xE1E9EB), color(0x798288)],
              from: CGPoint(x: -178, y: 0), to: CGPoint(x: 178, y: 0), stops: [0, 0.12, 0.32, 0.73, 0.93, 1])
    ctx.endTransparencyLayer()
}

func render(_ size: Int, template: Bool = false) -> Data {
    let scale = CGFloat(size) / 1024
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                        space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.scaleBy(x: scale, y: scale)
    ctx.translateBy(x: 512, y: 512)
    if !template { drive(ctx, scale: scale, small: size <= 32) }
    brush(ctx, scale: scale, small: size <= 32, template: template)
    return NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!
}

for size in [16, 32, 64, 128, 256, 512, 1024] {
    try render(size).write(to: output.appendingPathComponent("icon_\(size).png"))
}

let menuOutput = output.pathExtension == "appiconset"
    ? output.deletingLastPathComponent().appendingPathComponent("ClearMenu.imageset")
    : output
try FileManager.default.createDirectory(at: menuOutput, withIntermediateDirectories: true)
for size in [18, 36] {
    try render(size, template: true).write(to: menuOutput.appendingPathComponent("menu_\(size).png"))
}
