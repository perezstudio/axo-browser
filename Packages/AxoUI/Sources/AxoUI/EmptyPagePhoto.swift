import Foundation
import ImageIO
import SwiftUI

/// What the page's area shows while no tab is open (Settings › General › Empty page).
nonisolated public enum EmptyPageStyle: String, CaseIterable, Identifiable, Sendable {
    /// A nature photo, a new one each day.
    case photo
    /// The system's plain empty state.
    case plain

    /// The `@AppStorage` key, in the store the app picks (UI tests have their own).
    public static let storageKey = "emptyPageStyle"

    public var id: Self { self }

    /// The name shown in Settings.
    public var title: String {
        switch self {
        case .photo: "Photo"
        case .plain: "Plain"
        }
    }
}

/// A nature photo the empty page can show. The photos ship inside Axo, so showing one never
/// reaches the network. They're from Unsplash, under its license; `PHOTOS.md` in this package
/// lists them, so add a photo there too.
nonisolated struct EmptyPagePhoto: Identifiable, Hashable, Sendable {
    /// The photo's file name in the resources, without its extension.
    let id: String
    let photographer: String
    /// Where it was taken, when the photographer says.
    let place: String?
    /// The photo's ID on Unsplash.
    let unsplashID: String
    /// The part of the photo that stays in view when the page is narrower or shorter than it.
    let focus: UnitPoint
    /// How dark the shade under the text gets, from 0 to 1: enough to keep white text readable on
    /// this photo (`EmptyPagePhotoTests` measures it).
    let shade: Double
    /// The photo's overall color (sRGB, 0xRRGGBB), shown until the photo is read.
    let color: UInt32

    /// The photo's page on Unsplash.
    var link: URL { URL(string: "https://unsplash.com/photos/\(unsplashID)")! }

    /// The credit on the page, such as "Vlad D · Huacachina, Peru".
    var credit: String { [photographer, place].compactMap(\.self).joined(separator: " · ") }

    /// The photo's file, or `nil` if it isn't in the bundle.
    @MainActor var url: URL? {
        Bundle.module.url(forResource: id, withExtension: "heic", subdirectory: "EmptyPagePhotos")
    }

    /// Every photo, in the order the days go through them.
    static let all = [
        EmptyPagePhoto(id: "mountain-lake", photographer: "Jamie Cooper", place: "Mt. Hood, Oregon",
                       unsplashID: "MNNQ8-m5l80", focus: UnitPoint(x: 0.5, y: 0.6), shade: 0.5, color: 0x888180),
        EmptyPagePhoto(id: "half-dome", photographer: "Casey Horner", place: "Yosemite",
                       unsplashID: "O0R5XZfKUGQ", focus: UnitPoint(x: 0.52, y: 0.65), shade: 0.35, color: 0x0C3644),
        EmptyPagePhoto(id: "tea-hills", photographer: "Nguyễn Đức", place: nil,
                       unsplashID: "766vG3HtUkU", focus: UnitPoint(x: 0.45, y: 0.5), shade: 0.6, color: 0x889887),
        EmptyPagePhoto(id: "pink-dunes", photographer: "Vlad D", place: "Huacachina, Peru",
                       unsplashID: "Ag9cWC8-eY8", focus: UnitPoint(x: 0.6, y: 0.4), shade: 0.45, color: 0x93695E),
        EmptyPagePhoto(id: "autumn-fog", photographer: "Brendan Beale", place: nil,
                       unsplashID: "YJsw2TfZ_F4", focus: UnitPoint(x: 0.55, y: 0.4), shade: 0.4, color: 0x514F4C),
        EmptyPagePhoto(id: "misty-valley", photographer: "Anjith Paul", place: "Munnar, India",
                       unsplashID: "biC4hql1lWU", focus: UnitPoint(x: 0.6, y: 0.6), shade: 0.55, color: 0x8A8A8A),
        EmptyPagePhoto(id: "milky-way", photographer: "Benjaminrobyn Jespersen", place: "Olympic Peninsula",
                       unsplashID: "syhd5N6nceM", focus: UnitPoint(x: 0.5, y: 0.9), shade: 0.5, color: 0x4D4F57),
        EmptyPagePhoto(id: "snowy-peaks", photographer: "Marek Piwnicki", place: "Dolomites",
                       unsplashID: "6XM8GFreifo", focus: UnitPoint(x: 0.4, y: 0.45), shade: 0.5, color: 0x82636A),
        EmptyPagePhoto(id: "sunlit-pines", photographer: "Chris Lawton", place: nil,
                       unsplashID: "6tfO1M8_gas", focus: UnitPoint(x: 0.6, y: 0.6), shade: 0.35, color: 0x94897B),
        EmptyPagePhoto(id: "dusk-beach", photographer: "Alek Newton", place: "Manzanita, Oregon",
                       unsplashID: "uZe_LONbMhI", focus: UnitPoint(x: 0.65, y: 0.6), shade: 0.35, color: 0x774D50),
    ]

    /// The day's photo: the same all day, and the next one tomorrow.
    static func photo(on date: Date, calendar: Calendar = .current) -> EmptyPagePhoto {
        let start = calendar.startOfDay(for: Date(timeIntervalSinceReferenceDate: 0))
        let day = calendar.dateComponents([.day], from: start, to: calendar.startOfDay(for: date)).day ?? 0
        // A clock set before 2001 counts backward.
        return all[((day % all.count) + all.count) % all.count]
    }

    /// Reads a photo off the main actor, no larger than it's shown, so a small window doesn't
    /// hold a full-size picture.
    @concurrent static func read(_ url: URL, maxPixelSize: Int) async -> CGImage? {
        guard !Task.isCancelled else { return nil }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ] as CFDictionary)
    }

    /// The most a photo is wider than its height, which `pixelSize` counts on.
    static let widestAspect = 1.65

    /// The longest side, in pixels, to read a photo at to fill `size` points, in steps so that
    /// resizing the window doesn't read it again at every width. At most the files' own 2880.
    static func pixelSize(filling size: CGSize, scale: CGFloat) -> Int {
        // The widest photo is 1.63 times its height, so a tall page needs one wider than the page.
        let needed = max(size.width, size.height * widestAspect) * scale
        return min(max(Int((needed / 480).rounded(.up)), 1) * 480, 2880)
    }

    /// Where an image goes to fill `size` with its `focus` as near the middle as its edges allow.
    static func frame(of image: CGSize, filling size: CGSize, focus: UnitPoint) -> CGRect {
        guard image.width > 0, image.height > 0 else { return CGRect(origin: .zero, size: size) }
        let scale = max(size.width / image.width, size.height / image.height)
        let filled = CGSize(width: image.width * scale, height: image.height * scale)
        func origin(_ full: CGFloat, _ shown: CGFloat, _ focus: CGFloat) -> CGFloat {
            min(0, max(shown - full, shown / 2 - full * focus))
        }
        return CGRect(x: origin(filled.width, size.width, focus.x), y: origin(filled.height, size.height, focus.y),
                      width: filled.width, height: filled.height)
    }
}
