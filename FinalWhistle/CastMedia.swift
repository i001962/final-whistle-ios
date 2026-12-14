import AVKit
import LinkPresentation
import SwiftUI

// MARK: - Embed media (Quilcast shared.ts isImg/isVid/sized, ui.tsx Embeds)

/// Embed classification and sizing, ported from Quilcast's shared.ts.
/// An embed is an image by extension, or by host (Farcaster's image CDN
/// and Imgur serve images at extension-less URLs); a video by extension.
/// Farcaster's image CDN resizes on request, so the feed loads a w=1200
/// variant instead of the full original.
enum CastMedia {
    /// Hypersnap's embed cap: 4 per cast. Hypersnap V20 (Aug 2026)
    /// raised it from 2 for every FID — confirmed via Quilcast's
    /// `MAX_EMBEDS = 4` and Cassie's note that Hypersnap ignores
    /// Farcaster Pro and lets anyone use four embeds. A quoted cast
    /// still takes one slot, so a quote leaves 3.
    static let maxEmbeds = 4

    /// True when the URL is an image. Read off the path extension,
    /// which ignores any query or fragment: a client may append a
    /// fragment to an embed URL (`redcard.webp#e=65f63a70`, mvr's
    /// client does this), and the fragment is never sent to the host,
    /// so it must not change what the URL is. The old regex required
    /// `?` or end-of-string after the extension, so a `#` fragment
    /// made an image read as a link — the embed rendered as a preview
    /// card and the shortcode stayed literal text.
    static func isImageURL(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        if ["png", "jpg", "jpeg", "gif", "webp", "avif"].contains(ext) {
            return true
        }
        // Castrater Storage public files have no extension (the URL
        // is /v1/public/files/file_<uuid>), but the files Final
        // Whistle uploads there are images (pfp + message photos).
        // Without this, an uploaded photo lands in linkEmbedURLs
        // and renders as a link preview card — title, description,
        // domain — instead of the photo itself.
        if url.host == "storage.castrater.xyz" && url.path.hasPrefix("/v1/public/files/") {
            return true
        }
        return url.host == "imagedelivery.net" || url.host == "i.imgur.com"
    }

    static func isVideoURL(_ url: URL) -> Bool {
        ["m3u8", "mp4", "webm", "mov"].contains(url.pathExtension.lowercased())
    }

    /// imagedelivery.net/<account>/<id>/original -> /<variant>.
    static func sizedImageURL(_ url: URL, variant: String = "w=1200") -> URL {
        guard url.host == "imagedelivery.net" else { return url }
        let string = url.absoluteString
        guard string.hasSuffix("/original") else { return url }
        return URL(string: String(string.dropLast("/original".count)) + "/\(variant)") ?? url
    }

    /// The poster frame for a Farcaster video embed. stream.farcaster.xyz
    /// redirects a `/v1/video/<id>.m3u8` to a signed Cloudflare Stream
    /// manifest (`.../<token>/manifest/video.m3u8`); the same signed URL
    /// with that suffix swapped for `/thumbnails/thumbnail.jpg` is the
    /// poster JPEG. The token expires, so the redirect is followed at
    /// display time, not baked in. Returns nil for any other host, or
    /// when the redirect does not land on a Cloudflare manifest.
    static func streamThumbnailURL(for url: URL) async -> URL? {
        guard url.host == "stream.farcaster.xyz" else { return nil }
        guard let (_, response) = try? await URLSession.shared.data(from: url),
              let finalURL = response.url,
              finalURL.host?.hasSuffix("cloudflarestream.com") == true,
              finalURL.path.hasSuffix("/manifest/video.m3u8") else { return nil }
        let thumb = finalURL.absoluteString.replacingOccurrences(
            of: "/manifest/video.m3u8", with: "/thumbnails/thumbnail.jpg")
        return URL(string: thumb)
    }

    /// The playable URL for a video embed. stream.farcaster.xyz
    /// redirects to a signed Cloudflare Stream manifest; that final
    /// URL is what AVPlayer plays (the token expires, so it is
    /// resolved at tap time, not baked in). A plain mp4/mov URL plays
    /// as-is. WebM is not playable by AVPlayer on iOS, so it returns
    /// nil and the tile falls back to the browser.
    static func streamPlayableURL(for url: URL) async -> URL? {
        let ext = url.pathExtension.lowercased()
        if ext == "webm" { return nil }
        if url.host == "stream.farcaster.xyz" {
            guard let (_, response) = try? await URLSession.shared.data(from: url),
                  let finalURL = response.url,
                  finalURL.host?.hasSuffix("cloudflarestream.com") == true,
                  finalURL.path.hasSuffix("/manifest/video.m3u8") else { return nil }
            return finalURL
        }
        return url
    }
}

extension Cast {
    /// The embed URLs worth rendering (Quilcast urlsOf). An embed is
    /// never dropped just because its URL is also in the text: the text
    /// shows a truncated orange link, not the picture or the preview
    /// card, so dropping the embed leaves the cast with only the link
    /// text and no image at all. That was the Chelsea-logo post — the
    /// .png was in the embeds AND in the text, the dedup dropped it,
    /// and nothing rendered. The composer strips an embedded URL out
    /// of the text on new posts, so the duplication the dedup was
    /// guarding against does not happen there either.
    var embedURLs: [URL] {
        guard let embeds else { return [] }
        return embeds.compactMap { embed -> URL? in
            guard let raw = embed.url, let url = URL(string: raw) else { return nil }
            return url
        }
    }

    var imageEmbedURLs: [URL] {
        // Plain image embeds — since the transport switch, a room
        // sticker's image URL is itself a plain image embed, so it
        // lands here directly — plus emoji:// embeds resolved to
        // their image through the sticker catalog, for the casts sent
        // during the emoji:// experiment. Folding the resolved URLs
        // in here means the whole inline-emoji pipeline works
        // unchanged: a shortcode matches its image by URL, consumed
        // embeds are skipped once, and a shortcode-only message
        // renders its stickers large. An emoji:// URI that does not
        // resolve is dropped, so the shortcode stays literal text.
        // A resolved URL already present as a plain image embed is
        // not duplicated (a duplicate id in a ForEach crashes). The
        // comparison strips the fragment: a plain embed may carry one
        // (`redcard.webp#e=65f63a70`) while the resolved URL is the
        // bare manifest URL, and they are the same picture.
        let plain = embedURLs.filter(CastMedia.isImageURL)
        let resolved = resolvedEmojiImageURLs.filter { resolved in
            !plain.contains { StickerFragment.strippingFragment($0) == resolved }
        }
        return plain + resolved
    }
    var videoEmbedURLs: [URL] { embedURLs.filter(CastMedia.isVideoURL) }
    /// Link embeds, excluding emoji:// URIs: an emoji:// identifier
    /// is not a page to preview. A resolvable one renders as its
    /// image (see imageEmbedURLs); an unresolvable one renders as
    /// nothing — the shortcode in the text is the fallback, not a
    /// link card to a dead scheme.
    var linkEmbedURLs: [URL] {
        embedURLs.filter { !CastMedia.isImageURL($0) && !CastMedia.isVideoURL($0) && $0.scheme?.lowercased() != "emoji" }
    }
    /// The embed URLs that are emoji:// identifiers (scheme `emoji`),
    /// before resolution. These are the on-chain form of the room's
    /// emoji experiment: a short pack-scoped identifier, resolved
    /// through the app's sticker catalog to an image URL. New sends
    /// use image URLs instead (see RoomView); this read path stays
    /// so the experiment casts still render.
    var emojiEmbedURIs: [URL] { embedURLs.filter { $0.scheme?.lowercased() == "emoji" } }
    /// The image URLs that emoji:// embeds resolve to, via the
    /// sticker catalog. Unresolvable URIs (an unknown pack or emoji)
    /// are dropped here, which is what makes the shortcode the
    /// fallback: with no image to match, the shortcode stays text.
    var resolvedEmojiImageURLs: [URL] {
        emojiEmbedURIs.compactMap { StickerStore.shared.resolveEmojiURI($0.absoluteString) }
    }
    var quotedCasts: [CastEmbed.CastIDRef] { embeds?.compactMap(\.castID) ?? [] }
}

// MARK: - Embeds block

/// A cast's embeds, Quilcast's Embeds layout: pictures (and videos) side
/// by side in a horizontal strip when there are several, a lone picture
/// full width; link cards full width below; quoted casts full width.
/// Lives inside the cast card, under the text.
struct CastEmbedsView: View {
    let cast: Cast
    /// Opens a quoted cast's thread. Passed down from the card's owner
    /// (FeedView / ThreadView), which presents it via
    /// navigationDestination(item:) — a quoted card must NOT be a
    /// NavigationLink itself (see QuotedCastView).
    let onOpenQuote: ((Cast) -> Void)?
    /// The sticker cap. The feed uses the default 96pt; the rooms pass
    /// 48pt so a sticker reads as a thumbnail in a chat line.
    var stickerSize: CGFloat = 96
    @EnvironmentObject private var identity: IdentityStore
    @State private var fullscreenImage: FullscreenImageItem?
    /// Links confirmed to be snaps (they serve a SnapResponse), with
    /// their fetched definition. They render as full-width interactive
    /// snap cards below the strip, not as link tiles. Populated async;
    /// until a link is checked it stays in the strip as a normal link
    /// preview.
    @State private var snapDefs: [URL: SnapDefinition] = [:]

    /// Sticker embeds render bare (see StickerView); the rest of the
    /// pictures keep the framed photo layout.
    /// Embeds consumed by inline emoji are skipped here — they already
    /// render inside the text — except on a shortcode-only message,
    /// where the text is empty and the stickers ARE the message, so
    /// they render large as blocks instead.
    private var consumedURLs: Set<URL> {
        cast.isShortcodeOnlyEmojiMessage ? [] : Set(cast.consumedInlineEmojiURLs)
    }
    private var stickers: [URL] { cast.imageEmbedURLs.filter { StickerStore.shared.isSticker($0) && !consumedURLs.contains($0) } }
    private var images: [URL] { cast.imageEmbedURLs.filter { !StickerStore.shared.isSticker($0) && !consumedURLs.contains($0) && snapDefs[$0] == nil } }
    private var videos: [URL] { cast.videoEmbedURLs }
    private var links: [URL] { cast.linkEmbedURLs }
    private var quotes: [CastEmbed.CastIDRef] { cast.quotedCasts }
    /// Links that are not snaps ride the strip / lone-link layout.
    private var regularLinks: [URL] { links.filter { snapDefs[$0] == nil } }
    /// Embeds confirmed to be snaps render as full-width snap cards.
    /// This is not just `links`: a Castrater snap JSON is classified as
    /// an image (see isImageURL), so it lands in `images` until the
    /// snap check below confirms it and moves it here.
    private var snapLinks: [URL] { cast.embedURLs.filter { snapDefs[$0] != nil } }

    /// Castrater public files classified as images. A snap JSON lives at
    /// the same /v1/public/files/ path as a photo, so it lands in
    /// `images` too; the snap check in the task below sorts it out.
    /// Based on the raw image embeds (not `images`) so it is stable
    /// while `snapDefs` fills in.
    private var castraterImageURLs: [URL] {
        cast.imageEmbedURLs.filter {
            !StickerStore.shared.isSticker($0) && !consumedURLs.contains($0)
                && $0.host == "storage.castrater.xyz" && $0.path.hasPrefix("/v1/public/files/")
        }
    }

    var body: some View {
        Group {
            ForEach(stickers, id: \.self) { url in
                StickerView(url: url, maxSize: stickerSize)
            }

            // Images, videos and links ride one horizontal strip: swipe
            // sideways through them instead of stacking them down the
            // feed. A lone embed keeps its full-width layout (a single
            // picture is a photo, not a tile); two or more share the
            // strip as fixed-width tiles so the card stays compact.
            // A quote is not a tile — it keeps its own card below.
            // A snap is not a tile either — it keeps its own
            // interactive card below the strip.
            let mediaCount = images.count + videos.count + regularLinks.count
            if mediaCount > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(images, id: \.self) { url in
                            EmbedImageTile(url: url, onTap: { fullscreenImage = FullscreenImageItem(url: $0) })
                        }
                        ForEach(videos, id: \.self) { url in
                            EmbedVideoTile(url: url, height: 180)
                                .frame(width: 240, height: 180)
                        }
                        ForEach(regularLinks, id: \.self) { url in
                            LinkPreviewView(url: url)
                                .frame(width: 280, height: 180)
                        }
                    }
                }
            } else if let url = images.first {
                EmbedImageView(url: url, onTap: { fullscreenImage = FullscreenImageItem(url: $0) })
            } else if let url = videos.first {
                EmbedVideoTile(url: url, height: 200)
                    .frame(maxWidth: .infinity)
                    .frame(height: 200)
            } else if let url = regularLinks.first {
                LinkPreviewView(url: url)
            }

            // Snap embeds: interactive cards, main feed only. The
            // snap check is async; a link moves here once confirmed.
            ForEach(snapLinks, id: \.self) { url in
                if let def = snapDefs[url] {
                    SnapCardView(definition: def, parentCast: cast)
                }
            }

            ForEach(quotes, id: \.self) { ref in
                QuotedCastView(ref: ref, onOpen: onOpenQuote)
            }
        }
        .task(id: links + castraterImageURLs + [URL(string: "fid://\(identity.activeFIDValue ?? 0)")!]) {
            // Confirm which links are snaps. Cached per URL and viewer
            // FID in SnapFetcher, so a re-render does not re-fetch, and
            // signing in swaps in the personalized page.
            for url in links {
                if let def = await SnapFetcher.fetch(url: url, identity: identity, parentCast: cast) {
                    snapDefs[url] = def
                }
            }
            // Castrater public files are classified as images
            // (isImageURL returns true for the whole
            // /v1/public/files/ path, since photos live there), so a
            // snap JSON at a Castrater URL lands in `images` and never
            // gets the snap check above. Check those too; a confirmed
            // snap moves out of `images` into `snapLinks`, and a real
            // photo fails the JSON decode and stays an image.
            for url in castraterImageURLs {
                if let def = await SnapFetcher.fetch(url: url, identity: identity, parentCast: cast) {
                    snapDefs[url] = def
                }
            }
        }
        .fullScreenCover(item: $fullscreenImage) { item in
            FullScreenImageView(url: item.url)
        }
    }
}

private struct FullscreenImageItem: Identifiable {
    var id: URL { url }
    let url: URL
}

// MARK: - Images

/// One image embed, full width, at most 480pt tall (Quilcast caps a lone
/// picture at 510px). Loads the w=1200 CDN variant, not the original.
/// Tapping opens the full-resolution image.
struct EmbedImageView: View {
    let url: URL
    let onTap: (URL) -> Void

    var body: some View {
        Button { onTap(url) } label: {
            AsyncImage(url: CastMedia.sizedImageURL(url)) { phase in
                switch phase {
                case .success(let image):
                    image.resizable().scaledToFit()
                case .failure:
                    ZStack {
                        Color.fwPanelSoft
                        Image(systemName: "photo")
                            .foregroundStyle(Color.fwMuted)
                    }
                    .frame(height: 160)
                case .empty:
                    ZStack {
                        Color.fwPanelSoft
                        ProgressView().tint(Color.fwLime)
                    }
                    .frame(height: 200)
                @unknown default:
                    Color.fwPanelSoft.frame(height: 200)
                }
            }
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity, maxHeight: 480)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.fwLine, lineWidth: 1))
        .accessibilityLabel("Image")
    }
}

/// One image inside a multi-media strip: a fixed tile, cropped to fill.
private struct EmbedImageTile: View {
    let url: URL
    let onTap: (URL) -> Void
    @State private var image: UIImage?

    /// The tile is a fixed height; its width follows the picture's
    /// aspect ratio, so a portrait shot gets a tall narrow tile and
    /// a landscape one a wide tile. The old fixed 240x180 frame
    /// cropped every portrait picture to a thin horizontal band —
    /// the FPL team screenshot read as a sliver in the strip and
    /// only showed as a vertical image when tapped. Width is
    /// clamped so a panorama does not eat the strip and a very tall
    /// portrait does not shrink to a sliver.
    private var tileWidth: CGFloat {
        guard let image, image.size.height > 0 else { return 240 }
        return min(320, max(100, 180 * (image.size.width / image.size.height)))
    }

    var body: some View {
        Button { onTap(url) } label: {
            Group {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    ZStack {
                        Color.fwPanelSoft
                        ProgressView().tint(Color.fwLime)
                    }
                }
            }
        }
        .buttonStyle(.plain)
        .frame(width: tileWidth, height: 180)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.fwLine, lineWidth: 1))
        .accessibilityLabel("Image")
        .task(id: url) { await load() }
    }

    /// Same load as CachedImage (shared ImageCache, w=600 variant),
    /// but the tile keeps the decoded image so it can size itself
    /// to the picture's aspect ratio.
    private func load() async {
        let sized = CastMedia.sizedImageURL(url, variant: "w=600")
        if let cached = ImageCache.shared.image(for: sized) {
            image = cached
            return
        }
        guard let (data, _) = try? await URLSession.shared.data(from: sized),
              let decoded = UIImage(data: data) else { return }
        ImageCache.shared.set(decoded, for: sized)
        image = decoded
    }
}

/// A video embed that plays in-app. Tapping the tile resolves the
/// playable URL (stream.farcaster.xyz follows its redirect to the
/// signed Cloudflare manifest) and presents an AVPlayer sheet; it
/// never opens Safari. The tile is a fixed 16:9 frame with a black
/// background and the poster clipped inside it: the poster is a
/// portrait 360x640 JPEG, and without clipping it overflows the
/// tile and paints a huge white area over the card, hiding the
/// author name. Other hosts have no known poster, so they keep the
/// play button on a dark panel. WebM cannot play in AVPlayer, so it
/// falls back to the browser.
/// A video tile with a fixed height. The height is a parameter
/// because the parent sets it (200pt lone, 180pt strip) and the tile
/// must not let its content override it: the poster is a portrait
/// 360x640 JPEG, and a maxHeight of .infinity inside the Button
/// label lets the portrait drive the tile to full height, painting
/// the light poster background over the card. A definite height
/// frame plus clipped crops the poster to the tile instead.
private struct EmbedVideoTile: View {
    let url: URL
    let height: CGFloat
    @Environment(\.openURL) private var openURL
    @State private var thumbnailURL: URL?
    @State private var player: AVPlayer?
    @State private var showPlayer = false
    @State private var isResolving = false

    var body: some View {
        Button {
            Task { await play() }
        } label: {
            ZStack {
                Color.black
                if let thumbnailURL {
                    CachedImage(url: thumbnailURL)
                } else {
                    Color.fwPanelSoft
                }
                // The play button reads on top of the poster or the
                // panel, so a video never looks like a still photo.
                Image(systemName: "play.circle.fill")
                    .font(.largeTitle)
                    .foregroundStyle(.white)
                    .shadow(radius: 4)
                if thumbnailURL == nil {
                    VStack(spacing: 6) {
                        Spacer()
                        Text(url.host ?? url.absoluteString)
                            .font(.caption)
                            .foregroundStyle(Color.fwMuted)
                            .lineLimit(1)
                    }
                    .padding()
                }
                if isResolving {
                    ProgressView().tint(.white)
                }
            }
            // A definite height, not maxHeight .infinity: the
            // portrait poster must be cropped to the tile, never
            // drive the tile taller. The parent passes the same
            // height it frames the tile with.
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .clipped()
        }
        .buttonStyle(.plain)
        .clipped()
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.fwLine, lineWidth: 1))
        .accessibilityLabel("Video, \(url.host ?? "link")")
        .task(id: url) {
            thumbnailURL = await CastMedia.streamThumbnailURL(for: url)
        }
        .sheet(isPresented: $showPlayer) {
            if let player {
                EmbedVideoPlayer(player: player) {
                    showPlayer = false
                }
            }
        }
    }

    /// Resolve the playable URL and present the in-app player. If
    /// it cannot play in-app (WebM, or the redirect fails), fall
    /// back to the browser instead of showing a dead player.
    private func play() async {
        guard !isResolving else { return }
        isResolving = true
        defer { isResolving = false }
        guard let playable = await CastMedia.streamPlayableURL(for: url) else {
            openURL(url)
            return
        }
        let p = AVPlayer(url: playable)
        player = p
        showPlayer = true
        p.play()
    }
}

/// The in-app video player sheet: AVPlayer's own VideoPlayer with
/// transport controls, plus a Done button that stops playback and
/// dismisses. The player is created at tap time (its URL is the
/// resolved manifest), and torn down on dismiss so audio does not
/// keep playing after the sheet closes.
private struct EmbedVideoPlayer: View {
    let player: AVPlayer
    let onDone: () -> Void

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()
                VideoPlayer(player: player)
                    .ignoresSafeArea()
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") {
                        player.pause()
                        onDone()
                    }
                }
            }
        }
        .presentationDetents([.large])
    }
}

// MARK: - Full-screen image viewer

/// Tap an image to see it full screen: pinch to zoom, drag while zoomed,
/// tap anywhere (or the X) to close. Quilcast's image viewer is a swipeable
/// gallery; this is one image at a time for v1.
struct FullScreenImageView: View {
    let url: URL
    @Environment(\.dismiss) private var dismiss
    @State private var scale: CGFloat = 1
    @State private var anchorScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var anchorOffset: CGSize = .zero

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            AsyncImage(url: url) { phase in
                switch phase {
                case .success(let image):
                    image.resizable().scaledToFit()
                case .failure:
                    Image(systemName: "photo")
                        .font(.largeTitle)
                        .foregroundStyle(.white.opacity(0.6))
                case .empty:
                    ProgressView().tint(.white)
                @unknown default:
                    ProgressView().tint(.white)
                }
            }
            .scaleEffect(scale)
            .offset(offset)
            .gesture(
                MagnificationGesture()
                    .onChanged { scale = max(1, min(4, anchorScale * $0)) }
                    .onEnded { _ in
                        anchorScale = scale
                        if scale == 1 { offset = .zero; anchorOffset = .zero }
                    }
            )
            .simultaneousGesture(
                DragGesture()
                    .onChanged { value in
                        guard scale > 1 else { return }
                        offset = CGSize(
                            width: anchorOffset.width + value.translation.width,
                            height: anchorOffset.height + value.translation.height
                        )
                    }
                    .onEnded { _ in anchorOffset = offset }
            )
            .onTapGesture { dismiss() }

            // The close control floats over the picture (Glazier
            // pattern 8, Viewer): a glass circle, not a filled glyph,
            // so it stays legible over a bright image and reads as
            // part of the viewer, not a sticker on it.
            VStack {
                HStack {
                    Spacer()
                    Button { dismiss() } label: {
                        Image(systemName: "xmark")
                            .font(.title3)
                            .foregroundStyle(.white)
                            .frame(width: GlassMetrics.barHeight, height: GlassMetrics.barHeight)
                            .contentShape(.circle)
                    }
                    .glassEffect(.regular.interactive(), in: .circle)
                    .padding()
                    .accessibilityLabel("Close image")
                }
                Spacer()
            }
        }
    }
}

// MARK: - Link previews

/// A link card (Quilcast's LinkCard, iOS-native via LinkPresentation):
/// the page's OpenGraph title, image and domain, fetched on-device.
/// Falls back to a plain link row when the metadata fetch fails, so a
/// card never sits empty. Metadata is cached in memory per URL so
/// scrolling a row off and back does not refetch.
struct LinkPreviewView: View {
    let url: URL
    @State private var metadata: LPLinkMetadata?
    @State private var failed = false

    var body: some View {
        Group {
            if let metadata {
                // No fixed height: the card sizes itself to the link.
                // A YouTube video wants a tall card (thumbnail + title)
                // and a plain article wants a short one; forcing both
                // to 110pt let the video card overflow its frame and
                // draw on top of the action row and the next cast.
                // sizeThatFits in the representable measures it.
                LPLinkViewRepresentable(metadata: metadata)
            } else if failed {
                Link(destination: url) {
                    HStack(spacing: 10) {
                        Image(systemName: "link")
                            .foregroundStyle(Color.fwAccentSoft)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(url.host ?? url.absoluteString)
                                .font(.subheadline)
                                .fontWeight(.semibold)
                                .foregroundStyle(Color.fwText)
                                .lineLimit(1)
                            Text(url.absoluteString)
                                .font(.caption)
                                .foregroundStyle(Color.fwMuted)
                                .lineLimit(1)
                        }
                        Spacer()
                    }
                    .padding(12)
                }
                .buttonStyle(.plain)
            } else {
                HStack(spacing: 8) {
                    ProgressView().tint(Color.fwLime)
                    Text(url.host ?? url.absoluteString)
                        .font(.caption)
                        .foregroundStyle(Color.fwMuted)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
                .padding(.horizontal, 12)
            }
        }
        .background(Color.fwPanelSoft, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.fwLine, lineWidth: 1))
        .task { await load() }
    }

    private func load() async {
        if let cached = LinkMetadataCache.shared.metadata(for: url) {
            metadata = cached
            return
        }
        do {
            let fetched = try await LPMetadataProvider().startFetchingMetadata(for: url)
            LinkMetadataCache.shared.store(fetched, for: url)
            metadata = fetched
        } catch {
            failed = true
        }
    }
}

@MainActor
private final class LinkMetadataCache {
    static let shared = LinkMetadataCache()
    private var store: [URL: LPLinkMetadata] = [:]

    func metadata(for url: URL) -> LPLinkMetadata? { store[url] }
    func store(_ metadata: LPLinkMetadata, for url: URL) { store[url] = metadata }
}

private struct LPLinkViewRepresentable: UIViewRepresentable {
    let metadata: LPLinkMetadata

    func makeUIView(context: Context) -> LPLinkView {
        LPLinkView(metadata: metadata)
    }

    func updateUIView(_ view: LPLinkView, context: Context) {
        view.metadata = metadata
    }

    /// Ask the link view how tall it wants to be for this width, so
    /// SwiftUI gives it that height instead of a fixed one. A video
    /// link is tall (thumbnail + title); an article link is short.
    /// Without this the view overflowed its frame and overlapped the
    /// action row and the next cast. When the caller proposes a
    /// height (the embed strip forces 180 so every tile matches),
    /// respect it instead of the tall natural height: the card fills
    /// the tile and clips, rather than stretching the whole strip.
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: LPLinkView, context: Context) -> CGSize? {
        let width = proposal.width ?? uiView.bounds.width
        guard width > 0 else { return nil }
        let fitting = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        guard fitting.height > 0 else { return nil }
        let height = proposal.height.map { min($0, fitting.height) } ?? fitting.height
        return CGSize(width: width, height: height)
    }
}

// MARK: - Quoted casts

/// A quoted cast embedded in a cast: the quoted author's name and text,
/// fetched by hash, plus its first image if it has one. Tapping it opens
/// that cast's thread via onOpen. Mentions inside the quoted text are
/// tappable too (same AttributedString links as the feed).
///
/// This must NOT be a NavigationLink: it lives inside the card, and the
/// card itself is already a NavigationLink to its own thread. A nested
/// link is the reason quote reposts once rendered with no quoted cast
/// at all — the inner link swallowed the preview — so a quote looked
/// like a standalone post with no reference to what it quoted.
struct QuotedCastView: View {
    let ref: CastEmbed.CastIDRef
    let onOpen: ((Cast) -> Void)?
    @State private var quoted: Cast?
    @State private var failed = false
    @State private var retryCount = 0

    var body: some View {
        Group {
            if let quoted {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        AsyncImage(url: quoted.author.pfpURL) { image in
                            image.resizable().scaledToFill()
                        } placeholder: {
                            Color.fwPanelSoft
                        }
                        .frame(width: 20, height: 20)
                        .clipShape(Circle())
                        Text("@\(quoted.author.displayUsername)")
                            .font(.subheadline)
                            .fontWeight(.semibold)
                            .foregroundStyle(Color.fwText)
                    }
                    CastTextView(cast: quoted, font: .subheadline, textColor: .fwMuted)
                        .lineLimit(4)
                    if let imageURL = quoted.imageEmbedURLs.first {
                        AsyncImage(url: CastMedia.sizedImageURL(imageURL, variant: "w=600")) { phase in
                            switch phase {
                            case .success(let image):
                                image.resizable().scaledToFit()
                            case .failure, .empty:
                                Color.fwPanelSoft
                            @unknown default:
                                Color.fwPanelSoft
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: 160)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.fwPanelSoft, in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.fwLine, lineWidth: 1))
                .contentShape(Rectangle())
                .onTapGesture {
                    if let onOpen { onOpen(quoted) }
                }
            } else if failed {
                Button("Quoted cast did not load — tap to retry") {
                    failed = false
                    retryCount += 1
                }
                .font(.footnote)
                .foregroundStyle(Color.fwAccentSoft)
            } else {
                ProgressView()
                    .tint(Color.fwMuted)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .task(id: retryCount) {
            do {
                quoted = try await FeedService.userCast(hash: ref.hash)
            } catch {
                failed = true
            }
        }
    }
}
