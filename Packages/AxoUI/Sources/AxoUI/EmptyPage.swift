import SwiftUI

// Mac only for now; iPad's empty page is still the plain one.
#if os(macOS)
/// The page's area while no tab is open: the day's photo over the whole card with a short message
/// and New Tab, or the plain empty state (Settings › General › Empty page).
struct EmptyPage: View {
    let model: BrowserModel
    @AppStorage(EmptyPageStyle.storageKey) private var style = EmptyPageStyle.photo

    var body: some View {
        switch style {
        case .photo: PhotoEmptyPage(model: model)
        case .plain: plain
        }
    }

    private var plain: some View {
        ContentUnavailableView {
            Label("No Tab Open", axoSymbol: "safari")
        } description: {
            Text("Open a tab to start browsing.")
        } actions: {
            Button("New Tab") { model.beginNewTab() }
                .accessibilityIdentifier("emptyStateNewTabButton")
        }
        .accessibilityIdentifier("emptyState")
    }
}

/// The empty page with the day's photo. The photo is read when the page shows and let go when a
/// tab opens, since only this view holds it.
private struct PhotoEmptyPage: View {
    let model: BrowserModel
    @State private var photo = EmptyPagePhoto.photo(on: .now)
    @State private var picture: Picture?
    @State private var size = CGSize.zero
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// A photo as read, so a new day's never shows the old picture under its name.
    private struct Picture {
        let photoID: EmptyPagePhoto.ID
        let image: CGImage
    }

    /// What to read; changing it reads again.
    private struct Request: Hashable {
        let photo: EmptyPagePhoto
        let pixelSize: Int
    }

    private var image: CGImage? { picture?.photoID == photo.id ? picture?.image : nil }

    var body: some View {
        EmptyPageBackdrop(photo: photo, image: image)
            .overlay(alignment: .bottom) { message }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onGeometryChange(for: CGSize.self, of: \.size) { size = $0 }
            .task(id: Request(photo: photo, pixelSize: EmptyPagePhoto.pixelSize(filling: size, scale: displayScale))) {
                await read()
            }
            .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged).receive(on: RunLoop.main)) { _ in
                photo = EmptyPagePhoto.photo(on: .now)
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("emptyState")
    }

    private func read() async {
        guard size != .zero, let url = photo.url else { return }
        let pixelSize = EmptyPagePhoto.pixelSize(filling: size, scale: displayScale)
        // A window made smaller keeps the larger picture it has.
        if let image, max(image.width, image.height) >= pixelSize { return }
        let isFirst = image == nil
        guard let read = await EmptyPagePhoto.read(url, maxPixelSize: pixelSize), !Task.isCancelled else { return }
        withAnimation(isFirst && !reduceMotion ? .easeOut(duration: 0.35) : nil) {
            picture = Picture(photoID: photo.id, image: read)
        }
    }

    private var message: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .bottom, spacing: 24) {
                words
                Spacer(minLength: 0)
                credit
            }
            VStack(alignment: .leading, spacing: 14) {
                words
                credit
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(EmptyPageBackdrop.inset)
        // White text and light glass over the shade, whatever the window's appearance.
        .environment(\.colorScheme, .dark)
    }

    private var words: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("All clear")
                .font(.largeTitle.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            Text("Open a tab to start browsing.")
                .font(.title3)
            Button {
                model.beginNewTab()
            } label: {
                HStack(spacing: 8) {
                    Text("New Tab")
                    Text("⌘T").opacity(0.8)
                }
                .font(.body.weight(.medium))
                .padding(.horizontal, 16)
                .frame(height: 34)
                .contentShape(.capsule)
            }
            // Not `.glass`, whose text fades on the photo while the window is inactive.
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: .capsule)
            .padding(.top, 10)
            .accessibilityLabel("New Tab")
            .accessibilityIdentifier("emptyStateNewTabButton")
        }
        .foregroundStyle(.white)
    }

    private var credit: some View {
        Button {
            Task { await model.openTab(url: photo.link) }
        } label: {
            Text(photo.credit).font(.callout)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
        .help("Open this photo on Unsplash")
        .accessibilityLabel("Photo by \(photo.credit)")
        .accessibilityHint("Opens the photo on Unsplash")
        .accessibilityIdentifier("emptyStatePhotoCredit")
    }
}

/// The photo, filling its space around its focus, with the shade that keeps the text on it
/// readable; its color until it's read.
struct EmptyPageBackdrop: View {
    let photo: EmptyPagePhoto
    let image: CGImage?
    @Environment(\.colorSchemeContrast) private var contrast

    /// The text's distance from the page's edges.
    static let inset: CGFloat = 28
    /// How far up from the page's bottom the shade reaches.
    static let shadeHeight: CGFloat = 320

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .topLeading) {
                Color(.sRGB, red: Double(photo.color >> 16 & 0xFF) / 255, green: Double(photo.color >> 8 & 0xFF) / 255,
                      blue: Double(photo.color & 0xFF) / 255)
                if let image {
                    let frame = EmptyPagePhoto.frame(of: CGSize(width: image.width, height: image.height),
                                                     filling: proxy.size, focus: photo.focus)
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: frame.width, height: frame.height)
                        .offset(x: frame.minX, y: frame.minY)
                        .transition(.opacity)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
            .clipped()
        }
        .overlay(alignment: .bottom) {
            LinearGradient(stops: [
                .init(color: .black.opacity(0), location: 0),
                .init(color: .black.opacity(shade), location: 0.4),
                .init(color: .black.opacity(shade), location: 1),
            ], startPoint: .top, endPoint: .bottom)
                .frame(maxHeight: Self.shadeHeight)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var shade: Double { contrast == .increased ? min(photo.shade + 0.25, 0.9) : photo.shade }
}
#endif
