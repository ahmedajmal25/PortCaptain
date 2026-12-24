import SwiftUI

/// An anchor whose top is a plug. The app icon is drawn from the same shape: `make icon`
struct Logo: Shape {
    static let top = (red: 0.247, green: 0.608, blue: 1.0), bottom = (red: 0.169, green: 0.247, blue: 0.769)

    /// Stands for this logo where the name of a system symbol is expected, see `Symbol`.
    static let name = "logo"

    /// On a canvas of 1024 x 1024 with y pointing up.
    static let path: CGPath = {
        func pill(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGPath {
            CGPath(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerWidth: w / 2, cornerHeight: w / 2, transform: nil)
        }
        func stroke(_ p: CGPath, _ w: CGFloat) -> CGPath { p.copy(strokingWithWidth: w, lineCap: .round, lineJoin: .round, miterLimit: 1) }

        let plug = CGMutablePath()
        plug.addLines(between: [CGPoint(x: 372, y: 728), CGPoint(x: 652, y: 728), CGPoint(x: 652, y: 640)])
        plug.addArc(center: CGPoint(x: 512, y: 640), radius: 140, startAngle: 0, endAngle: .pi, clockwise: true)
        plug.closeSubpath()
        let shank = CGMutablePath()
        shank.addLines(between: [CGPoint(x: 512, y: 560), CGPoint(x: 512, y: 250)])
        let arms = CGMutablePath()
        arms.addArc(center: CGPoint(x: 512, y: 462), radius: 226, startAngle: .pi * 1.06, endAngle: .pi * 1.94, clockwise: false)

        var all: CGPath = pill(420, 700, 46, 130).union(pill(558, 700, 46, 130))
        for part in [plug, stroke(plug, 24), stroke(shank, 60), stroke(arms, 60)] { all = all.union(part) }
        for side in [CGFloat(-1), 1] {
            let x = 512 + side * 222, tip = CGMutablePath()
            tip.addLines(between: [CGPoint(x: x - side * 84, y: 408), CGPoint(x: x + side * 60, y: 408), CGPoint(x: x + side * 12, y: 512)])
            tip.closeSubpath()
            all = all.union(tip).union(stroke(tip, 26))
        }
        return all
    }()

    /// One color only: macOS tints it for light and dark menu bars.
    static let menuBar: NSImage = {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { rect in
            guard let g = NSGraphicsContext.current?.cgContext else { return false }
            g.addPath(Logo().path(in: rect.insetBy(dx: 0.75, dy: 0.75)).cgPath)
            g.setFillColor(.black); g.fillPath()
            return true
        }
        image.isTemplate = true
        return image
    }()

    func path(in rect: CGRect) -> Path {
        let box = Self.path.boundingBoxOfPath, k = min(rect.width / box.width, rect.height / box.height)
        return Path(Self.path).applying(CGAffineTransform(translationX: rect.midX, y: rect.midY).scaledBy(x: k, y: -k).translatedBy(x: -box.midX, y: -box.midY))
    }
}

/// A system symbol, or the logo at the same size.
struct Symbol: View {
    let name: String
    @ScaledMetric private var logoSize: CGFloat
    init(_ name: String, logoSize: CGFloat, relativeTo style: Font.TextStyle) { self.name = name; _logoSize = ScaledMetric(wrappedValue: logoSize, relativeTo: style) }
    var body: some View {
        if name == Logo.name { Logo().frame(width: logoSize, height: logoSize) } else { Image(systemName: name) }
    }
}
