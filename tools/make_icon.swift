// Vykreslí ikonu aplikace (1024×1024 PNG). Použití: swift make_icon.swift výstup.png
import AppKit

let size: CGFloat = 1024
let img = NSImage(size: NSSize(width: size, height: size), flipped: false) { _ in
    let ctx = NSGraphicsContext.current!.cgContext

    // Podklad: zaoblený čtverec (mřížka macOS: 824 px s okrajem 100 px)
    let bg = CGRect(x: 100, y: 100, width: 824, height: 824)
    let bgPath = CGPath(roundedRect: bg, cornerWidth: 185, cornerHeight: 185, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: NSColor.black.withAlphaComponent(0.45).cgColor)
    ctx.addPath(bgPath); ctx.setFillColor(NSColor.black.cgColor); ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(bgPath); ctx.clip()
    let grad = CGGradient(colorsSpace: nil, colors: [
        NSColor(red: 0.13, green: 0.14, blue: 0.20, alpha: 1).cgColor,
        NSColor(red: 0.04, green: 0.05, blue: 0.08, alpha: 1).cgColor] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(grad, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])

    // Piny čipu
    let pinColor = NSColor(white: 0.55, alpha: 1).cgColor
    ctx.setFillColor(pinColor)
    for i in 0..<5 {
        let o = 352 + CGFloat(i) * 80
        for r in [CGRect(x: o - 14, y: 228, width: 28, height: 64), CGRect(x: o - 14, y: 732, width: 28, height: 64),
                  CGRect(x: 228, y: o - 14, width: 64, height: 28), CGRect(x: 732, y: o - 14, width: 64, height: 28)] {
            ctx.addPath(CGPath(roundedRect: r, cornerWidth: 10, cornerHeight: 10, transform: nil)); ctx.fillPath()
        }
    }

    // Tělo čipu
    let chip = CGRect(x: 282, y: 282, width: 460, height: 460)
    let chipPath = CGPath(roundedRect: chip, cornerWidth: 70, cornerHeight: 70, transform: nil)
    ctx.addPath(chipPath); ctx.setFillColor(NSColor(red: 0.10, green: 0.11, blue: 0.15, alpha: 1).cgColor); ctx.fillPath()
    ctx.addPath(chipPath); ctx.setStrokeColor(NSColor(white: 1, alpha: 0.18).cgColor); ctx.setLineWidth(6); ctx.strokePath()

    // Svítící jádra 3×3 v barvách aplikace
    let colors: [NSColor] = [
        NSColor(red: 0.99, green: 0.55, blue: 0.25, alpha: 1), NSColor(red: 0.99, green: 0.55, blue: 0.25, alpha: 1), NSColor(red: 0.30, green: 0.78, blue: 0.95, alpha: 1),
        NSColor(red: 0.25, green: 0.90, blue: 0.75, alpha: 1), NSColor(red: 0.62, green: 0.48, blue: 0.98, alpha: 1), NSColor(red: 0.30, green: 0.78, blue: 0.95, alpha: 1),
        NSColor(red: 0.25, green: 0.90, blue: 0.75, alpha: 1), NSColor(red: 0.95, green: 0.35, blue: 0.85, alpha: 1), NSColor(red: 0.95, green: 0.35, blue: 0.85, alpha: 1)]
    let alphas: [CGFloat] = [1, 0.55, 0.8, 0.45, 1, 0.6, 0.85, 0.5, 0.95]
    for r in 0..<3 { for c in 0..<3 {
        let i = r * 3 + c
        let cell = CGRect(x: 332 + CGFloat(c) * 126, y: 332 + CGFloat(r) * 126, width: 108, height: 108)
        let p = CGPath(roundedRect: cell, cornerWidth: 22, cornerHeight: 22, transform: nil)
        ctx.saveGState()
        ctx.setShadow(offset: .zero, blur: 30 * alphas[i], color: colors[i].withAlphaComponent(0.9).cgColor)
        ctx.addPath(p); ctx.setFillColor(colors[i].withAlphaComponent(0.25 + 0.75 * alphas[i]).cgColor); ctx.fillPath()
        ctx.restoreGState()
    }}

    // Pulzní křivka přes čip
    let pulse = CGMutablePath()
    let pts: [(CGFloat, CGFloat)] = [(150, 470), (330, 470), (400, 470), (450, 640), (520, 300), (580, 560), (620, 470), (874, 470)]
    pulse.move(to: CGPoint(x: pts[0].0, y: pts[0].1))
    for p in pts.dropFirst() { pulse.addLine(to: CGPoint(x: p.0, y: p.1)) }
    ctx.saveGState()
    ctx.setLineCap(.round); ctx.setLineJoin(.round)
    ctx.setShadow(offset: .zero, blur: 30, color: NSColor(red: 1, green: 0.85, blue: 0.4, alpha: 1).cgColor)
    ctx.addPath(pulse); ctx.setStrokeColor(NSColor(red: 1, green: 0.88, blue: 0.45, alpha: 1).cgColor); ctx.setLineWidth(26); ctx.strokePath()
    ctx.addPath(pulse); ctx.setStrokeColor(NSColor.white.cgColor); ctx.setLineWidth(9); ctx.strokePath()
    ctx.restoreGState()
    ctx.restoreGState()
    return true
}
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1024, pixelsHigh: 1024, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
rep.size = NSSize(width: 1024, height: 1024)
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
img.draw(in: NSRect(x: 0, y: 0, width: 1024, height: 1024))
NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
