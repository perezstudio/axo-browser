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
        // Contained, or its identifier would replace the button's.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("emptyState")
    }
}

/// The empty page with the day's photo. The photo is read when the page shows and let go when a
/// tab opens, since only this view holds it.
struct PhotoEmptyPage: View {
    let model: BrowserModel
    /// Reads a photo's file at a size in pixels; tests count the reads.
    var readPhoto: (URL, Int) async -> CGImage? = { await EmptyPagePhoto.read($0, maxPixelSize: $1) }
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

    /// Nothing until the page knows its size.
    private var request: Request? {
        guard size != .zero else { return nil }
        return Request(photo: photo, pixelSize: EmptyPagePhoto.pixelSize(filling: size, scale: displayScale))
    }

    private var image: CGImage? { picture?.photoID == photo.id ? picture?.image : nil }

    var body: some View {
        EmptyPageBackdrop(photo: photo, image: image)
            .overlay(alignment: .bottom) { message }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onGeometryChange(for: CGSize.self, of: \.size) { size = $0 }
            // The request as it was when this task was made: read in the task, it's the latest one,
            // which the first task (before the size is known) would then read as well.
            .task(id: request) { [request] in
                if let request { await read(request) }
            }
            .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged).receive(on: RunLoop.main)) { _ in
                photo = EmptyPagePhoto.photo(on: .now)
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("emptyState")
    }

    private func read(_ request: Request) async {
        guard !Task.isCancelled, let url = request.photo.url else { return }
        // A window made smaller keeps the larger picture it has.
        let shown = picture?.photoID == request.photo.id ? picture?.image : nil
        if let shown, max(shown.width, shown.height) >= request.pixelSize { return }
        let isFirst = shown == nil
        guard let read = await readPhoto(url, request.pixelSize), !Task.isCancelled else { return }
        withAnimation(isFirst && !reduceMotion ? .easeOut(duration: 0.35) : nil) {
            picture = Picture(photoID: request.photo.id, image: read)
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
                // As tall in a short window, whose top it runs past, so the text stays on it.
                .frame(height: Self.shadeHeight)
        }
        .clipped()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var shade: Double { contrast == .increased ? min(photo.shade + 0.25, 0.9) : photo.shade }
}
#endif
