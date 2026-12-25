import AppKit

/// A British nonic pint glass: tall, tapered, with the bulge near the rim.
/// Drawn in an 18 × 18 space, y up, so one shape serves every size.
enum Glass {
    static let size = NSSize(width: 18, height: 18)
    private static let floor: CGFloat = 1.3
    private static let rim: CGFloat = 15.6

    /// The outline, moved inwards by `inset`.
    static func body(inset: CGFloat = 0, closed: Bool = false) -> NSBezierPath {
        let c: CGFloat = 9, bottom = floor + inset, r: CGFloat = 1.1
        // right-hand profile from rim to foot: end point and its two controls
        let lip = NSPoint(x: 4.95 - inset, y: rim)
        let profile: [(NSPoint, NSPoint, NSPoint)] = [
            (NSPoint(x: 4.75 - inset, y: 15.0), NSPoint(x: 4.6 - inset, y: 14.5), NSPoint(x: 4.65 - inset, y: 14.0)),
            (NSPoint(x: 4.7 - inset, y: 13.5), NSPoint(x: 5.35 - inset, y: 13.3), NSPoint(x: 5.35 - inset, y: 12.5)),
            (NSPoint(x: 5.35 - inset, y: 11.6), NSPoint(x: 4.5 - inset, y: 11.4), NSPoint(x: 4.35 - inset, y: 10.4)),
            (NSPoint(x: 4.1 - inset, y: 8), NSPoint(x: 3.6 - inset, y: 5), NSPoint(x: 3.3 - inset, y: bottom + r)),
            (NSPoint(x: 3.2 - inset, y: bottom + 0.35), NSPoint(x: 2.9 - inset, y: bottom), NSPoint(x: 3.3 - inset - r, y: bottom)),
        ]
        func at(_ q: NSPoint, _ side: CGFloat) -> NSPoint { NSPoint(x: c + side * q.x, y: q.y) }
        let p = NSBezierPath()
        p.move(to: at(lip, -1))
        for (a, b, end) in profile { p.curve(to: at(end, -1), controlPoint1: at(a, -1), controlPoint2: at(b, -1)) }
        p.line(to: at(profile[4].2, 1))
        for n in profile.indices.reversed() {
            let start = n == 0 ? lip : profile[n - 1].2
            p.curve(to: at(start, 1), controlPoint1: at(profile[n].1, 1), controlPoint2: at(profile[n].0, 1))
        }
        if closed { p.close() }
        return p
    }

    /// Foam sitting on the beer at height `y`, with a gently lumpy top.
    static func foam(at y: CGFloat, depth: CGFloat, width w: CGFloat) -> NSBezierPath {
        let c: CGFloat = 9, p = NSBezierPath()
        p.move(to: NSPoint(x: c - w, y: y))
        p.line(to: NSPoint(x: c - w, y: y + depth * 0.45))
        let step = w * 2 / 3
        for n in 0..<3 {
            let x = c - w + CGFloat(n) * step
            let lift = depth * (n == 1 ? 1.45 : 1.2)
            p.curve(to: NSPoint(x: x + step, y: y + depth * 0.45),
                    controlPoint1: NSPoint(x: x + step * 0.1, y: y + lift), controlPoint2: NSPoint(x: x + step * 0.9, y: y + lift))
        }
        p.line(to: NSPoint(x: c + w, y: y))
        p.close()
        return p
    }

    /// Height of the beer's surface for a fill level from 0 to 1.
    static func surface(_ level: CGFloat) -> CGFloat { floor + 1 + (rim - floor - 1.6) * level }

    /// Menu bar image. A template, so macOS colours it for light, dark and
    /// highlighted states.
    static func menuBarImage(level: CGFloat) -> NSImage {
        let image = NSImage(size: size, flipped: false) { _ in
            NSColor.black.setStroke()
            NSColor.black.setFill()
            if level > 0.02 {
                NSGraphicsContext.saveGraphicsState()
                body(inset: 1.45, closed: true).addClip()
                NSBezierPath(rect: NSRect(x: 0, y: 0, width: 18, height: surface(level))).fill()
                NSGraphicsContext.restoreGraphicsState()
            }
            let glass = body()
            glass.lineWidth = 1.3
            glass.lineCapStyle = .round
            glass.lineJoinStyle = .round
            glass.stroke()
            if level > 0.95 {
                foam(at: rim - 0.1, depth: 1.75, width: 5.1).fill()
            } else if level > 0.02 {
                NSGraphicsContext.saveGraphicsState()
                body(inset: 1.45, closed: true).addClip()
                foam(at: surface(level) + 0.75, depth: 1.0, width: 4.2).fill()
                NSGraphicsContext.restoreGraphicsState()
            }
            return true
        }
        image.isTemplate = true
        return image
    }

    /// Full-colour app icon.
    static func drawAppIcon(side s: CGFloat) {
        let tile = NSRect(x: s * 0.098, y: s * 0.098, width: s * 0.804, height: s * 0.804)
        let plate = NSBezierPath(roundedRect: tile, xRadius: s * 0.18, yRadius: s * 0.18)
        NSGradient(starting: NSColor(srgbRed: 0.12, green: 0.36, blue: 0.29, alpha: 1),
                   ending: NSColor(srgbRed: 0.04, green: 0.17, blue: 0.15, alpha: 1))!.draw(in: plate, angle: -90)

        NSGraphicsContext.saveGraphicsState()
        let t = NSAffineTransform()
        let k = s * 0.0375
        t.translateX(by: s / 2 - 9 * k, yBy: s / 2 - 8.75 * k)
        t.scale(by: k)
        t.concat()

        let inner = body(inset: 0.55, closed: true)
        NSColor(white: 1, alpha: 0.14).setFill()
        body(closed: true).fill()
        NSGraphicsContext.saveGraphicsState()
        inner.addClip()
        let beer = NSRect(x: 0, y: 0, width: 18, height: 14.1)
        NSGradient(colorsAndLocations: (NSColor(srgbRed: 0.72, green: 0.33, blue: 0.05, alpha: 1), 0),
                   (NSColor(srgbRed: 0.93, green: 0.56, blue: 0.10, alpha: 1), 0.55),
                   (NSColor(srgbRed: 1.0, green: 0.74, blue: 0.24, alpha: 1), 1))!.draw(in: beer, angle: 90)
        NSColor(srgbRed: 1, green: 0.95, blue: 0.83, alpha: 1).setFill()
        NSBezierPath(rect: NSRect(x: 0, y: 13.5, width: 18, height: 4)).fill()
        // bubbles
        NSColor(white: 1, alpha: 0.45).setFill()
        for (x, y, d) in [(8.0, 4.2, 0.55), (10.3, 6.4, 0.45), (7.3, 8.3, 0.4), (9.4, 10.2, 0.55), (10.9, 11.6, 0.35), (8.6, 12.2, 0.35)] {
            NSBezierPath(ovalIn: NSRect(x: x, y: y, width: d, height: d)).fill()
        }
        // light catching the left side
        NSColor(white: 1, alpha: 0.28).setFill()
        let shine = NSBezierPath()
        shine.move(to: NSPoint(x: 6.45, y: 3.2)); shine.line(to: NSPoint(x: 7.15, y: 3.2))
        shine.line(to: NSPoint(x: 6.35, y: 10.4)); shine.line(to: NSPoint(x: 5.5, y: 10.4)); shine.close()
        shine.fill()
        NSGraphicsContext.restoreGraphicsState()

        NSColor(srgbRed: 1, green: 0.96, blue: 0.86, alpha: 1).setFill()
        foam(at: rim - 0.6, depth: 1.9, width: 4.95).fill()
        NSColor(white: 1, alpha: 0.85).setStroke()
        let glass = body()
        glass.lineWidth = 0.55
        glass.lineCapStyle = .round
        glass.lineJoinStyle = .round
        glass.stroke()
        NSGraphicsContext.restoreGraphicsState()
    }
}
