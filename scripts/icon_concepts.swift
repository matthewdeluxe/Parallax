import AppKit

// Renders five Parallax app-icon concepts (1024×1024 PNGs) plus a comparison sheet.
// Usage: swift scripts/icon_concepts.swift <output-dir>

let S: CGFloat = 1024
let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
func squircle() -> NSBezierPath { NSBezierPath(roundedRect: tile, xRadius: 185, yRadius: 185) }
func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: a)
}
func grad(_ colors: [NSColor]) -> NSGradient { NSGradient(colors: colors)! }

func render(_ draw: (CGContext) -> Void) -> NSImage {
    let img = NSImage(size: NSSize(width: S, height: S))
    img.lockFocus()
    let ctx = NSGraphicsContext.current!.cgContext
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: NSColor.black.withAlphaComponent(0.35).cgColor)
    NSColor.black.setFill()
    squircle().fill()
    ctx.restoreGState()

    ctx.saveGState()
    squircle().addClip()
    draw(ctx)
    grad([NSColor.white.withAlphaComponent(0.10), NSColor.white.withAlphaComponent(0)])
        .draw(in: CGRect(x: 100, y: 560, width: 824, height: 364), angle: -90)
    let edge = squircle()
    edge.lineWidth = 6
    NSColor.white.withAlphaComponent(0.14).setStroke()
    edge.stroke()
    ctx.restoreGState()
    img.unlockFocus()
    return img
}

func save(_ img: NSImage, _ path: String) {
    let rep = NSBitmapImageRep(data: img.tiffRepresentation!)!
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
}

func rounded(_ r: CGRect, _ radius: CGFloat) -> NSBezierPath { NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius) }

// 1 — Glass Panes: three frosted panes sliding past each other in depth.
let glass = render { ctx in
    grad([rgb(6, 16, 44), rgb(14, 64, 110), rgb(28, 168, 196)]).draw(in: tile, angle: 60)
    grad([rgb(130, 245, 255, 0.5), rgb(130, 245, 255, 0)])
        .draw(fromCenter: CGPoint(x: 720, y: 720), radius: 0, toCenter: CGPoint(x: 720, y: 720), radius: 440, options: [])
    let panes: [(CGRect, CGFloat)] = [
        (CGRect(x: 190, y: 360, width: 370, height: 450), 0.10),
        (CGRect(x: 300, y: 290, width: 370, height: 450), 0.17),
        (CGRect(x: 430, y: 210, width: 380, height: 460), 0.28),
    ]
    for (i, (r, a)) in panes.enumerated() {
        let p = rounded(r, 46)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -16), blur: 36, color: NSColor.black.withAlphaComponent(0.22).cgColor)
        NSColor.white.withAlphaComponent(a).setFill()
        p.fill()
        ctx.restoreGState()
        ctx.saveGState()
        p.addClip()
        grad([NSColor.white.withAlphaComponent(0.28), NSColor.white.withAlphaComponent(0)]).draw(in: r, angle: -55)
        ctx.restoreGState()
        p.lineWidth = 4
        NSColor.white.withAlphaComponent(0.6).setStroke()
        p.stroke()
        if i == 2 {
            NSColor.white.withAlphaComponent(0.85).setFill()
            rounded(CGRect(x: r.minX + 36, y: r.maxY - 74, width: r.width - 72, height: 26), 13).fill()
            for k in 0..<5 {
                let y = r.maxY - 140 - CGFloat(k) * 58
                if k == 1 {
                    rgb(120, 240, 255, 0.9).setFill()
                    rounded(CGRect(x: r.minX + 24, y: y - 12, width: r.width - 48, height: 46), 16).fill()
                }
                NSColor.white.withAlphaComponent(0.9).setFill()
                NSBezierPath(ovalIn: CGRect(x: r.minX + 40, y: y, width: 22, height: 22)).fill()
                rounded(CGRect(x: r.minX + 78, y: y + 2, width: r.width - 140 - CGFloat(k % 3) * 40, height: 18), 9).fill()
            }
        }
    }
}

// 2 — Anaglyph P: a bold lettermark split into cyan/magenta depth channels.
let anaglyph = render { ctx in
    grad([rgb(14, 14, 20), rgb(36, 32, 58)]).draw(in: tile, angle: 90)
    grad([rgb(120, 90, 255, 0.35), rgb(120, 90, 255, 0)])
        .draw(fromCenter: CGPoint(x: 512, y: 500), radius: 0, toCenter: CGPoint(x: 512, y: 500), radius: 460, options: [])
    // scanlines
    NSColor.white.withAlphaComponent(0.035).setFill()
    var y: CGFloat = 110
    while y < 924 { NSBezierPath(rect: CGRect(x: 100, y: y, width: 824, height: 4)).fill(); y += 14 }

    let base = NSFont.systemFont(ofSize: 720, weight: .black)
    let font = NSFont(descriptor: base.fontDescriptor.withDesign(.rounded) ?? base.fontDescriptor, size: 720) ?? base
    func drawP(_ color: NSColor, dx: CGFloat, dy: CGFloat) {
        let s = NSAttributedString(string: "P", attributes: [.font: font, .foregroundColor: color])
        let size = s.size()
        s.draw(at: CGPoint(x: 512 - size.width / 2 + 18 + dx, y: 512 - size.height / 2 + 6 + dy))
    }
    ctx.setBlendMode(.screen)
    drawP(rgb(0, 230, 255), dx: -34, dy: 6)
    drawP(rgb(255, 40, 160), dx: 34, dy: -6)
    ctx.setBlendMode(.normal)
    drawP(NSColor.white, dx: 0, dy: 0)
}

// 3 — Horizon Folder: a folder holding a layered parallax landscape at sunset.
let horizon = render { ctx in
    grad([rgb(252, 248, 242), rgb(230, 224, 246)]).draw(in: tile, angle: 90)
    let folder = NSBezierPath()
    folder.append(rounded(CGRect(x: 170, y: 640, width: 300, height: 140), 50))
    folder.append(rounded(CGRect(x: 170, y: 200, width: 684, height: 540), 70))
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 30, color: rgb(60, 30, 110, 0.35).cgColor)
    rgb(110, 60, 170).setFill()
    folder.fill()
    ctx.restoreGState()

    ctx.saveGState()
    folder.addClip()
    grad([rgb(255, 176, 92), rgb(250, 96, 128), rgb(118, 62, 176)]).draw(in: CGRect(x: 170, y: 200, width: 684, height: 580), angle: 90)
    // sun
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: 60, color: rgb(255, 220, 150).cgColor)
    rgb(255, 236, 178).setFill()
    NSBezierPath(ovalIn: CGRect(x: 420, y: 420, width: 200, height: 200)).fill()
    ctx.restoreGState()
    let layers: [(CGFloat, CGFloat, CGFloat, NSColor)] = [
        (520, 46, 0.4, rgb(196, 86, 160)),
        (450, 54, 1.7, rgb(146, 58, 150)),
        (370, 60, 3.1, rgb(92, 36, 128)),
        (280, 50, 4.6, rgb(46, 20, 82)),
    ]
    for (baseY, amp, phase, color) in layers {
        let p = NSBezierPath()
        p.move(to: CGPoint(x: 160, y: 180))
        var x: CGFloat = 160
        while x <= 870 {
            let yy = baseY + amp * sin(x / 95 + phase) + amp * 0.5 * sin(x / 41 + phase * 2)
            p.line(to: CGPoint(x: x, y: yy))
            x += 6
        }
        p.line(to: CGPoint(x: 870, y: 180))
        p.close()
        color.setFill()
        p.fill()
    }
    ctx.restoreGState()
}

// 4 — Eclipse: two overlapping viewpoints (warm and cool) ringed by an orbit.
let eclipse = render { ctx in
    grad([rgb(8, 6, 26), rgb(42, 20, 84)]).draw(in: tile, angle: 90)
    var seed: UInt64 = 7
    func rnd() -> CGFloat { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return CGFloat(seed >> 33) / CGFloat(UInt32.max >> 1) }
    for _ in 0..<70 {
        let r = 1.5 + rnd() * 4
        NSColor.white.withAlphaComponent(0.25 + rnd() * 0.6).setFill()
        NSBezierPath(ovalIn: CGRect(x: 110 + rnd() * 800, y: 110 + rnd() * 800, width: r, height: r)).fill()
    }
    func disc(_ c: CGPoint, _ colors: [NSColor], angle: CGFloat) {
        let r: CGFloat = 230
        let rect = CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)
        ctx.saveGState()
        NSBezierPath(ovalIn: rect).addClip()
        grad(colors).draw(in: rect, angle: angle)
        ctx.restoreGState()
    }
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: 80, color: rgb(255, 120, 90, 0.7).cgColor)
    disc(CGPoint(x: 418, y: 512), [rgb(255, 196, 70), rgb(255, 82, 96)], angle: -60)
    ctx.restoreGState()
    ctx.setBlendMode(.screen)
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: 80, color: rgb(60, 180, 255, 0.7).cgColor)
    disc(CGPoint(x: 606, y: 512), [rgb(70, 236, 255), rgb(76, 84, 255)], angle: -120)
    ctx.restoreGState()
    ctx.setBlendMode(.normal)
    ctx.saveGState()
    ctx.translateBy(x: 512, y: 512)
    ctx.rotate(by: -0.38)
    let ring = NSBezierPath(ovalIn: CGRect(x: -390, y: -110, width: 780, height: 220))
    ring.lineWidth = 9
    NSColor.white.withAlphaComponent(0.75).setStroke()
    ring.stroke()
    NSColor.white.setFill()
    NSBezierPath(ovalIn: CGRect(x: 360, y: -30, width: 40, height: 40)).fill()
    ctx.restoreGState()
}

// 5 — Exchange: warm and cool panes with chunky arrows trading between them.
let exchange = render { ctx in
    grad([rgb(255, 96, 92), rgb(255, 178, 74)]).draw(in: CGRect(x: 100, y: 100, width: 412, height: 824), angle: 90)
    grad([rgb(32, 112, 230), rgb(36, 212, 176)]).draw(in: CGRect(x: 512, y: 100, width: 412, height: 824), angle: 90)
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: 30, color: NSColor.white.cgColor)
    NSColor.white.withAlphaComponent(0.95).setFill()
    NSBezierPath(rect: CGRect(x: 505, y: 100, width: 14, height: 824)).fill()
    ctx.restoreGState()
    func arrow(from x1: CGFloat, to x2: CGFloat, y: CGFloat) -> NSBezierPath {
        let t: CGFloat = 76, head: CGFloat = 150, headW: CGFloat = 200
        let dir: CGFloat = x2 > x1 ? 1 : -1
        let hb = x2 - dir * head
        let p = NSBezierPath()
        p.move(to: CGPoint(x: x1, y: y - t / 2))
        p.line(to: CGPoint(x: hb, y: y - t / 2))
        p.line(to: CGPoint(x: hb, y: y - headW / 2))
        p.line(to: CGPoint(x: x2, y: y))
        p.line(to: CGPoint(x: hb, y: y + headW / 2))
        p.line(to: CGPoint(x: hb, y: y + t / 2))
        p.line(to: CGPoint(x: x1, y: y + t / 2))
        p.close()
        p.lineJoinStyle = .round
        p.lineWidth = 22
        return p
    }
    for a in [arrow(from: 250, to: 780, y: 620), arrow(from: 774, to: 244, y: 404)] {
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: NSColor.black.withAlphaComponent(0.28).cgColor)
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        NSColor.white.setFill()
        NSColor.white.setStroke()
        a.fill()
        a.stroke()
        ctx.endTransparencyLayer()
        ctx.restoreGState()
    }
}

// MARK: - Output

let outDir = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "."
try? FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)
let concepts: [(String, String, NSImage)] = [
    ("1-glass-panes", "1 · Glass Panes", glass),
    ("2-anaglyph-p", "2 · Anaglyph P", anaglyph),
    ("3-horizon-folder", "3 · Horizon Folder", horizon),
    ("4-eclipse", "4 · Eclipse", eclipse),
    ("5-exchange", "5 · Exchange", exchange),
]
for (file, _, img) in concepts { save(img, "\(outDir)/icon-\(file).png") }

// Comparison sheet: light and dark rows, as the icons would sit in the Dock.
let cell: CGFloat = 440, iconSize: CGFloat = 360
let sheet = NSImage(size: NSSize(width: cell * 5 + 80, height: 1040))
sheet.lockFocus()
rgb(244, 244, 248).setFill()
NSBezierPath(rect: CGRect(x: 0, y: 520, width: sheet.size.width, height: 520)).fill()
rgb(28, 28, 32).setFill()
NSBezierPath(rect: CGRect(x: 0, y: 0, width: sheet.size.width, height: 520)).fill()
let para = NSMutableParagraphStyle(); para.alignment = .center
for (i, (_, label, img)) in concepts.enumerated() {
    let x = 40 + CGFloat(i) * cell + (cell - iconSize) / 2
    img.draw(in: CGRect(x: x, y: 610, width: iconSize, height: iconSize))
    img.draw(in: CGRect(x: x, y: 90, width: iconSize, height: iconSize))
    for (yy, color) in [(CGFloat(548), rgb(40, 40, 48)), (CGFloat(28), rgb(230, 230, 236))] {
        NSAttributedString(string: label, attributes: [
            .font: NSFont.systemFont(ofSize: 30, weight: .semibold),
            .foregroundColor: color, .paragraphStyle: para,
        ]).draw(in: CGRect(x: 40 + CGFloat(i) * cell, y: yy, width: cell, height: 44))
    }
}
sheet.unlockFocus()
save(sheet, "\(outDir)/icon-concepts-sheet.png")
print("Wrote \(concepts.count) icons and sheet to \(outDir)")
