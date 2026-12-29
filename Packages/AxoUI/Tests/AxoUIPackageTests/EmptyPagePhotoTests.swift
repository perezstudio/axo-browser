import AxoCore
import AxoWeb
import CoreGraphics
import Foundation
import SwiftUI
import Testing
@testable import AxoUI

/// One at a time: reading every photo at once took all of Swift's threads, which the iOS
/// Simulator's decoder then waited on forever. Axo reads one.
@MainActor @Suite(.serialized)
struct EmptyPagePhotoTests {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        return calendar
    }

    private func date(_ day: Int, hour: Int, month: Int = 12, year: Int = 2026) throws -> Date {
        try #require(calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour)))
    }

    @Test func thePhotoStaysAllDayAndChangesTheNext() throws {
        let morning = EmptyPagePhoto.photo(on: try date(27, hour: 0), calendar: calendar)
        #expect(EmptyPagePhoto.photo(on: try date(27, hour: 23), calendar: calendar) == morning)
        #expect(EmptyPagePhoto.photo(on: try date(28, hour: 0), calendar: calendar) != morning)
        // Every photo comes up, also over the day clocks go forward and for a clock set long ago.
        for start in [try date(6, hour: 12, month: 3, year: 2027), try date(1, hour: 12, month: 1, year: 1999)] {
            let shown = (0..<EmptyPagePhoto.all.count).map {
                EmptyPagePhoto.photo(on: calendar.date(byAdding: .day, value: $0, to: start)!, calendar: calendar)
            }
            #expect(Set(shown).count == EmptyPagePhoto.all.count)
        }
    }

    @Test func thePhotoFillsThePageAroundItsFocus() {
        let image = CGSize(width: 300, height: 200)
        // A narrow page cuts the sides, no further than the photo's edge.
        #expect(EmptyPagePhoto.frame(of: image, filling: CGSize(width: 100, height: 200), focus: .center)
            == CGRect(x: -100, y: 0, width: 300, height: 200))
        #expect(EmptyPagePhoto.frame(of: image, filling: CGSize(width: 100, height: 200), focus: .trailing)
            == CGRect(x: -200, y: 0, width: 300, height: 200))
        #expect(EmptyPagePhoto.frame(of: image, filling: CGSize(width: 100, height: 200), focus: .leading).minX == 0)
        // A wide one cuts the top and bottom.
        #expect(EmptyPagePhoto.frame(of: image, filling: CGSize(width: 600, height: 200), focus: .bottom)
            == CGRect(x: 0, y: -200, width: 600, height: 400))
    }

    @Test func aPhotoIsReadOnlyAsLargeAsItsShown() async throws {
        #expect(EmptyPagePhoto.pixelSize(filling: CGSize(width: 700, height: 400), scale: 1) == 960)
        #expect(EmptyPagePhoto.pixelSize(filling: CGSize(width: 710, height: 400), scale: 1) == 960, "Not again at every width")
        #expect(EmptyPagePhoto.pixelSize(filling: CGSize(width: 400, height: 900), scale: 1) == 1920, "A tall page needs a wider photo")
        #expect(EmptyPagePhoto.pixelSize(filling: CGSize(width: 3000, height: 1800), scale: 2) == 2880)

        let url = try #require(EmptyPagePhoto.all[0].url)
        let image = try #require(await EmptyPagePhoto.read(url, maxPixelSize: 960))
        #expect(max(image.width, image.height) == 960)
    }

    /// Each photo is in the bundle at full size, and credited in PHOTOS.md.
    @Test(arguments: EmptyPagePhoto.all) func everyPhotoShipsWithItsCredit(photo: EmptyPagePhoto) async throws {
        let url = try #require(photo.url)
        let image = try #require(await EmptyPagePhoto.read(url, maxPixelSize: 4000))
        #expect(image.width == 2880)
        #expect(Double(image.width) / Double(image.height) <= EmptyPagePhoto.widestAspect)

        let credits = try String(contentsOf: URL(filePath: #filePath).deletingLastPathComponent()
            .appending(path: "../../PHOTOS.md").standardized, encoding: .utf8)
        let line = credits.split(separator: "\n").first { $0.contains("\(photo.id).heic") }
        #expect(line?.contains(photo.photographer) == true)
        #expect(line?.contains(photo.link.absoluteString) == true)
    }

    /// White text reads (4.5:1) wherever the message and the credit can be, on every photo, before
    /// and after it's read, in windows of every shape, the iPad's too, and with large text.
    @Test(arguments: EmptyPagePhoto.all) func theTextReadsOnEveryPhoto(photo: EmptyPagePhoto) async throws {
        let url = try #require(photo.url)
        let image = try #require(await EmptyPagePhoto.read(url, maxPixelSize: 1440))
        for size in [CGSize(width: 1150, height: 800), CGSize(width: 1900, height: 1000), CGSize(width: 420, height: 800), CGSize(width: 900, height: 420), CGSize(width: 700, height: 240)] {
            #expect(try worstContrast(photo, image, size) >= 4.5, "\(photo.id) at \(size)")
            #expect(try worstContrast(photo, nil, size) >= 4.5, "\(photo.id)'s color at \(size)")
        }
        // The iPad's text reaches higher: the home indicator is under it, the buttons are taller,
        // and in a narrow page the credit is under New Tab.
        for (size, textHeight) in [(CGSize(width: 1032, height: 1300), 210.0), (CGSize(width: 1056, height: 960), 210),
                                   (CGSize(width: 500, height: 1100), 270), (CGSize(width: 320, height: 960), 270)] {
            #expect(try worstContrast(photo, image, size, textHeight: textHeight) >= 4.5, "\(photo.id) on iPad at \(size)")
        }
        #expect(try worstContrast(photo, image, CGSize(width: 834, height: 1100), textHeight: 520) >= 4.5, "\(photo.id) with large text")
    }

    /// The lowest contrast white has with an area about a letter's size (12 pt), in the part of
    /// the page the text is in.
    private func worstContrast(_ photo: EmptyPagePhoto, _ image: CGImage?, _ size: CGSize, textHeight: CGFloat = 178) throws -> Double {
        let renderer = ImageRenderer(content: EmptyPageBackdrop(photo: photo, image: image, textHeight: textHeight).frame(width: size.width, height: size.height))
        let rendered = try #require(renderer.cgImage)
        let width = Int(size.width), height = Int(size.height)
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        try pixels.withUnsafeMutableBytes { bytes in
            let context = try #require(CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                                 space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(rendered, in: CGRect(origin: .zero, size: size))
        }
        func linear(_ byte: UInt8) -> Double {
            let value = Double(byte) / 255
            return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        let inset = Int(EmptyPageBackdrop.inset), cell = 12
        var brightest = 0.0
        for top in stride(from: height - Int(textHeight), to: height - inset - cell, by: cell) {
            for left in stride(from: inset, to: width - inset - cell, by: cell) {
                var sum = 0.0
                for y in top..<(top + cell) {
                    for x in left..<(left + cell) {
                        let i = (y * width + x) * 4
                        sum += 0.2126 * linear(pixels[i]) + 0.7152 * linear(pixels[i + 1]) + 0.0722 * linear(pixels[i + 2])
                    }
                }
                brightest = max(brightest, sum / Double(cell * cell))
            }
        }
        return 1.05 / (brightest + 0.05)
    }

    #if os(macOS)
    /// Showing the page reads its photo once, at the size shown, not also before it knows its
    /// size.
    @Test func showingThePageReadsThePhotoOnce() async throws {
        let model = BrowserModel(store: try TabStore.makeInMemory(), pool: WebViewPool(makeDataStore: { _ in .nonPersistent() }))
        var sizes: [Int] = []
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = NSHostingView(rootView: PhotoEmptyPage(model: model, readPhoto: { url, size in
            sizes.append(size)
            return await EmptyPagePhoto.read(url, maxPixelSize: size)
        }).environment(\.displayScale, 1).frame(width: 1000, height: 600))
        window.contentView?.layoutSubtreeIfNeeded()
        try await waitUntil { !sizes.isEmpty }
        // Anything else it would read has started by the time a few updates have gone by.
        for _ in 0..<20 {
            window.contentView?.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(sizes == [1440])
    }
    #endif

    #if os(macOS)
    /// The shade is at full strength behind all the text, also where the text wraps and reaches
    /// higher than usual, as large text does on iPad.
    @Test func theShadeReachesAsHighAsTheText() async throws {
        let model = BrowserModel(store: try TabStore.makeInMemory(), pool: WebViewPool(makeDataStore: { _ in .nonPersistent() }))
        // A white picture, so what's drawn beside the text is the shade alone.
        let context = try #require(CGContext(data: nil, width: 1440, height: 960, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(.white)
        context.fill(CGRect(x: 0, y: 0, width: 1440, height: 960))
        let white = try #require(context.makeImage())
        let size = NSSize(width: 130, height: 800)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let view = NSHostingView(rootView: PhotoEmptyPage(model: model, readPhoto: { _, _ in white }).frame(width: size.width, height: size.height))
        window.contentView = view

        /// How many points up from the bottom edge the shade is at full strength.
        func fullShade() throws -> Int {
            view.layoutSubtreeIfNeeded()
            let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: bitmap)
            let scale = Double(bitmap.pixelsHigh) / size.height
            func brightness(_ up: Int) -> Double {
                Double(bitmap.colorAt(x: Int(6 * scale), y: bitmap.pixelsHigh - 1 - Int(Double(up) * scale))?.greenComponent ?? 0)
            }
            // Nothing to measure until the picture is drawn, at full strength.
            guard brightness(Int(size.height) - 5) > 0.95 else { return 0 }
            let full = brightness(5)
            return (5..<Int(size.height)).first { brightness($0) > full + 0.02 } ?? 0
        }
        let textHeight = NSHostingController(rootView: PhotoEmptyPage(model: model).message).sizeThatFits(in: size).height
        #expect(textHeight > 230, "Taller than the usual shade covers")
        try await waitUntilAsync { try fullShade() >= Int(textHeight) }
    }
    #endif

    /// A read that was given up on isn't done.
    @Test func aCancelledReadDoesNothing() async throws {
        let url = try #require(EmptyPagePhoto.all[0].url)
        let read = Task { () -> Bool in
            while !Task.isCancelled { await Task.yield() }
            return await EmptyPagePhoto.read(url, maxPixelSize: 480) == nil
        }
        read.cancel()
        #expect(await read.value)
    }
}
