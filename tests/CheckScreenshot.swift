import Foundation
import CoreGraphics
import ImageIO

// simctl 有时会成功写出全透明 PNG，文件存在和非空不足以判定截图有效。
func hasContent(_ url: URL) -> Bool {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return false }
    let side = 64
    var pixels = [UInt8](repeating: 0, count: side * side)
    return pixels.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) -> Bool in
        guard let ctx = CGContext(data: bytes.baseAddress, width: side, height: side,
                                  bitsPerComponent: 8, bytesPerRow: side,
                                  space: CGColorSpaceCreateDeviceGray(),
                                  bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: CGFloat(side), height: CGFloat(side)))
        return bytes.max()! - bytes.min()! > 8
    }
}

guard CommandLine.arguments.count == 2,
      hasContent(URL(fileURLWithPath: CommandLine.arguments[1])) else { exit(1) }
