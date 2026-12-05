import AppKit

// Draws the Parallax app icon: a deep-indigo squircle with two "panes" and a guiding star.
let size: CGFloat = 1024
let img = NSImage(size: NSSize(width: size, height: size))
img.lockFocus()
let ctx = NSGraphicsContext.current!.cgContext

let inset: CGFloat = 100
let rect = CGRect(x: inset, y: inset, width: size - inset * 2, height: size - inset * 2)
let squircle = NSBezierPath(roundedRect: rect, xRadius: 185, yRadius: 185)

// Shadow
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 30, color: NSColor.black.withAlphaComponent(0.35).cgColor)
NSColor.black.setFill()
squircle.fill()
ctx.restoreGState()

// Background gradient
squircle.addClip()
NSGradient(colors: [
    NSColor(calibratedRed: 0.10, green: 0.11, blue: 0.32, alpha: 1),
    NSColor(calibratedRed: 0.22, green: 0.19, blue: 0.62, alpha: 1),
    NSColor(calibratedRed: 0.38, green: 0.36, blue: 0.95, alpha: 1),
])!.draw(in: rect, angle: 65)

// Two panes
func pane(_ r: CGRect, alpha: CGFloat) {
    let p = NSBezierPath(roundedRect: r, xRadius: 42, yRadius: 42)
    NSColor.white.withAlphaComponent(alpha).setFill()
    p.fill()
    NSColor.white.withAlphaComponent(0.35).setStroke()
    p.lineWidth = 4
    p.stroke()
    // file rows
    for i in 0..<5 {
        let y = r.maxY - 120 - CGFloat(i) * 62
        let row = NSBezierPath(roundedRect: CGRect(x: r.minX + 38, y: y, width: r.width - 76 - CGFloat(i % 3) * 30, height: 22), xRadius: 11, yRadius: 11)
        NSColor.white.withAlphaComponent(0.55).setFill()
        row.fill()
    }
}
pane(CGRect(x: 190, y: 220, width: 300, height: 520), alpha: 0.16)
pane(CGRect(x: 534, y: 220, width: 300, height: 520), alpha: 0.24)

// Header bar
let bar = NSBezierPath(roundedRect: CGRect(x: 190, y: 770, width: 644, height: 40), xRadius: 20, yRadius: 20)
NSColor.white.withAlphaComponent(0.3).setFill()
bar.fill()

// Guiding star (four-point)
func star(center c: CGPoint, r: CGFloat) -> NSBezierPath {
    let p = NSBezierPath()
    let inner = r * 0.22
    for i in 0..<8 {
        let a = CGFloat(i) * .pi / 4 + .pi / 2
        let rad = i % 2 == 0 ? r : inner
        let pt = CGPoint(x: c.x + cos(a) * rad, y: c.y + sin(a) * rad)
        if i == 0 { p.move(to: pt) } else { p.line(to: pt) }
    }
    p.close()
    return p
}
ctx.saveGState()
ctx.setShadow(offset: .zero, blur: 50, color: NSColor(calibratedRed: 1, green: 0.85, blue: 0.4, alpha: 1).cgColor)
NSColor(calibratedRed: 1, green: 0.88, blue: 0.5, alpha: 1).setFill()
star(center: CGPoint(x: 512, y: 470), r: 190).fill()
ctx.restoreGState()
NSColor.white.setFill()
star(center: CGPoint(x: 512, y: 470), r: 120).fill()

img.unlockFocus()

let out = CommandLine.arguments[1]
let rep = NSBitmapImageRep(data: img.tiffRepresentation!)!
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
