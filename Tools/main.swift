// Writes AppIcon.iconset, and a contact sheet for reviewing the menu bar icon.
import AppKit

func png(_ w: Int, _ h: Int, to path: String, _ draw: () -> Void) {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    draw()
    NSGraphicsContext.restoreGraphicsState()
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
}

let out = CommandLine.arguments[1]
if CommandLine.arguments.count > 2 {
    png(1100, 420, to: out) {
        NSColor(white: 0.93, alpha: 1).setFill(); NSRect(x: 0, y: 0, width: 1100, height: 420).fill()
        for (n, level) in [0, 0.25, 0.5, 0.75, 1].enumerated() {
            let i = Glass.menuBarImage(level: level)
            i.draw(in: NSRect(x: 20 + n * 150, y: 200, width: 144, height: 144))
            i.draw(in: NSRect(x: 70 + n * 150, y: 120, width: 36, height: 36))
            i.draw(in: NSRect(x: 80 + n * 150, y: 70, width: 18, height: 18))
        }
        let t = NSAffineTransform(); t.translateX(by: 770, yBy: 60); t.concat()
        Glass.drawAppIcon(side: 320)
    }
} else {
    try! FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
    for base in [16, 32, 128, 256, 512] {
        for scale in [1, 2] {
            let px = base * scale
            png(px, px, to: "\(out)/icon_\(base)x\(base)\(scale == 2 ? "@2x" : "").png") { Glass.drawAppIcon(side: CGFloat(px)) }
        }
    }
}
