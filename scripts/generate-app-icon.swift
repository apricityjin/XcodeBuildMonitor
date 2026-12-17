// Editable vector artwork for the macOS AppIcon. Run from the repository root.
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let space = CGColorSpace(name: CGColorSpace.sRGB)!

func rgb(_ hex: UInt32) -> CGColor {
    func channel(_ shift: UInt32) -> CGFloat { CGFloat((hex >> shift) & 255) / 255 }
    return CGColor(srgbRed: channel(16), green: channel(8), blue: channel(0), alpha: 1)
}

func rounded(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ radius: CGFloat) -> CGPath {
    CGPath(roundedRect: CGRect(x: x, y: y, width: w, height: h),
           cornerWidth: radius, cornerHeight: radius, transform: nil)
}

func paint(_ path: CGPath, in context: CGContext, colors: [UInt32], from start: CGPoint, to end: CGPoint) {
    context.saveGState()
    context.addPath(path)
    context.clip()
    let gradient = CGGradient(colorsSpace: space, colors: colors.map(rgb) as CFArray, locations: nil)!
    context.drawLinearGradient(gradient, start: start, end: end, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    context.restoreGState()
}

func makeIcon(pixels: Int) -> CGImage {
    let canvas = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                           space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let scale = CGFloat(pixels) / 1024
    canvas.translateBy(x: 0, y: CGFloat(pixels))
    canvas.scaleBy(x: scale, y: -scale)

    // The legacy macOS bitmap uses a rounded tile inset; it has no baked shadow.
    paint(rounded(88, 88, 848, 848, 184), in: canvas, colors: [0x384694, 0x243367, 0x111B3C],
          from: CGPoint(x: 148, y: 106), to: CGPoint(x: 902, y: 955))

    canvas.saveGState()
    canvas.translateBy(x: 548, y: 390)
    canvas.rotate(by: .pi * 0.19)
    let grip = CGMutablePath()
    grip.move(to: CGPoint(x: -43, y: 17))
    grip.addLine(to: CGPoint(x: 43, y: 17))
    grip.addLine(to: CGPoint(x: 52, y: 313))
    grip.addQuadCurve(to: CGPoint(x: 24, y: 346), control: CGPoint(x: 53, y: 346))
    grip.addLine(to: CGPoint(x: -24, y: 346))
    grip.addQuadCurve(to: CGPoint(x: -52, y: 313), control: CGPoint(x: -53, y: 346))
    grip.closeSubpath()
    paint(grip, in: canvas, colors: [0xE4F0FF, 0xAAC0EF], from: CGPoint(x: -50, y: 116), to: CGPoint(x: 55, y: 282))

    let head = CGMutablePath()
    head.move(to: CGPoint(x: -160, y: -80))
    head.addLine(to: CGPoint(x: -104, y: -80))
    head.addLine(to: CGPoint(x: -83, y: -62))
    head.addLine(to: CGPoint(x: 86, y: -62))
    head.addQuadCurve(to: CGPoint(x: 170, y: -39), control: CGPoint(x: 132, y: -62))
    head.addQuadCurve(to: CGPoint(x: 181, y: -20), control: CGPoint(x: 181, y: -32))
    head.addLine(to: CGPoint(x: 181, y: 20))
    head.addQuadCurve(to: CGPoint(x: 170, y: 39), control: CGPoint(x: 181, y: 32))
    head.addQuadCurve(to: CGPoint(x: 86, y: 62), control: CGPoint(x: 132, y: 62))
    head.addLine(to: CGPoint(x: -83, y: 62))
    head.addLine(to: CGPoint(x: -104, y: 80))
    head.addLine(to: CGPoint(x: -160, y: 80))
    head.addQuadCurve(to: CGPoint(x: -180, y: 60), control: CGPoint(x: -180, y: 80))
    head.addLine(to: CGPoint(x: -180, y: -60))
    head.addQuadCurve(to: CGPoint(x: -160, y: -80), control: CGPoint(x: -180, y: -80))
    head.closeSubpath()
    paint(head, in: canvas, colors: [0xFFFFFF, 0xCFDDFA], from: CGPoint(x: -55, y: -70), to: CGPoint(x: 60, y: 70))
    canvas.restoreGState()

    // Thicker at small sizes so the green-blue fill does not disappear.
    let thickness: CGFloat = pixels <= 32 ? 55 : 46
    let trackTop = 769 - thickness / 2
    canvas.setFillColor(rgb(0x506293))
    canvas.addPath(rounded(284, trackTop, 456, thickness, thickness / 2))
    canvas.fillPath()
    paint(rounded(284, trackTop, 298, thickness, thickness / 2), in: canvas, colors: [0x71F5E3, 0x3FC6F9],
          from: CGPoint(x: 284, y: 769), to: CGPoint(x: 582, y: 769))
    return canvas.makeImage()!
}

let catalog = URL(fileURLWithPath: "Sources/Assets.xcassets", isDirectory: true)
let iconSet = catalog.appendingPathComponent("AppIcon.appiconset", isDirectory: true)
try FileManager.default.createDirectory(at: iconSet, withIntermediateDirectories: true)
let points = [16, 32, 128, 256, 512]
let scales = [1, 2]
func filename(_ pixels: Int) -> String { "icon-\(pixels).png" }
for pixels in Set(points.flatMap { point in scales.map { point * $0 } }).sorted() {
    let output = iconSet.appendingPathComponent(filename(pixels))
    let png = CGImageDestinationCreateWithURL(output as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(png, makeIcon(pixels: pixels), nil)
    precondition(CGImageDestinationFinalize(png), "Could not write \(output.path)")
}

func writeCatalog(_ url: URL, images: [[String: String]]? = nil) throws {
    var catalog: [String: Any] = ["info": ["author": "xcode", "version": 1]]
    catalog["images"] = images
    let data = try JSONSerialization.data(withJSONObject: catalog, options: [.prettyPrinted, .sortedKeys])
    try (data + Data("\n".utf8)).write(to: url)
}

try writeCatalog(catalog.appendingPathComponent("Contents.json"))
try writeCatalog(iconSet.appendingPathComponent("Contents.json"), images: points.flatMap { point in
    scales.map { scale in
        ["filename": filename(point * scale), "idiom": "mac", "scale": "\(scale)x", "size": "\(point)x\(point)"]
    }
})
