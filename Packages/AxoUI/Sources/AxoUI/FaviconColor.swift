// Mac only for now, like the favorites grid that uses it.
#if os(macOS)
import AppKit
import AxoCore
import AxoWeb

/// A site icon's main color, for the ring around the favorite showing, as in Arc: orange for
/// Reddit, red for YouTube, and none for a black, white, or gray icon (X, GitHub).
enum FaviconColor {
    /// The share of an icon's drawn area that must be colorful for a color to stand for it, so a
    /// gray mascot with pink cheeks counts as gray.
    static let leastColorfulShare = 0.2
    /// How many parts the hues are sorted into to find the most common one.
    private static let hueParts = 12
    private static let side = 24

    private final class Entry {
        let color: ThemeColor?
        init(_ color: ThemeColor?) { self.color = color }
    }

    private static let cache = NSCache<NSImage, Entry>()

    /// The icon's main color, worked out once per image.
    static func main(of image: PlatformImage) -> ThemeColor? {
        if let entry = cache.object(forKey: image) { return entry.color }
        let color = read(image)
        cache.setObject(Entry(color), forKey: image)
        return color
    }

    private static func read(_ image: PlatformImage) -> ThemeColor? {
        var rect = CGRect(x: 0, y: 0, width: side, height: side)
        guard let source = image.cgImage(forProposedRect: &rect, context: nil, hints: nil),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.interpolationQuality = .medium
        context.draw(source, in: CGRect(x: 0, y: 0, width: side, height: side))
        guard let data = context.data else { return nil }
        let bytes = data.bindMemory(to: UInt8.self, capacity: side * side * 4)

        // Each hue's total, weighted by how much of the pixel is drawn.
        var totals = [(weight: Double, red: Double, green: Double, blue: Double)](repeating: (0, 0, 0, 0), count: hueParts)
        var drawn = 0.0, colorful = 0.0
        for pixel in 0..<(side * side) {
            let alpha = Double(bytes[pixel * 4 + 3]) / 255
            guard alpha > 0.1 else { continue }
            drawn += alpha
            let red = min(1, Double(bytes[pixel * 4]) / 255 / alpha)
            let green = min(1, Double(bytes[pixel * 4 + 1]) / 255 / alpha)
            let blue = min(1, Double(bytes[pixel * 4 + 2]) / 255 / alpha)
            let high = max(red, green, blue), low = min(red, green, blue), chroma = high - low
            // Grays, near blacks, and pale tints have no hue worth showing.
            guard chroma > 0.25 else { continue }
            let sector = high == red ? (green - blue) / chroma : high == green ? (blue - red) / chroma + 2 : (red - green) / chroma + 4
            let hue = (sector < 0 ? sector + 6 : sector) / 6
            // Centered on the primaries, so a red doesn't fall half into each side of hue 0.
            let part = Int((hue * Double(hueParts)).rounded()) % hueParts
            colorful += alpha
            totals[part].weight += alpha
            totals[part].red += red * alpha
            totals[part].green += green * alpha
            totals[part].blue += blue * alpha
        }
        guard drawn > 0, colorful / drawn >= leastColorfulShare,
              let top = totals.max(by: { $0.weight < $1.weight }), top.weight > 0 else { return nil }
        return ThemeColor(red: top.red / top.weight, green: top.green / top.weight, blue: top.blue / top.weight)
    }
}
#endif
