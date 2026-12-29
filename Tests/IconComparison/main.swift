import Foundation
import ImageIO

let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let size = 256
let count = size * size

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data(("图标检查失败 · " + message + "\n").utf8))
    exit(1)
}

// 使用同一色彩空间和预乘透明度，避免 PNG 的配置文件和元数据造成误判。
func pixels(_ name: String) -> [UInt8] {
    let url = root.appendingPathComponent(name + ".png")
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
          image.width == size, image.height == size,
          let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                                  bytesPerRow: size * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
        fail("\(name) 未生成有效的 \(size) × \(size) 图像")
    }
    context.draw(image, in: CGRect(x: 0, y: 0, width: size, height: size))
    let bytes = Array(UnsafeBufferPointer(start: context.data!.assumingMemoryBound(to: UInt8.self), count: count * 4))
    guard bytes[3] < 10, bytes[(count / 2 + size / 2) * 4 + 3] > 20 else {
        fail("\(name) 遮罩或主体异常")
    }
    return bytes
}

let names = ["Default", "Dark", "ClearLight", "ClearDark", "TintedLight", "TintedDark"]
let previews = names.map { pixels("27-on-" + $0) }
guard Set(previews).count == names.count else { fail("六种外观中有重复渲染") }
print("macOS 27 · 已验证六种外观 · " + names.joined(separator: " / "))

// 保留原始变化数。另统计任一通道超过 2/255 的像素，排除微小色阶差。
func differences(_ first: [UInt8], _ second: [UInt8]) -> (changed: Int, visible: Int, peak: Int) {
    var changed = 0, visible = 0, peak = 0
    for start in stride(from: 0, to: first.count, by: 4) {
        var largest = 0
        for i in start..<(start + 4) { largest = max(largest, abs(Int(first[i]) - Int(second[i]))) }
        if largest > 0 { changed += 1 }
        if largest > 2 { visible += 1 }
        peak = max(peak, largest)
    }
    return (changed, visible, peak)
}

for (index, name) in names.prefix(2).enumerated() {
    for generation in [27, 26] {
        let enabled = generation == 27 ? previews[index] : pixels("26-on-" + name)
        let disabled = pixels("\(generation)-off-" + name)
        let repeated = pixels("\(generation)-repeat-" + name)
        let effect = differences(enabled, disabled)
        let baseline = differences(enabled, repeated)
        print("macOS \(generation) · \(name) · 开关折射改变 \(effect.changed) / \(count) 个像素，" +
              "超过 2/255 的有 \(effect.visible) 个，最大差 \(effect.peak)/255，重复渲染改变 \(baseline.changed) 个")
        if generation == 27 {
            // 至少覆盖千分之一画布，且变化显著超过同图重复渲染。
            guard effect.visible > max(count / 1000, baseline.visible * 4) else { fail("\(name) 折射效果不足") }
        } else if effect.visible > baseline.visible {
            fail("\(name) 第 26 代设计受折射开关影响超过容差")
        }
    }
}
