import AppKit
import ImageIO
import UniformTypeIdentifiers

// 从 .icon 的矢量图层导出传统 macOS 图标。在仓库根目录运行 swift Scripts/RenderIcon.swift。
let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
let artwork = root.appending(path: "Icon/AppIcon.icon/Assets", directoryHint: .isDirectory)
let scratch = FileManager.default.temporaryDirectory.appending(path: "AirMenuBar-Icon-\(UUID().uuidString)", directoryHint: .isDirectory)
let output = scratch.appending(path: "AppIcon.iconset", directoryHint: .isDirectory)
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: scratch) }
let srgb = CGColorSpace(name: CGColorSpace.sRGB)!

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    try? FileManager.default.removeItem(at: scratch)
    exit(1)
}

func vector(_ file: URL) -> NSImage {
    guard let image = NSImage(contentsOf: file), image.size == NSSize(width: 1024, height: 1024) else {
        fatalError("Cannot load \(file.path) at 1024 × 1024")
    }
    image.cacheMode = .never
    return image
}

func context(_ size: Int) -> CGContext {
    guard let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                              bytesPerRow: size * 4, space: srgb,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { fatalError() }
    ctx.interpolationQuality = .high
    ctx.setShouldAntialias(true)
    return ctx
}

// 连续圆角。传统 icns 需要将图版、外部透明区和投影一起烘焙。
func tilePath(in rect: CGRect) -> CGPath {
    let p = CGMutablePath()
    let k = rect.width
    p.move(to: CGPoint(x: rect.midX, y: rect.minY))
    for i in 0..<4 {
        let t = CGAffineTransform(translationX: rect.midX, y: rect.midY)
            .rotated(by: .pi * Double(i) / 2)
        func point(_ u: Double, _ v: Double) -> CGPoint {
            CGPoint(x: (u - 0.5) * k, y: (v - 0.5) * k).applying(t)
        }
        p.addLine(to: point(0.61, 0))
        p.addCurve(to: point(0.923, 0.077), control1: point(0.76, 0), control2: point(0.851, 0.005))
        p.addCurve(to: point(1, 0.39), control1: point(0.995, 0.149), control2: point(1, 0.24))
        p.addLine(to: point(1, 0.5))
    }
    p.closeSubpath()
    return p
}

let background = vector(artwork.appending(path: "lagoon.svg"))
let section = vector(artwork.appending(path: "section.svg"))
let compact = vector(root.appending(path: "Icon/Compact.svg"))

func render(_ pixels: Int) -> CGImage {
    let scale = min(8, 2048 / pixels)
    let canvas = pixels * scale
    let ctx = context(canvas)
    let unit = CGFloat(canvas) / 1024
    let small = pixels <= 32
    ctx.scaleBy(x: unit, y: unit)
    let inset: CGFloat = small ? 64 : 100
    let tile = CGRect(x: inset, y: inset, width: 1024 - inset * 2, height: 1024 - inset * 2)
    let outline = tilePath(in: tile)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -11 * unit), blur: 22 * unit,
                  color: CGColor(red: 0.02, green: 0.09, blue: 0.21, alpha: 0.24))
    ctx.addPath(outline)
    ctx.setFillColor(CGColor(red: 0.13, green: 0.38, blue: 0.77, alpha: 1))
    ctx.fillPath()
    ctx.restoreGState()
    ctx.addPath(outline)
    ctx.clip()
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
    background.draw(in: tile, from: .zero, operation: .sourceOver, fraction: 1)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -11 * unit), blur: 15 * unit,
                  color: CGColor(red: 0.005, green: 0.12, blue: 0.25, alpha: 0.4))
    ctx.beginTransparencyLayer(auxiliaryInfo: nil)
    (small ? compact : section).draw(in: tile, from: .zero, operation: .sourceOver, fraction: 1)
    ctx.endTransparencyLayer()
    ctx.restoreGState()
    NSGraphicsContext.restoreGraphicsState()

    // 底板的内沿，顶部较亮，底部仅保留极细轮廓。
    ctx.addPath(outline)
    ctx.setLineWidth(small ? 10 : 5)
    ctx.replacePathWithStrokedPath()
    ctx.clip()
    let rim = CGGradient(colorsSpace: srgb,
                         colors: [CGColor(gray: 1, alpha: 0.54), CGColor(gray: 1, alpha: 0.08),
                                  CGColor(gray: 1, alpha: 0.04), CGColor(gray: 1, alpha: 0.28)] as CFArray,
                         locations: [0, 0.16, 0.84, 1])!
    ctx.drawLinearGradient(rim, start: CGPoint(x: 512, y: tile.maxY), end: CGPoint(x: 512, y: tile.minY), options: [])
    let dest = context(pixels)
    dest.draw(ctx.makeImage()!, in: CGRect(x: 0, y: 0, width: pixels, height: pixels))
    return dest.makeImage()!
}

func write(_ image: CGImage, to url: URL) {
    guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
        fatalError("Cannot open \(url.path)")
    }
    CGImageDestinationAddImage(destination, image, nil)
    precondition(CGImageDestinationFinalize(destination))
}

func packageIcons(from source: URL, to destination: URL) throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
    process.arguments = ["-c", "icns", source.path, "-o", destination.path]
    try process.run()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { throw CocoaError(.fileWriteUnknown) }
}

func pixels(_ image: CGImage, size: Int) -> Data {
    guard image.width == size, image.height == size else { fail("Invalid \(size) × \(size) image") }
    let ctx = context(size)
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: size, height: size))
    let bytes = Data(bytes: ctx.data!, count: size * size * 4)
    let center = bytes[(size / 2 * size + size / 2) * 4 + 3]
    guard bytes[3] < 10, center == 255 else {
        fail("Unexpected \(size) px opacity · corner \(bytes[3]), center \(center)")
    }
    return bytes
}

var files: [(String, Int)] = []
for size in [16, 32, 128, 256, 512] {
    for factor in [1, 2] {
        let suffix = factor == 1 ? "" : "@2x"
        let name = "icon_\(size)x\(size)\(suffix).png"
        write(render(size * factor), to: output.appending(path: name))
        files.append((name, size * factor))
    }
}

// 直接使用系统 ImageIO 解码 icns，逐像素核对所有图块。iconutil 反向导出 PNG 时
// 会改变某些小尺寸图块的半透明边缘，因此不能用二次导出结果判断应用实际显示的颜色。
let package = scratch.appending(path: "AppIcon.icns")
try packageIcons(from: output, to: package)
guard let icns = CGImageSourceCreateWithURL(package as CFURL, nil),
      CGImageSourceGetCount(icns) == files.count else { fail("Incomplete icon set") }
let count = files.count
for i in 0..<count {
    guard let image = CGImageSourceCreateImageAtIndex(icns, i, nil),
          let index = files.firstIndex(where: { $0.1 == image.width }) else { fail("Unknown icon entry \(i)") }
    let (name, size) = files.remove(at: index)
    let file = output.appending(path: name)
    guard let input = CGImageSourceCreateWithURL(file as CFURL, nil),
          let expected = CGImageSourceCreateImageAtIndex(input, 0, nil),
          pixels(image, size: size) == pixels(expected, size: size) else { fail("Mismatched pixels for \(name)") }
}
let resources = root.appending(path: "Resources", directoryHint: .isDirectory)
try Data(contentsOf: output.appending(path: "icon_512x512@2x.png")).write(to: resources.appending(path: "AppIcon-1024.png"), options: .atomic)
try Data(contentsOf: package).write(to: resources.appending(path: "AppIcon.icns"), options: .atomic)
print("AppIcon.icns · all \(count) representations verified")
