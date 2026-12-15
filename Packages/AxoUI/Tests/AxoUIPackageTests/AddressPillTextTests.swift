#if os(macOS)
import Foundation
import SwiftUI
import Testing
@testable import AxoUI

@MainActor
struct AddressPillTextTests {
    /// The text drawn in `width` points, as PNG data.
    private func drawing(_ text: String, width: CGFloat = 150) throws -> Data {
        let renderer = ImageRenderer(content: AddressPillText(text: text).font(.system(size: 14))
            .frame(width: width, height: 40, alignment: .leading))
        renderer.scale = 2
        let image = try #require(renderer.cgImage)
        return try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
    }

    /// A site, address, or search too long for the pill loses its end, never its start.
    @Test func longAddressesAreCutAtTheEnd() throws {
        let long = "accounts.example.com.some-very-long-name.example"
        #expect(try drawing(long + ".one") == drawing(long + ".two"), "The end isn't drawn")
        #expect(try drawing("a" + long) != drawing("b" + long), "The start is")
        #expect(try drawing("a.example") != drawing("b.example"))
    }
}
#endif
