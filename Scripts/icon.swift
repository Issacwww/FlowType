// Draw the app's glyph directly at each native icon size.
import AppKit

let folder = URL(fileURLWithPath: ".build/FlowType.iconset", isDirectory: true)
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let n = base * scale
        let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: n, pixelsHigh: n, bitsPerSample: 8,
                                     samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                     bytesPerRow: 0, bitsPerPixel: 0)!
        let context = NSGraphicsContext(bitmapImageRep: image)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        context.cgContext.scaleBy(x: CGFloat(n) / 1024, y: CGFloat(n) / 1024)
        let tile = NSBezierPath(roundedRect: NSRect(x: 96, y: 96, width: 832, height: 832), xRadius: 188, yRadius: 188)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowBlurRadius = CGFloat(n) * 0.023
        shadow.shadowOffset = NSSize(width: 0, height: -CGFloat(n) * 0.015)
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
        shadow.set()
        NSColor.black.setFill()
        tile.fill()
        NSGraphicsContext.restoreGraphicsState()
        NSGradient(starting: NSColor(srgbRed: 0.22, green: 0.24, blue: 0.28, alpha: 1),
                   ending: NSColor(srgbRed: 0.035, green: 0.04, blue: 0.06, alpha: 1))!.draw(in: tile, angle: -90)
        NSColor.white.withAlphaComponent(0.22).setStroke()
        tile.lineWidth = 5
        tile.stroke()
        NSColor.white.setFill()
        for (index, length) in [144, 322, 544, 248, 410, 182].enumerated() {
            let frame = CGRect(x: 217 + index * 104, y: 512 - length/2, width: 70, height: length)
            NSBezierPath(roundedRect: frame, xRadius: 35, yRadius: 35).fill()
        }
        NSGraphicsContext.restoreGraphicsState()
        let name = "icon_\(base)x\(base)" + (scale == 2 ? "@2x" : "") + ".png"
        try image.representation(using: .png, properties: [:])!.write(to: folder.appendingPathComponent(name))
    }
}
