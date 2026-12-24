import AppKit

/// Draws the app icon in every size for `iconutil`: `make icon`
@main enum Icon {
    static let space = CGColorSpace(name: CGColorSpace.sRGB)!
    static func color(_ c: (red: Double, green: Double, blue: Double), _ alpha: CGFloat = 1) -> CGColor {
        CGColor(colorSpace: space, components: [c.red, c.green, c.blue, alpha])!
    }

    static func main() throws {
        for size in [16, 32, 128, 256, 512] {
            try draw(size).write(to: URL(fileURLWithPath: "\(CommandLine.arguments[1])/icon_\(size)x\(size).png"))
            try draw(size * 2).write(to: URL(fileURLWithPath: "\(CommandLine.arguments[1])/icon_\(size)x\(size)@2x.png"))
        }
    }

    static func draw(_ size: Int) -> Data {
        let g = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let k = CGFloat(size) / 1024
        g.scaleBy(x: k, y: k)
        // Apple's grid: a tile 824 wide in the middle of 1024.
        let tile = CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824), cornerWidth: 186, cornerHeight: 186, transform: nil)
        fill(g, tile, Logo.top, Logo.bottom, from: CGPoint(x: 300, y: 924), to: CGPoint(x: 724, y: 100), shadow: 10 * k)
        g.saveGState()
        g.addPath(tile); g.clip(); g.addPath(tile)
        g.setStrokeColor(color((1, 1, 1), 0.22)); g.setLineWidth(6); g.strokePath()
        g.restoreGState()
        fill(g, Logo.path, (1, 1, 1), (0.875, 0.902, 1), from: CGPoint(x: 512, y: 800), to: CGPoint(x: 512, y: 220), shadow: 8 * k)
        return NSBitmapImageRep(cgImage: g.makeImage()!).representation(using: .png, properties: [:])!
    }

    /// `shadow` is in pixels, because shadows ignore the scale of the context.
    static func fill(_ g: CGContext, _ path: CGPath, _ a: (red: Double, green: Double, blue: Double), _ b: (red: Double, green: Double, blue: Double),
                     from: CGPoint, to: CGPoint, shadow: CGFloat) {
        g.saveGState()
        g.setShadow(offset: CGSize(width: 0, height: -shadow), blur: shadow * 2.5, color: color((0.02, 0.04, 0.2), 0.34))
        g.addPath(path); g.setFillColor(color(b)); g.fillPath()
        g.restoreGState()
        g.saveGState()
        g.addPath(path); g.clip()
        g.drawLinearGradient(CGGradient(colorsSpace: space, colors: [color(a), color(b)] as CFArray, locations: [0, 1])!, start: from, end: to,
                             options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        g.restoreGState()
    }
}
