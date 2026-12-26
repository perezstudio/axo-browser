#if os(macOS)
import AppKit
import SwiftUI
import Testing
@testable import AxoUI

/// The page card's shadow runs on over the sidebar, which draws its own part of it.
@MainActor
struct PageCardShadowTests {
    private static let sidebar: CGFloat = 100
    private static let size = CGSize(width: 420, height: 300)

    /// The card in its margin.
    private func card(shift: CGFloat) -> some View {
        Color.white
            .modifier(PageCard())
            .offset(x: shift)
            .padding([.leading, .trailing, .bottom], PageCard.inset)
    }

    /// How dark each point is along a row, from 0 to 255, in a plain gray window.
    private func row(_ y: Int, of view: some View) throws -> [Int] {
        let renderer = ImageRenderer(content: view.frame(width: Self.size.width, height: Self.size.height)
            .environment(\.colorScheme, .light))
        renderer.scale = 1
        let image = try #require(renderer.cgImage)
        var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let context = try #require(CGContext(data: &pixels, width: image.width, height: image.height, bitsPerComponent: 8,
                                             bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return (0..<image.width).map { Int(pixels[(y * image.width + $0) * 4]) }
    }

    @Test(arguments: [0, 6] as [CGFloat])
    func theShadowRunsOnOverTheSidebar(shift: CGFloat) throws {
        let gray = Color(white: 0.8)
        // The card on one background, as if there were no sidebar column.
        let whole = card(shift: shift).padding(.leading, Self.sidebar).background(gray)
        // As the window has it: two columns, each drawing over what reaches into it.
        let columns = HStack(spacing: 0) {
            Color.clear.background { PageCardShadowOverSidebar(shift: shift) }.background(gray).frame(width: Self.sidebar)
            card(shift: shift).background(gray).clipped()
        }
        // Near the top, where the shadow is offset, the middle, and near the bottom.
        for y in [4, 20, 150, 285, 296] {
            let expected = try row(y, of: whole), drawn = try row(y, of: columns)
            for x in expected.indices {
                #expect(abs(expected[x] - drawn[x]) <= 1, "At \(x), \(y): \(drawn[x]) rather than \(expected[x])")
            }
        }
        // The shadow does reach the sidebar, or this would check nothing.
        let middle = try row(150, of: whole)
        #expect(middle[Int(Self.sidebar) - 2] < middle[20])
    }
}
#endif
