import SwiftUI
import CryptoKit

// MARK: - Stickers (Quilcast's stickers.tsx + server/stickers.mjs, Telegram-style packs)
//
// Quilcast's pattern, ported to Final Whistle:
//   - A sticker is an ordinary picture embed in a cast (a URL in the
//     cast's embeds) that every Farcaster client shows as a picture;
//     this client draws it as a sticker: bare, no frame, transparency
//     kept (PNG/WebP stay as they are).
//   - Stickers live in packs. A pack is a list of sticker URLs, each
//     with a short label. Quilcast's packs live on its server, one per
//     account, signed with the Farcaster key; this app's packs live on
//     device (LocalStore) until a hosted pack service exists.
//   - A hosted pack's sticker URL follows the same shape as Quilcast's
//     (quilcast.com/st/<pack>/<hash>.webp):
//     final-whistle.app/st/<pack>/<hash>.webp. Any URL at that shape
//     renders as a sticker even if it is not in a local pack, so a
//     hosted pack works without an app update.
//   - "My stickers" is the pack the user fills by pasting image URLs.
//     Additional packs are just more StickerPack entries.

struct Sticker: Codable, Hashable {
    let url: String
    let label: String
    /// How often the user has sent this sticker, and when they last
    /// did. A pack file without these fields decodes with the
    /// defaults, so the hosted manifest (which has neither) reads
    /// fine.
    var useCount: Int = 0
    var lastUsedAt: Date? = nil
    /// The manifest's sha256 for this sticker's image, when the
    /// pack came from a manifest. ensureImages verifies a download
    /// against it. A user-added sticker has none.
    var sha256: String? = nil

    /// The hosted manifest calls the sticker's name `id`; the
    /// property stays `label` (every call site uses it), and this
    /// mapping is what the synthesized Codable reads and writes.
    /// No custom init: a custom init(from:) with extra CodingKeys
    /// cases breaks the synthesized encode(to:), which is the
    /// "does not conform to Encodable" error Xcode showed.
    enum CodingKeys: String, CodingKey {
        case url
        case label = "id"
        case useCount, lastUsedAt
        case sha256
    }

    init(url: String, label: String, useCount: Int = 0, lastUsedAt: Date? = nil, sha256: String? = nil) {
        self.url = url
        self.label = label
        self.useCount = useCount
        self.lastUsedAt = lastUsedAt
        self.sha256 = sha256
    }

    // Explicit decode: the manifest's stickers carry only url, id
    // and sha256; useCount and lastUsedAt are app-side state that a
    // pack file never has, so they decode with their defaults.
    // Written out (with encode below) instead of synthesized, so a
    // manifest that reads fine in every other JSON reader is not
    // left to a synthesis subtlety.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        url = try c.decode(String.self, forKey: .url)
        label = try c.decode(String.self, forKey: .label)
        useCount = try c.decodeIfPresent(Int.self, forKey: .useCount) ?? 0
        lastUsedAt = try c.decodeIfPresent(Date.self, forKey: .lastUsedAt)
        sha256 = try c.decodeIfPresent(String.self, forKey: .sha256)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(url, forKey: .url)
        try c.encode(label, forKey: .label)
        try c.encode(useCount, forKey: .useCount)
        try c.encodeIfPresent(lastUsedAt, forKey: .lastUsedAt)
        try c.encodeIfPresent(sha256, forKey: .sha256)
    }
}

struct StickerPack: Codable, Hashable, Identifiable {
    let id: String
    let title: String
    var stickers: [Sticker]

    /// The hosted manifest calls the pack's display name `name`;
    /// the property stays `title`, and this mapping is what the
    /// synthesized Codable reads and writes. The manifest's other
    /// top-level fields (format, version, description, author) and
    /// each sticker's extra fields (alt, mimeType, width, height,
    /// sha256, tags) are ignored by the decoder. No custom init:
    /// same Encodable breakage as Sticker (see there).
    enum CodingKeys: String, CodingKey {
        case id
        case title = "name"
        case stickers
    }

    init(id: String, title: String, stickers: [Sticker]) {
        self.id = id
        self.title = title
        self.stickers = stickers
    }

    // Explicit decode to match Sticker: id, name and stickers are
    // required; format, version, description, author and the rest
    // are not StickerPack fields and are ignored.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        stickers = try c.decode([Sticker].self, forKey: .stickers)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(title, forKey: .title)
        try c.encode(stickers, forKey: .stickers)
    }
}

/// A sticker marker carried in an image URL's fragment, the part
/// after `#`: `image.webp#sticker=v1&emoji=pack%3Aid&pack=pack&id=id`.
/// One fragment is enough; it holds several key=value fields joined
/// with `&`. The only rule is that the image URL can't already have
/// a `#` of its own. Browsers never send the fragment to the host,
/// so the provider serves the same file whatever it says — a `?query`
/// would reach the host, which might reject it or cache it as a
/// different file. The fragment names the sticker even when the
/// reader has never installed the pack, so someone else's inline
/// emoji renders as a sticker here instead of staying literal text
/// next to a bare picture.
struct StickerFragment {
    let packID: String
    let stickerID: String

    /// Parse the fragment of an image URL. Returns nil when the URL
    /// has no fragment, when `sticker` is not `v1`, or when the pack
    /// and sticker id cannot be read. `emoji` carries both as
    /// `pack:id` (percent-encoded); `pack` and `id` are the fallback
    /// when `emoji` is absent.
    static func parse(_ url: URL) -> StickerFragment? {
        guard let fragment = url.fragment, !fragment.isEmpty else { return nil }
        var fields: [String: String] = [:]
        for part in fragment.split(separator: "&") {
            guard let eq = part.firstIndex(of: "=") else { continue }
            let key = String(part[part.startIndex..<eq])
            let value = String(part[part.index(after: eq)...])
            fields[key] = value.removingPercentEncoding ?? value
        }
        guard fields["sticker"] == "v1" else { return nil }
        if let emoji = fields["emoji"], !emoji.isEmpty {
            let pieces = emoji.split(separator: ":", maxSplits: 1)
            if pieces.count == 2, !pieces[0].isEmpty, !pieces[1].isEmpty {
                return StickerFragment(packID: String(pieces[0]), stickerID: String(pieces[1]))
            }
        }
        if let pack = fields["pack"], !pack.isEmpty,
           let id = fields["id"], !id.isEmpty {
            return StickerFragment(packID: pack, stickerID: id)
        }
        return nil
    }

    /// The `#e=` compact binding key in an image URL's fragment, or
    /// nil when there is none. The key is 8 lowercase hex digits,
    /// the FNV-1a of the lowercase `pack:sticker` the image is bound
    /// to (see StickerStore.bindingKey). A malformed value simply
    /// never matches a computed key, so it is returned as-is and
    /// compared, not validated here.
    static func bindingKey(_ url: URL) -> String? {
        guard let fragment = url.fragment, !fragment.isEmpty else { return nil }
        for part in fragment.split(separator: "&") {
            guard let eq = part.firstIndex(of: "=") else { continue }
            let key = String(part[part.startIndex..<eq])
            if key == "e" {
                let value = String(part[part.index(after: eq)...])
                return value.isEmpty ? nil : value.lowercased()
            }
        }
        return nil
    }

    /// The image URL without its fragment: the canonical address of
    /// the picture, what the host actually serves and what the local
    /// image cache keys on. A fragment-marked URL and its bare form
    /// are the same image.
    static func strippingFragment(_ url: URL) -> URL {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        components.fragment = nil
        return components.url ?? url
    }
}

final class StickerStore: ObservableObject {
    /// Swift 6: a static shared instance of a non-Sendable
    /// ObservableObject is a compile error without this. The store is
    /// only ever touched from the main actor (SwiftUI views and the
    /// picker), so the opt-out is safe; it is not accessed from
    /// background tasks.
    nonisolated(unsafe) static let shared = StickerStore()

    @Published private(set) var packs: [StickerPack] = []

    private let store = LocalStore<[StickerPack]>(fileName: "sticker-packs.json")

    private init() {
        packs = (try? store.load()) ?? [StickerPack(id: "mine", title: "My stickers", stickers: [])]
        // Download the built-in pack's images in the background so
        // the stickers render from the device once they land.
        ensureImagesForAllKnownPacks()
    }

    /// The hosted-pack URL for a sticker, mirroring Quilcast's
    /// stickerUrl: final-whistle.app/st/<pack>/<hash>.webp.
    static func hostedStickerURL(pack: String, hash: String) -> String {
        "https://final-whistle.app/st/\(pack)/\(hash).webp"
    }

    // MARK: - Built-in packs (data, shipped with the app)

    /// Packs that ship with the app, not entered by the user. Each
    /// pack is a JSON file in the app bundle (banny-pack.json), so
    /// the pack is data, not code: the pack id, title, sticker names
    /// and image URLs live in the file, and adding a sticker is
    /// editing the file, not a source change. The same file is the
    /// shape a hosted pack would be fetched as later — the phone
    /// book the emoji:// resolver reads. If a bundled file fails to
    /// load, the hardcoded copy below is the fallback, so the pack
    /// never disappears from a bundling mistake.
    static let builtInPacks: [StickerPack] = {
        var packs: [StickerPack] = []
        if let url = Bundle.main.url(forResource: "banny-pack", withExtension: "json"),
           let data = try? Data(contentsOf: url),
           let pack = try? JSONDecoder().decode(StickerPack.self, from: data) {
            packs.append(pack)
        }
        // The Premier League pack: one crest per club, 20 clubs.
        // Same shape as Banny — a bundled manifest the app reads,
        // so the pack works offline once the images are cached.
        if let url = Bundle.main.url(forResource: "final-whistle-epl", withExtension: "json"),
           let data = try? Data(contentsOf: url),
           let pack = try? JSONDecoder().decode(StickerPack.self, from: data) {
            packs.append(pack)
        }
        if packs.isEmpty {
            packs = [
                StickerPack(id: "banny", title: "Banny", stickers: [
                    Sticker(url: "https://qstorage.quilibrium.com/storage-castrater/banny-pack/goal.webp", label: "goal"),
                    Sticker(url: "https://qstorage.quilibrium.com/storage-castrater/banny-pack/lfg.webp", label: "lfg"),
                    Sticker(url: "https://qstorage.quilibrium.com/storage-castrater/banny-pack/popcorn.webp", label: "popcorn"),
                    Sticker(url: "https://qstorage.quilibrium.com/storage-castrater/banny-pack/redcard.webp", label: "redcard"),
                    Sticker(url: "https://qstorage.quilibrium.com/storage-castrater/banny-pack/stoned.webp", label: "stoned"),
                    Sticker(url: "https://qstorage.quilibrium.com/storage-castrater/banny-pack/wow.webp", label: "wow"),
                ]),
            ]
        }
        return packs
    }()

    /// All packs the app knows: the user's own plus the built-ins.
    /// Rendering and shortcode resolution look here, so a built-in
    /// sticker works for a reader who never added the pack.
    /// Every pack the app knows: the user's own packs, plus the
    /// built-in packs. A pack that the user has already adopted (its
    /// id is in their packs) is listed once, from their copy — the
    /// built-in copy is not also shown, or Banny appears twice in
    /// the tray once the first sticker is sent.
    var allKnownPacks: [StickerPack] {
        let userIDs = Set(packs.map(\.id))
        return packs + Self.builtInPacks.filter { !userIDs.contains($0.id) }
    }

    /// Resolve an inline shortcode `:packid:emojiconid:` to its image
    /// URL, or nil when the pack or the sticker is unknown. The label
    /// is the sticker id inside its pack.
    func stickerURL(packID: String, stickerID: String) -> URL? {
        let packID = packID.lowercased()
        let stickerID = stickerID.lowercased()
        for pack in allKnownPacks where pack.id.lowercased() == packID {
            if let sticker = pack.stickers.first(where: { $0.label.lowercased() == stickerID }),
               let url = URL(string: sticker.url) {
                return url
            }
        }
        return nil
    }

    /// The shortcode for a sticker URL, e.g. `:banny:goal:`, or nil
    /// when the URL is in no known pack. The sender puts this in the
    /// cast text and attaches the image as an ordinary embed; the
    /// reader resolves it back to the same URL.
    func shortcode(for url: String) -> String? {
        for pack in allKnownPacks {
            if let sticker = pack.stickers.first(where: { $0.url == url }) {
                return ":\(pack.id):\(sticker.label):"
            }
        }
        return nil
    }

    /// 32-bit FNV-1a over the ASCII bytes of a string: offset basis
    /// 2166136261, prime 16777619, wrapping multiply. The Vibeshift
    /// compact binding key hashes the lowercase `pack:sticker` this
    /// way; the input charset is ASCII, so UTF-8 bytes are the ASCII
    /// bytes.
    static func fnv1a32(_ string: String) -> UInt32 {
        var hash: UInt32 = 2166136261
        for byte in string.utf8 {
            hash ^= UInt32(byte)
            hash = hash &* 16777619
        }
        return hash
    }

    /// The compact binding key for a sticker: 8 lowercase hex digits,
    /// zero-padded, the FNV-1a of the lowercase `pack:sticker`. A
    /// reader that never installed the pack can still bind an image
    /// carrying `#e=<key>` to its shortcode.
    static func bindingKey(packID: String, stickerID: String) -> String {
        String(format: "%08x", fnv1a32("\(packID.lowercased()):\(stickerID.lowercased())"))
    }

    /// The image URLs for the inline emoji shortcodes in a piece of
    /// text, in order, deduplicated. The text is the single source of
    /// truth: a sticker is attached exactly when its shortcode is in
    /// the text, so deleting the emoji from the editor (backspace)
    /// un-attaches it, and there is no second list to keep in sync.
    /// The caller caps the count to the embed budget.
    /// Each URL carries a `#e=<key>` compact binding fragment (11
    /// bytes), so a reader that never installed the pack can still
    /// bind the image to its shortcode. When appending the fragment
    /// would push the full URL over 256 UTF-8 bytes, that sticker
    /// falls back to its bare URL. Repeated shortcodes reuse one
    /// embed, keyed on the bare URL before the fragment is added.
    func stickerURLs(forShortcodesIn text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: #":([a-z0-9_][a-z0-9_-]{0,31}):([a-z0-9_][a-z0-9_-]{0,31}):"#) else { return [] }
        let nsText = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: nsText.length))
        var seen: Set<String> = []
        var out: [String] = []
        for match in matches {
            let packID = nsText.substring(with: match.range(at: 1)).lowercased()
            let emojiID = nsText.substring(with: match.range(at: 2)).lowercased()
            guard let url = stickerURL(packID: packID, stickerID: emojiID) else { continue }
            let urlString = url.absoluteString
            guard !seen.contains(urlString) else { continue }
            seen.insert(urlString)
            let key = Self.bindingKey(packID: packID, stickerID: emojiID)
            // A manifest URL has no fragment of its own; if one
            // ever did, the binding joins it as another field
            // rather than a second `#`.
            let marked = urlString.contains("#") ? urlString + "&e=" + key : urlString + "#e=" + key
            out.append(marked.utf8.count <= 256 ? marked : urlString)
        }
        return out
    }

    // MARK: - emoji:// URIs (room experiment, 2026-11-23)

    /// The emoji:// URI for a sticker: `emoji://<pack>/<name>`, e.g.
    /// `emoji://banny/goal`. It is an identifier, not a location: it
    /// names the pack and the sticker inside it, and the app resolves
    /// it through its sticker catalog to the image URL. It is short
    /// (17 bytes here, against ~70 for the https URL), it survives
    /// the files moving to a new host (only the catalog entry
    /// changes), and its two parts are exactly the shortcode's two
    /// parts, so the text and the embed match trivially. It goes in
    /// Embed field 1 as a plain string; the FIP's rule 11 only
    /// requires 1–256 bytes of UTF-8, with no scheme restriction.
    static func emojiURI(packID: String, stickerID: String) -> String {
        "emoji://\(packID.lowercased())/\(stickerID.lowercased())"
    }

    /// True when a string is an emoji:// URI (scheme `emoji`, not
    /// https). Such a string is never a link to open — it is an
    /// identifier to resolve, or to fall back from.
    static func isEmojiURI(_ string: String) -> Bool {
        string.lowercased().hasPrefix("emoji://")
    }

    /// Resolve an emoji:// URI to its image URL through the sticker
    /// catalog, or nil when the pack or the sticker is unknown to
    /// this app. A nil means the reader does not have that pack, so
    /// the shortcode in the text stays literal text instead of
    /// rendering as an image — the fallback is the shortcode, never
    /// a broken image or a link card.
    func resolveEmojiURI(_ uri: String) -> URL? {
        guard Self.isEmojiURI(uri),
              let url = URL(string: uri),
              url.scheme?.lowercased() == "emoji",
              let packID = url.host?.lowercased(),
              !packID.isEmpty else { return nil }
        // The name is the path after the leading slash, without any
        // trailing slash or query. `emoji://banny/goal` has path
        // "/goal"; `emoji://banny/goal.webp` would not match a
        // sticker id, so the extension is stripped if present.
        var name = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if let dot = name.lastIndex(of: ".") {
            name = String(name[..<dot])
        }
        guard !name.isEmpty, !name.contains("/") else { return nil }
        return stickerURL(packID: packID, stickerID: name)
    }

    /// The emoji:// URIs for the inline emoji shortcodes in a piece
    /// of text, in order, deduplicated — the parallel of
    /// stickerURLs(forShortcodesIn:), but as identifiers instead of
    /// image URLs. The room sends these as the embeds: the cast
    /// carries the short identifier on-chain, and the reader
    /// resolves it to the image through their catalog.
    func stickerEmojiURIs(forShortcodesIn text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: #":([a-z0-9_][a-z0-9_-]{0,31}):([a-z0-9_][a-z0-9_-]{0,31}):"#) else { return [] }
        let nsText = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: nsText.length))
        var seen: Set<String> = []
        var out: [String] = []
        for match in matches {
            let packID = nsText.substring(with: match.range(at: 1)).lowercased()
            let emojiID = nsText.substring(with: match.range(at: 2)).lowercased()
            guard stickerURL(packID: packID, stickerID: emojiID) != nil else { continue }
            let uri = Self.emojiURI(packID: packID, stickerID: emojiID)
            guard !seen.contains(uri) else { continue }
            seen.insert(uri)
            out.append(uri)
        }
        return out
    }

    /// Copy a built-in pack into the user's packs, so it shows in the
    /// picker and can be managed. Returns false when the pack is
    /// already added or unknown.
    @discardableResult
    func addPack(id: String) -> Bool {
        guard let pack = Self.builtInPacks.first(where: { $0.id == id }),
              !packs.contains(where: { $0.id == id })
        else { return false }
        packs.append(pack)
        try? store.save(packs)
        return true
    }

    /// Make sure the pack containing a sticker is in the user's
    /// packs, so a tap on a built-in sticker records its use. A
    /// built-in pack joins the user's packs the first time one of
    /// its stickers is sent.
    func ensurePack(for url: String) {
        for pack in Self.builtInPacks where pack.stickers.contains(where: { $0.url == url }) {
            _ = addPack(id: pack.id)
            return
        }
    }

    /// A URL is a sticker when it is in one of the packs (the user's
    /// or a built-in), when it matches the hosted-pack shape
    /// (Quilcast's stickerPack check), or when it carries a
    /// `#sticker=v1` fragment naming its pack and id — someone
    /// else's inline emoji, readable even without the pack. The
    /// comparison strips the fragment first: a client may append
    /// one (`redcard.webp#e=65f63a70`), and the fragment is never
    /// sent to the host, so the marked URL and the manifest URL are
    /// the same picture.
    func isSticker(_ url: URL) -> Bool {
        if StickerFragment.parse(url) != nil { return true }
        let string = StickerFragment.strippingFragment(url).absoluteString
        if allKnownPacks.flatMap(\.stickers).contains(where: { $0.url == string }) {
            return true
        }
        return string.range(
            of: #"^https://final-whistle\.app/st/[\w-]{8}/[0-9a-f]{24}\.webp$"#,
            options: [.regularExpression, .caseInsensitive]
        ) != nil
    }

    /// The index of "My stickers" in packs, or nil when the user
    /// has not added one yet. Looked up by id, not by position: an
    /// imported pack can land at index 0 before "My stickers"
    /// exists, and packs[0] would then be the wrong pack.
    private var myStickersIndex: Int? {
        packs.firstIndex(where: { $0.id.lowercased() == "mine" })
    }

    /// Make sure "My stickers" exists, and return its index.
    private func ensureMyStickers() -> Int {
        if let index = myStickersIndex { return index }
        packs.append(StickerPack(id: "mine", title: "My stickers", stickers: []))
        return packs.count - 1
    }

    /// Add an image URL to "My stickers" with an explicit name, the
    /// id the shortcode uses (`:mine:<label>:`). The label is the
    /// emoji's name, so it must fit the shortcode charset: a letter,
    /// digit or underscore first, then up to 31 letters, digits,
    /// underscores or dashes. Returns false when the URL is not an
    /// https link, the name is not a valid shortcode id, or the URL
    /// is already in a pack. It deliberately does NOT check the
    /// address for an image extension: the caller proves the link is
    /// an image by content type before calling here, and an image
    /// served at an extension-less URL (a Castrater public file, an
    /// image CDN) is a valid sticker.
    @discardableResult
    func addSticker(url: String, label: String) -> Bool {
        let label = label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let parsed = URL(string: url),
              parsed.scheme == "https",
              !label.isEmpty,
              label.range(of: #"^[a-z0-9_][a-z0-9_-]{0,31}$"#, options: .regularExpression) != nil,
              !packs.flatMap(\.stickers).contains(where: { $0.url == url }),
              !packs.flatMap(\.stickers).contains(where: { $0.label.lowercased() == label })
        else { return false }
        packs[ensureMyStickers()].stickers.append(Sticker(url: url, label: label))
        try? store.save(packs)
        Task { await Self.ensureImage(for: parsed) }
        return true
    }

    /// Add an image URL to "My stickers". Returns false when the URL
    /// is not an https link or is already in a pack. It deliberately
    /// does NOT check the address for an image extension: the picker
    /// proves the link is an image by content type before calling
    /// here, and an image served at an extension-less URL (a Castrater
    /// public file, an image CDN) is a valid sticker.
    @discardableResult
    func addSticker(url: String) -> Bool {
        guard let parsed = URL(string: url),
              parsed.scheme == "https",
              !packs.flatMap(\.stickers).contains(where: { $0.url == url })
        else { return false }
        let label = parsed.deletingPathExtension().lastPathComponent
        packs[ensureMyStickers()].stickers.append(Sticker(url: url, label: label.isEmpty ? "Sticker" : label))
        try? store.save(packs)
        Task { await Self.ensureImage(for: parsed) }
        return true
    }

    /// True when the URL serves an image, by content type. HEAD first
    /// (no body); some hosts don't answer HEAD, so a ranged GET is
    /// the fallback. A page URL comes back as text/html and fails.
    /// Shared by the sticker picker and the add-emoji sheet.
    static func urlIsImage(_ url: URL) async -> Bool {
        var head = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        head.httpMethod = "HEAD"
        if let (_, response) = try? await URLSession.shared.data(for: head),
           let http = response as? HTTPURLResponse,
           let mime = http.mimeType, mime.hasPrefix("image/") {
            return true
        }
        var get = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        get.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        guard let (_, response) = try? await URLSession.shared.data(for: get),
              let http = response as? HTTPURLResponse,
              let mime = http.mimeType, mime.hasPrefix("image/") else { return false }
        return true
    }

    /// Record that a sticker was sent. The picker calls this when a
    /// sticker is tapped, so the counts track what the user actually
    /// reaches for, not what they added. A built-in pack joins the
    /// user's packs first, so its stickers can carry a use count.
    func recordUse(url: String) {
        ensurePack(for: url)
        for packIndex in packs.indices {
            if let stickerIndex = packs[packIndex].stickers.firstIndex(where: { $0.url == url }) {
                packs[packIndex].stickers[stickerIndex].useCount += 1
                packs[packIndex].stickers[stickerIndex].lastUsedAt = Date()
                try? store.save(packs)
                return
            }
        }
    }

    /// The ids of the built-in packs (Banny). A built-in pack is
    /// part of the app, not something the user manages: its stickers
    /// can never be removed, and the pack itself can never be
    /// deleted. The user's installed copy of a built-in pack (added
    /// by ensurePack when a sticker is first sent) shadows the
    /// bundle copy, so removing a sticker from it would hide the
    /// sticker even though the pack is still there.
    static var builtInPackIDs: Set<String> {
        Set(builtInPacks.map { $0.id.lowercased() })
    }

    /// True when a sticker URL belongs to a built-in pack.
    static func isBuiltInSticker(url: String) -> Bool {
        builtInPacks.flatMap(\.stickers).contains(where: { $0.url == url })
    }

    // MARK: - Local sticker image store
    //
    // A pack manifest is pinned on the device at import, but the
    // images it names are still fetched from their URLs every time
    // they are shown. That leaves the pack half-pinned: if the
    // image host goes down the stickers break, and if the host
    // swaps the bytes at a URL the picture on a user's cast changes
    // meaning. So the app also downloads each pack image once,
    // verifies it against the manifest's sha256 when the manifest
    // gives one, and stores the bytes on the device. Rendering
    // prefers the stored copy and only falls back to the remote
    // URL when there is no stored copy yet. A stored image is
    // keyed by its URL, so it also covers an old cast whose embed
    // URL matches a stored one. Nothing here is a cache that can
    // be evicted: these are the pack's files, kept until the
    // sticker or pack is removed.

    /// The directory that holds stored sticker images, next to the
    /// saved pack manifests.
    private static var imageDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("app.final-whistle/sticker-images", isDirectory: true)
    }

    private static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).compactMap { String(format: "%02x", $0) }.joined()
    }

    /// The local file a remote image URL maps to. The name is the
    /// SHA-256 of the URL itself, so it is stable for a given URL
    /// and unique across packs; the extension is kept from the URL
    /// when it has one so the file still reads as an image. The
    /// fragment is stripped first: a `#sticker=v1` URL and its bare
    /// form are the same picture and share one cached file.
    private static func localFileURL(for remoteURL: URL) -> URL {
        let remoteURL = StickerFragment.strippingFragment(remoteURL)
        let name = sha256Hex(Data(remoteURL.absoluteString.utf8))
        let ext = remoteURL.pathExtension
        let fileName = ext.isEmpty ? name : name + "." + ext
        return imageDirectory.appendingPathComponent(fileName)
    }

    /// The URL to load an image from: the stored local file when
    /// the image is on the device, otherwise the remote URL.
    /// AsyncImage and URLSession both read a file URL, so callers
    /// use this result directly and need no other change. A
    /// `#sticker=v1` fragment is stripped: the fragment is metadata
    /// about the sticker, not part of the picture's address.
    static func resolvedImageURL(for url: URL) -> URL {
        let local = localFileURL(for: url)
        return FileManager.default.fileExists(atPath: local.path) ? local : StickerFragment.strippingFragment(url)
    }

    /// The URL to load an image from, for a sticker URL string.
    /// Returns nil when the string is not a URL.
    static func resolvedImageURL(for urlString: String) -> URL? {
        guard let url = URL(string: urlString) else { return nil }
        return resolvedImageURL(for: url)
    }

    /// The image bytes for a remote URL: the stored local file when
    /// it is on the device, otherwise a fetch from the remote URL.
    func imageData(for url: URL) async -> Data? {
        let local = Self.localFileURL(for: url)
        if FileManager.default.fileExists(atPath: local.path) {
            return try? Data(contentsOf: local)
        }
        guard let (data, _) = try? await URLSession.shared.data(from: url) else { return nil }
        return data
    }

    /// Verify downloaded bytes against the manifest's sha256 when
    /// one is given, then store them on the device. Returns false
    /// when the bytes do not match the manifest (the host served
    /// different bytes than the manifest describes) or the write
    /// fails; the sticker still renders from its remote URL then.
    @discardableResult
    private static func storeImage(data: Data, for remoteURL: URL, expectedSHA256: String?) -> Bool {
        if let expected = expectedSHA256,
           !expected.isEmpty,
           sha256Hex(data).lowercased() != expected.lowercased() {
            return false
        }
        do {
            try FileManager.default.createDirectory(at: imageDirectory, withIntermediateDirectories: true)
            try data.write(to: localFileURL(for: remoteURL), options: .atomic)
            return true
        } catch {
            return false
        }
    }

    /// Download and store one image by URL, when it is not
    /// already on the device. There is no manifest sha256 to verify
    /// against here (a user-added sticker), so the bytes store as
    /// they arrive; the user chose the URL.
    static func ensureImage(for url: URL) async {
        guard url.scheme == "https",
              !FileManager.default.fileExists(atPath: Self.localFileURL(for: url).path),
              let (data, _) = try? await URLSession.shared.data(from: url)
        else { return }
        _ = Self.storeImage(data: data, for: url, expectedSHA256: nil)
    }

    /// Download and store every sticker image of a pack that is
    /// not already on the device, verifying each against the
    /// manifest's sha256. Downloads run concurrently. A failed
    /// download or a hash mismatch is skipped, not fatal: that
    /// sticker keeps rendering from its remote URL.
    static func ensureImages(for pack: StickerPack) async {
        await withTaskGroup(of: Void.self) { group in
            for sticker in pack.stickers {
                guard let url = URL(string: sticker.url),
                      url.scheme == "https",
                      !FileManager.default.fileExists(atPath: Self.localFileURL(for: url).path)
                else { continue }
                group.addTask {
                    guard let (data, _) = try? await URLSession.shared.data(from: url) else { return }
                    _ = Self.storeImage(data: data, for: url, expectedSHA256: sticker.sha256)
                }
            }
        }
    }

    /// Download and store the images of every known pack (built-in
    /// and installed) that are not already on the device. Runs in
    /// the background; the tray renders from remote URLs until a
    /// local copy lands, then prefers it.
    func ensureImagesForAllKnownPacks() {
        let packs = allKnownPacks
        Task {
            for pack in packs {
                await Self.ensureImages(for: pack)
            }
        }
    }

    /// Remove a sticker from every user pack that has it, except
    /// an installed copy of a built-in pack. Removing a sticker
    /// from that copy would hide it even though the pack is still
    /// there, because the copy shadows the bundle copy by id. But
    /// a sticker the user added by hand to My stickers — even one
    /// whose URL is also a built-in sticker — is removed from My
    /// stickers; the built-in pack still shows it. The old blanket
    /// guard (refuse when the URL is a built-in sticker at all)
    /// made such a sticker stuck: it could not be removed from My
    /// stickers, and re-adding it then failed as a duplicate while
    /// the tray did not show it.
    func removeSticker(url: String) {
        for packIndex in packs.indices where !Self.builtInPackIDs.contains(packs[packIndex].id.lowercased()) {
            packs[packIndex].stickers.removeAll { $0.url == url }
        }
        try? store.save(packs)
    }

    /// Reorder "My stickers" (the pack the user curates). Called by
    /// the Manage screen's List onMove.
    func moveSticker(fromOffsets: IndexSet, toOffset: Int) {
        guard let index = myStickersIndex else { return }
        packs[index].stickers.move(fromOffsets: fromOffsets, toOffset: toOffset)
        try? store.save(packs)
    }

    /// Reorder "My stickers" by what the user actually sends: most
    /// sent first, then most recently sent. Stickers never sent keep
    /// their added order at the end.
    func sortByMostUsed() {
        guard let index = myStickersIndex else { return }
        packs[index].stickers.sort { a, b in
            if a.useCount != b.useCount { return a.useCount > b.useCount }
            switch (a.lastUsedAt, b.lastUsedAt) {
            case let (x?, y?): return x > y
            case (_?, nil): return true
            case (nil, _?): return false
            case (nil, nil): return false
            }
        }
        try? store.save(packs)
    }

    /// Remove an installed pack. packs holds only user-installed
    /// copies, so removing one just un-installs it: a built-in pack
    /// still shows from the bundle, so its stickers never disappear.
    /// There is no guard on the id, because an imported pack that
    /// shares a built-in id (the hosted Banny manifest) is the
    /// user's import and must be deletable; guarding it made that
    /// import stuck — it could not be removed, and re-importing it
    /// refreshed a pack the tray did not show.
    func removePack(id: String) {
        packs.removeAll { $0.id.lowercased() == id.lowercased() }
        try? store.save(packs)
    }

    /// Reorder the installed packs. The tray shows packs in this
    /// order, so a reorder here is a reorder there. Called by the
    /// Stickers hub's List onMove; the hub's Edit button shows the
    /// drag handles. Built-in packs the user has not adopted are
    /// not in this list, so they always follow the installed ones.
    func movePack(fromOffsets: IndexSet, toOffset: Int) {
        packs.move(fromOffsets: fromOffsets, toOffset: toOffset)
        try? store.save(packs)
    }

    /// Import a sticker pack from a hosted manifest URL (the
    /// Hypersnap sticker pack format (the spec calls it
    /// farcaster-sticker-pack). The manifest is fetched once,
    /// validated, and SAVED locally — the app then uses the saved
    /// copy, never the live URL. That is the answer to both failure
    /// modes of a third-party URL: if the URL goes down, the saved
    /// copy keeps working; if the creator changes the manifest, the
    /// user's packs do not change, because the saved copy is pinned
    /// at import and only an explicit refresh replaces it. A
    /// refresh that fails (network, bad JSON, wrong format) keeps
    /// the saved copy untouched. When a pack with the same id is
    /// already installed, the import refreshes it in place, keeping
    /// each sticker's sent counts (matched by URL). The cast's
    /// meaning is pinned a second way too: a sent cast carries the
    /// image URL in its embed, so even if a pack is refreshed to a
    /// new URL for a sticker, an old cast still shows the old
    /// picture — at worst its shortcode stops rendering inline and
    /// stays as text.
    /// A short, human-readable reason for a decode failure, so
    /// an unreadable pack names the key and the problem instead of
    /// blaming the link.
    nonisolated static func decodeReason(_ error: Error) -> String {
        guard let de = error as? DecodingError else { return "The pack file isn't valid JSON." }
        switch de {
        case .keyNotFound(let key, _):
            return "It's missing '\(key.stringValue)'."
        case .typeMismatch(let type, let ctx):
            let key = ctx.codingPath.last?.stringValue ?? "the pack"
            return "'\(key)' isn't a \(String(describing: type)) the way this app expects."
        case .valueNotFound(_, let ctx):
            let key = ctx.codingPath.last?.stringValue ?? "the pack"
            return "'\(key)' is empty."
        case .dataCorrupted(let ctx):
            return ctx.debugDescription.isEmpty ? "The pack file is damaged." : ctx.debugDescription
        @unknown default:
            return "The pack file couldn't be read."
        }
    }

    /// Fetch and validate a pack manifest without saving it, for
    /// the directory preview. Same checks as importPack (https,
    /// 128 KiB, Hypersnap format, version 1, valid id, 1-100
    /// stickers, unique ids, https sticker links); the caller saves
    /// it with importPack when the user taps Import.
    static func previewPack(from urlString: String) async throws -> StickerPack {
        let raw = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: raw), url.scheme == "https" else {
            throw PackImportError.badURL
        }
        let data: Data
        do {
            let (fetched, response) = try await URLSession.shared.data(from: url)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                throw PackImportError.fetchFailed
            }
            data = fetched
        } catch let error as PackImportError {
            throw error
        } catch {
            throw PackImportError.fetchFailed
        }
        guard data.count <= 128 * 1024 else { throw PackImportError.tooLarge }
        struct Header: Decodable { let format: String; let version: Int }
        let header: Header
        do {
            header = try JSONDecoder().decode(Header.self, from: data)
        } catch {
            throw PackImportError.notAManifest
        }
        guard header.format == "farcaster-sticker-pack" || header.format == "hypersnap-sticker-pack" else { throw PackImportError.notAManifest }
        guard header.version == 1 else { throw PackImportError.wrongVersion(header.version) }
        let pack: StickerPack
        do {
            pack = try JSONDecoder().decode(StickerPack.self, from: data)
        } catch {
            throw PackImportError.unreadablePack(decodeReason(error))
        }
        guard pack.id.range(of: #"^[a-z0-9_][a-z0-9_-]{0,31}$"#, options: .regularExpression) != nil else {
            throw PackImportError.badPackID
        }
        guard !pack.stickers.isEmpty else { throw PackImportError.emptyPack }
        guard pack.stickers.count <= 100 else { throw PackImportError.tooManyStickers }
        var seenIDs = Set<String>()
        for sticker in pack.stickers {
            let id = sticker.label.lowercased()
            guard seenIDs.insert(id).inserted else { throw PackImportError.badSticker(id) }
            guard let stickerURL = URL(string: sticker.url), stickerURL.scheme == "https" else {
                throw PackImportError.badSticker(id)
            }
        }
        return pack
    }

    @MainActor
    func importPack(from urlString: String) async throws -> StickerPack {
        let raw = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: raw), url.scheme == "https" else {
            throw PackImportError.badURL
        }
        let data: Data
        do {
            let (fetched, response) = try await URLSession.shared.data(from: url)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                throw PackImportError.fetchFailed
            }
            data = fetched
        } catch let error as PackImportError {
            throw error
        } catch {
            throw PackImportError.fetchFailed
        }
        guard data.count <= 128 * 1024 else { throw PackImportError.tooLarge }
        // The manifest's format and version are not StickerPack
        // fields, so read them from a header first.
        struct Header: Decodable { let format: String; let version: Int }
        let header: Header
        do {
            header = try JSONDecoder().decode(Header.self, from: data)
        } catch {
            throw PackImportError.notAManifest
        }
        // The spec calls the format farcaster-sticker-pack; a
        // manifest may also call it hypersnap-sticker-pack. Either
        // name is the same pack, and either imports.
        guard header.format == "farcaster-sticker-pack" || header.format == "hypersnap-sticker-pack" else { throw PackImportError.notAManifest }
        guard header.version == 1 else { throw PackImportError.wrongVersion(header.version) }
        let pack: StickerPack
        do {
            pack = try JSONDecoder().decode(StickerPack.self, from: data)
        } catch {
            throw PackImportError.unreadablePack(Self.decodeReason(error))
        }
        guard pack.id.range(of: #"^[a-z0-9_][a-z0-9_-]{0,31}$"#, options: .regularExpression) != nil else {
            throw PackImportError.badPackID
        }
        guard !pack.stickers.isEmpty else { throw PackImportError.emptyPack }
        guard pack.stickers.count <= 100 else { throw PackImportError.tooManyStickers }
        var seenIDs = Set<String>()
        for sticker in pack.stickers {
            let id = sticker.label.lowercased()
            guard seenIDs.insert(id).inserted else { throw PackImportError.badSticker(id) }
            guard let stickerURL = URL(string: sticker.url), stickerURL.scheme == "https" else {
                throw PackImportError.badSticker(id)
            }
        }
        if let index = packs.firstIndex(where: { $0.id.lowercased() == pack.id.lowercased() }) {
            var refreshed = pack
            for i in refreshed.stickers.indices {
                if let old = packs[index].stickers.first(where: { $0.url == refreshed.stickers[i].url }) {
                    refreshed.stickers[i].useCount = old.useCount
                    refreshed.stickers[i].lastUsedAt = old.lastUsedAt
                }
            }
            packs[index] = refreshed
        } else {
            packs.append(pack)
        }
        try? store.save(packs)
        // Download the pack's images in the background; the tray
        // renders from remote URLs until the local copies land.
        Task { await Self.ensureImages(for: pack) }
        return pack
    }
}

/// Import failures, in words the user can read.
enum PackImportError: LocalizedError {
    case badURL
    case fetchFailed
    case tooLarge
    case notAManifest
    case unreadablePack(String)
    case wrongVersion(Int)
    case badPackID
    case emptyPack
    case tooManyStickers
    case badSticker(String)

    var errorDescription: String? {
        switch self {
        case .badURL: return "That needs to be a full https:// link to a pack file."
        case .fetchFailed: return "Couldn't fetch that link. Check the address and try again."
        case .tooLarge: return "That pack file is too big (over 128 KiB)."
        case .notAManifest: return "That link isn't a sticker pack. It needs to be a Hypersnap sticker pack manifest."
        case .unreadablePack(let reason): return "That link is a sticker pack manifest, but the pack itself couldn't be read. \(reason)"
        case .wrongVersion(let v): return "That pack uses manifest version \(v), and this app reads version 1."
        case .badPackID: return "That pack's id isn't a valid shortcode id."
        case .emptyPack: return "That pack has no stickers in it."
        case .tooManyStickers: return "That pack has more than 100 stickers."
        case .badSticker(let id): return "Sticker '\(id)' in that pack has a bad image link."
        }
    }
}

/// A sticker as it is, with no frame (Quilcast's ui.tsx Sticker):
/// the image at its natural shape, capped at 160pt, transparency kept.
struct StickerView: View {
    let url: URL
    /// The cap on the rendered size. The feed keeps the default 96pt
    /// (a sticker post is a standalone thing there); the rooms pass
    /// 48pt, thumbnail scale for a chat line.
    var maxSize: CGFloat = 96

    var body: some View {
        AsyncImage(url: StickerStore.resolvedImageURL(for: url)) { phase in
            switch phase {
            case .success(let image):
                image.resizable().scaledToFit()
            case .failure:
                Image(systemName: "photo")
                    .foregroundStyle(Color.fwMuted)
            case .empty:
                ProgressView().tint(Color.fwLime)
            @unknown default:
                EmptyView()
            }
        }
        // IRC-scale, not a poster: 96pt is a big emoji, visible
        // without taking over the chat. 160pt filled the viewport
        // height on a sticker-only message.
        .frame(maxWidth: maxSize, maxHeight: maxSize, alignment: .leading)
    }
}

/// Add one sticker by image link. A destination inside the
/// Stickers hub, not a sheet of its own: the hub's NavigationStack
/// provides the back chevron, and a successful add pops back to
/// the hub, where the sticker shows in My stickers.
struct AddStickerView: View {
    @ObservedObject private var store = StickerStore.shared
    @Environment(\.dismiss) private var dismiss

    @State private var urlField = ""
    @State private var nameField = ""
    @State private var error: String?
    @State private var checking = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
                Text("One emoji is one picture — paste a direct link to an image file (.png, .jpg, .webp or .gif) and give it a name. It joins your stickers as :mine:your-name:.")
                    .font(.subheadline)
                    .foregroundStyle(Color.fwMuted)
                VStack(alignment: .leading, spacing: 8) {
                    Text("Image link")
                        .font(.subheadline)
                        .foregroundStyle(Color.fwText)
                    TextField("https://…", text: $urlField)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.next)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .background(Color.fwPanel, in: RoundedRectangle(cornerRadius: 12))
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text("Name")
                        .font(.subheadline)
                        .foregroundStyle(Color.fwText)
                    TextField("e.g. dance", text: $nameField)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.done)
                        .onSubmit { Task { await add() } }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .background(Color.fwPanel, in: RoundedRectangle(cornerRadius: 12))
                    Text("Letters, numbers, _ and -, starting with a letter, number or _. This is the name you type between the colons.")
                        .font(.caption)
                        .foregroundStyle(Color.fwMuted)
                }
                Button(checking ? "Checking…" : "Add emoji") { Task { await add() } }
                    .foregroundStyle(Color.fwAccent)
                    .disabled(checking || urlField.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || nameField.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if let error {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(Color.fwAccentSoft)
                }
                Spacer()
            }
            .padding(16)
            .background(Color.fwBackground)
            .navigationTitle("Add a sticker")
            .navigationBarTitleDisplayMode(.inline)
    }

    private func add() async {
        let raw = urlField.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = nameField.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let url = URL(string: raw), url.scheme == "https" else {
            error = "That needs to be a full https:// link."
            return
        }
        guard name.range(of: #"^[a-z0-9_][a-z0-9_-]{0,31}$"#, options: .regularExpression) != nil else {
            error = "That name doesn't fit. Use letters, numbers, _ and -, starting with a letter, number or _."
            return
        }
        // Fast path: a direct image link (extension or known image
        // host) needs no network check.
        if !CastMedia.isImageURL(url) {
            checking = true
            error = nil
            let isImage = await StickerStore.urlIsImage(url)
            checking = false
            guard isImage else {
                error = "That link isn't a picture. Paste a direct link to an image file — one ending in .png, .jpg, .webp or .gif — not a web page."
                return
            }
        }
        if store.addSticker(url: raw, label: name) {
            dismiss()
        } else {
            error = "That link or name is already in your stickers."
        }
    }
}

/// Manage "My stickers": delete and reorder, and one tap to sort by
/// what the user actually sends most. Reached from the picker's
/// "Manage stickers" row. The order here is the order in the picker.
/// The sticker tray: the horizontal strip of emoji a user picks
/// from when writing. One component, used by the feed composer
/// and the room composer alike, so the emoji experience is the
/// same in both. It only picks: tapping a sticker calls onPick
/// with its URL, and the caller inserts the shortcode into the
/// draft. Adding a sticker, importing a pack, and removing or
/// reordering all live in the one Stickers settings screen,
/// reached from the tray's settings button; there is no separate
/// add affordance in the tray. The tray observes the store itself,
/// so it re-renders whenever a pack or sticker changes, and it
/// owns the remove confirmation and the settings sheet, so the
/// two callers carry none of that state.
struct StickerTrayView: View {
    @ObservedObject private var store = StickerStore.shared
    @State private var showingManageStickers = false
    @State private var stickerToRemove: Sticker?
    @State private var searchText = ""

    /// Called with the tapped sticker's URL. The caller inserts
    /// its shortcode into the draft.
    var onPick: (String) -> Void

    /// Packs with their stickers, grouped by pack and filtered by
    /// the search text. A URL is shown once, in the first pack
    /// that holds it, so a sticker in two packs does not appear
    /// twice. A sticker matches the search when its name (label),
    /// its URL, or its pack's name contains the query; a pack
    /// whose name matches shows all its stickers.
    private var filteredPacks: [(pack: StickerPack, stickers: [Sticker])] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var seen = Set<String>()
        var out: [(pack: StickerPack, stickers: [Sticker])] = []
        for pack in store.allKnownPacks {
            let packMatches = query.isEmpty
                || pack.id.lowercased().contains(query)
                || pack.title.lowercased().contains(query)
            var stickers: [Sticker] = []
            for sticker in pack.stickers {
                guard seen.insert(sticker.url).inserted else { continue }
                if query.isEmpty || packMatches
                    || sticker.label.lowercased().contains(query)
                    || sticker.url.lowercased().contains(query) {
                    stickers.append(sticker)
                }
            }
            if !stickers.isEmpty { out.append((pack: pack, stickers: stickers)) }
        }
        return out
    }

    private func stickerButton(_ sticker: Sticker) -> some View {
        Button {
            onPick(sticker.url)
        } label: {
            AsyncImage(url: StickerStore.resolvedImageURL(for: sticker.url)) { phase in
                switch phase {
                case .success(let image):
                    image.resizable().scaledToFit()
                case .failure:
                    Image(systemName: "photo")
                        .foregroundStyle(Color.fwMuted)
                case .empty:
                    ProgressView().tint(Color.fwLime)
                @unknown default:
                    EmptyView()
                }
            }
            .frame(width: 56, height: 56)
        }
        .accessibilityLabel(sticker.label)
        .onLongPressGesture {
            // Built-in stickers (Banny) are part of the
            // app and can never be removed; only the
            // user's own and imported stickers offer
            // removal.
            if !StickerStore.isBuiltInSticker(url: sticker.url) {
                stickerToRemove = sticker
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            // Header: search and settings stay put at the top, so
            // the settings button is always visible no matter how
            // many stickers there are. The old single-row bar hid
            // it at the end of a long horizontal scroll.
            HStack(spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(Color.fwMuted)
                    TextField("Search stickers", text: $searchText)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(Color.fwPanel, in: RoundedRectangle(cornerRadius: 10))
                Button {
                    showingManageStickers = true
                } label: {
                    Image(systemName: "slider.horizontal.3")
                        .font(.title3)
                        .foregroundStyle(Color.fwMuted)
                        .frame(width: 44, height: 44)
                        .background(Color.fwPanel, in: Circle())
                        .overlay(Circle().stroke(Color.fwLine, lineWidth: 1))
                }
                .accessibilityLabel("Manage stickers")
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 6)
            // Multi-line, vertically scrollable: stickers are
            // grouped by pack and wrap into a grid, so a large
            // pack reads top to bottom instead of one long row.
            // A plain VStack, not a LazyVStack: the content is
            // small (tens of stickers) and a lazy stack inside
            // this ScrollView clipped the bottom row on device.
            // The tray needs a floor as well as a ceiling: the
            // composer squeezes it when the keyboard is open, and
            // a maxHeight alone lets it collapse to a clipped
            // single row. 200pt shows the header, one full row
            // and the next pack peeking in; 300pt shows Banny
            // plus the start of Premier League.
            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(filteredPacks, id: \.pack.id) { entry in
                        VStack(alignment: .leading, spacing: 8) {
                            Text("\(entry.pack.title) · \(entry.stickers.count)")
                                .font(.caption)
                                .fontWeight(.semibold)
                                .foregroundStyle(Color.fwMuted)
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 56, maximum: 56), spacing: 12)], spacing: 12) {
                                ForEach(entry.stickers, id: \.url) { sticker in
                                    stickerButton(sticker)
                                }
                            }
                        }
                    }
                    if filteredPacks.isEmpty {
                        Text("No stickers match \"\(searchText)\".")
                            .font(.subheadline)
                            .foregroundStyle(Color.fwMuted)
                            .padding(.top, 8)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            }
            .frame(minHeight: 200, maxHeight: 300)
        }
        .background(Color.fwPanelSoft)
        .sheet(isPresented: $showingManageStickers) {
            NavigationStack {
                ManageStickersView()
            }
        }
        .confirmationDialog(
            "Remove this sticker?",
            isPresented: .constant(stickerToRemove != nil),
            presenting: stickerToRemove
        ) { sticker in
            Button("Remove", role: .destructive) {
                StickerStore.shared.removeSticker(url: sticker.url)
                stickerToRemove = nil
            }
            Button("Cancel", role: .cancel) {
                stickerToRemove = nil
            }
        } message: { sticker in
            Text("\(StickerStore.shared.shortcode(for: sticker.url) ?? sticker.label) will stop appearing in the tray. Casts you already sent keep the picture.")
        }
    }
}

/// Import a sticker pack from a hosted manifest link. A
/// destination inside the Stickers hub. The manifest is fetched
/// once, validated, and saved on the device; the app then uses the
/// saved copy, never the live URL.
/// A sticker pack directory: a JSON list of packs, each with a
/// manifest link. The Vibeshift directory is the one the user
/// pointed at. A pack is previewed from its manifest before it is
/// imported, so the user sees what they are selecting.
struct StickerDirectory: Decodable {
    let packs: [DirectoryPack]

    struct DirectoryPack: Decodable, Identifiable {
        let name: String
        let manifestUrl: String
        let importUrl: String
        let format: String
        let castHash: String?

        var id: String { manifestUrl }
    }

    static let directoryURL = URL(string: "https://vibeshift.onchain.cooking/api/vibeshift/sticker-packs")!

    /// Fetch the directory's pack list. A non-2xx status or a bad
    /// body is a fetch failure, not a pack problem. The cache is
    /// bypassed on purpose: the directory is the discovery list, and
    /// a cached copy would hide new packs. Every open of Maintain
    /// Stickers (and every open of Import a pack) pulls it fresh.
    static func fetch() async throws -> [DirectoryPack] {
        var request = URLRequest(url: directoryURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw PackImportError.fetchFailed
        }
        return try JSONDecoder().decode(StickerDirectory.self, from: data).packs
    }
}

/// A pack preview: the manifest fetched and shown before import, so
/// the user knows what they are selecting. Tapping Import saves it
/// with the same importPack the manual link uses.
struct PackPreviewView: View {
    @ObservedObject private var store = StickerStore.shared

    let entry: StickerDirectory.DirectoryPack

    @State private var pack: StickerPack?
    @State private var loadError: String?
    @State private var importing = false
    @State private var importMessage: String?

    var body: some View {
        Group {
            if let pack {
                List {
                    Section {
                        ForEach(pack.stickers, id: \.url) { sticker in
                            HStack(spacing: 12) {
                                if let url = URL(string: sticker.url) {
                                    AsyncImage(url: StickerStore.resolvedImageURL(for: url)) { phase in
                                        if let image = phase.image {
                                            image.resizable().scaledToFit().frame(width: 48, height: 48)
                                        } else {
                                            Color.fwPanelSoft.frame(width: 48, height: 48).clipShape(RoundedRectangle(cornerRadius: 8))
                                        }
                                    }
                                }
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(sticker.label).font(.subheadline)
                                    Text(sticker.url).font(.caption).foregroundStyle(Color.fwMuted).lineLimit(1)
                                }
                            }
                        }
                    } header: {
                        Text("\(pack.title) · \(pack.stickers.count) stickers")
                    } footer: {
                        Text("From \(entry.manifestUrl)")
                    }
                    Section {
                        Button(importing ? "Importing…" : "Import this pack") { Task { await importPack() } }
                            .foregroundStyle(Color.fwAccent)
                            .disabled(importing)
                        if let importMessage {
                            Text(importMessage)
                                .font(.caption)
                                .foregroundStyle(Color.fwAccentSoft)
                        }
                    }
                }
            } else if let loadError {
                VStack(spacing: 12) {
                    Text(entry.name).font(.headline)
                    Text(loadError).font(.subheadline).foregroundStyle(Color.fwMuted).multilineTextAlignment(.center)
                }
                .padding()
            } else {
                ProgressView("Loading \(entry.name)…")
            }
        }
        .scrollContentBackground(.hidden)
        .background(Color.fwBackground)
        .navigationTitle(entry.name)
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
    }

    private func load() async {
        do {
            pack = try await StickerStore.previewPack(from: entry.manifestUrl)
        } catch {
            loadError = error.localizedDescription
        }
    }

    private func importPack() async {
        importing = true
        importMessage = nil
        do {
            let saved = try await store.importPack(from: entry.manifestUrl)
            importMessage = "Added \(saved.title) (\(saved.stickers.count) stickers)."
        } catch {
            importMessage = error.localizedDescription
        }
        importing = false
    }
}

struct ImportPackView: View {
    @ObservedObject private var store = StickerStore.shared

    @State private var packURL = ""
    @State private var packMessage: String?
    @State private var importing = false
    @State private var directoryPacks: [StickerDirectory.DirectoryPack]?
    @State private var directoryError: String?

    var body: some View {
        List {
            Section {
                if let directoryPacks {
                    if directoryPacks.isEmpty {
                        Text("No packs in the directory right now.")
                            .foregroundStyle(Color.fwMuted)
                    } else {
                        ForEach(directoryPacks) { entry in
                            NavigationLink(destination: PackPreviewView(entry: entry)) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(entry.name)
                                    Text(entry.format)
                                        .font(.caption)
                                        .foregroundStyle(Color.fwMuted)
                                }
                            }
                        }
                    }
                } else if let directoryError {
                    Text(directoryError)
                        .font(.caption)
                        .foregroundStyle(Color.fwMuted)
                } else {
                    ProgressView("Loading packs…")
                }
            } header: {
                Text("Browse packs")
            } footer: {
                Text("Packs from the directory. Tap one to preview its stickers, then import it if you want it.")
            }
            Section {
                TextField("Paste a pack link", text: $packURL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .onSubmit { Task { await importPack() } }
                Button(importing ? "Importing…" : "Import pack") { Task { await importPack() } }
                    .foregroundStyle(Color.fwAccent)
                    .disabled(importing || packURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if let packMessage {
                    Text(packMessage)
                        .font(.caption)
                        .foregroundStyle(Color.fwAccentSoft)
                }
            } header: {
                Text("Or import by link")
            } footer: {
                Text("Paste the link to a Hypersnap sticker pack manifest (.json). The pack is saved on this device, so it keeps working if the link goes down, and it never changes unless you import it again.")
            }
        }
        .scrollContentBackground(.hidden)
        .background(Color.fwBackground)
        .navigationTitle("Import a pack")
        .navigationBarTitleDisplayMode(.inline)
        .task { await loadDirectory() }
    }

    private func loadDirectory() async {
        do {
            directoryPacks = try await StickerDirectory.fetch()
        } catch {
            directoryError = "Couldn't load the directory. You can still import a pack by link below."
        }
    }

    private func importPack() async {
        let raw = packURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return }
        importing = true
        packMessage = nil
        do {
            let pack = try await store.importPack(from: raw)
            packURL = ""
            packMessage = "Added \(pack.title) (\(pack.stickers.count) stickers)."
        } catch {
            packMessage = error.localizedDescription
        }
        importing = false
    }
}

/// One pack's stickers. A destination inside the Stickers hub. A
/// built-in pack is view-only: its stickers can never be removed.
/// My stickers can be reordered and sorted by most used; any user
/// pack's stickers can be swiped away.
struct StickerPackDetailView: View {
    @ObservedObject private var store = StickerStore.shared
    let packID: String

    private var pack: StickerPack? {
        store.allKnownPacks.first { $0.id.lowercased() == packID.lowercased() }
    }
    private var isBuiltIn: Bool {
        StickerStore.builtInPackIDs.contains(packID.lowercased())
    }
    private var isMine: Bool { packID.lowercased() == "mine" }
    private var canEdit: Bool {
        !isBuiltIn && pack != nil && !(pack?.stickers.isEmpty ?? true)
    }

    var body: some View {
        List {
            if let pack {
                if pack.stickers.isEmpty {
                    Text("No stickers yet.")
                        .foregroundStyle(Color.fwMuted)
                } else {
                    ForEach(pack.stickers, id: \.url) { sticker in
                        HStack(spacing: 12) {
                            AsyncImage(url: StickerStore.resolvedImageURL(for: sticker.url)) { phase in
                                switch phase {
                                case .success(let image):
                                    image.resizable().scaledToFit()
                                case .failure:
                                    Image(systemName: "photo")
                                        .foregroundStyle(Color.fwMuted)
                                case .empty:
                                    ProgressView().tint(Color.fwLime)
                                @unknown default:
                                    EmptyView()
                                }
                            }
                            .frame(width: 48, height: 48)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(sticker.label)
                                    .font(.subheadline)
                                    .foregroundStyle(Color.fwText)
                                if sticker.useCount > 0 {
                                    Text("Sent \(sticker.useCount) time\(sticker.useCount == 1 ? "" : "s")")
                                        .font(.caption)
                                        .foregroundStyle(Color.fwMuted)
                                } else {
                                    Text("Not sent yet")
                                        .font(.caption)
                                        .foregroundStyle(Color.fwMuted)
                                }
                            }
                        }
                        .deleteDisabled(isBuiltIn)
                        .moveDisabled(!isMine)
                    }
                    .onDelete { offsets in
                        guard !isBuiltIn else { return }
                        let urls = offsets.map { pack.stickers[$0].url }
                        for url in urls {
                            store.removeSticker(url: url)
                        }
                    }
                    .onMove { from, to in
                        guard isMine else { return }
                        store.moveSticker(fromOffsets: from, toOffset: to)
                    }
                }
                if isMine {
                    Section {
                        Button("Sort by most used") {
                            store.sortByMostUsed()
                        }
                    } footer: {
                        Text("Puts the stickers you send most at the top.")
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(Color.fwBackground)
        .navigationTitle(pack?.title ?? "Pack")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if canEdit {
                ToolbarItem(placement: .primaryAction) {
                    EditButton()
                }
            }
        }
    }
}

/// The Stickers settings hub. One screen for the whole sticker
/// lifecycle — the tray only picks, everything else lives here.
/// Progressive disclosure, like the Account panel: the hub shows
/// the packs you have and two ways to add more, and each row opens
/// a focused screen. Nothing is an inline form on the hub itself.
/// Tap a pack to see its stickers (remove, and reorder for My
/// stickers); Add a sticker pastes one image link; Import a pack
/// pastes a manifest link.
struct ManageStickersView: View {
    @ObservedObject private var store = StickerStore.shared
    @Environment(\.dismiss) private var dismiss

    /// The directory, pulled fresh every time this hub opens, so a
    /// pack listed since the last visit shows up below. Installed
    /// packs are kept on the device and are not re-fetched: the
    /// directory is only for discovering new ones.
    @State private var directoryPacks: [StickerDirectory.DirectoryPack]?
    @State private var directoryError: String?

    /// The packs the user installed (their copies, including an
    /// adopted built-in). Removing one just un-installs it.
    private var installedPacks: [StickerPack] { store.packs }

    /// Built-in packs the user has not adopted. They are always
    /// available from the app, and they are view-only here.
    private var unadoptedBuiltIns: [StickerPack] {
        let ids = Set(store.packs.map { $0.id.lowercased() })
        return StickerStore.builtInPacks.filter { !ids.contains($0.id.lowercased()) }
    }

    /// Directory packs the user has not installed yet, so they show
    /// up here for consideration. Matched by name: the directory
    /// carries names, not pack ids, and the manifest name becomes
    /// the installed pack's title. Names are normalized (lowercase,
    /// curly quotes straightened, punctuation dropped) because the
    /// directory and the manifest disagree on the apostrophe in
    /// "Njal's Sticker Pack".
    private var addableDirectoryPacks: [StickerDirectory.DirectoryPack] {
        guard let directoryPacks else { return [] }
        let installed = Set(store.packs.map { Self.normalizedName($0.title) })
        return directoryPacks.filter { !installed.contains(Self.normalizedName($0.name)) }
    }

    private static func normalizedName(_ name: String) -> String {
        let straightened = name
            .replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: "‘", with: "'")
            .replacingOccurrences(of: "“", with: "\"")
            .replacingOccurrences(of: "”", with: "\"")
        return straightened.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    var body: some View {
        List {
            Section {
                if installedPacks.isEmpty && unadoptedBuiltIns.isEmpty {
                    Text("No packs yet. Import one below, or add a sticker.")
                        .foregroundStyle(Color.fwMuted)
                } else {
                    ForEach(installedPacks, id: \.id) { pack in
                        NavigationLink {
                            StickerPackDetailView(packID: pack.id)
                        } label: {
                            packRow(pack)
                        }
                    }
                    .onDelete { offsets in
                        let ids = offsets.map { installedPacks[$0].id }
                        for id in ids {
                            store.removePack(id: id)
                        }
                    }
                    .onMove { from, to in
                        store.movePack(fromOffsets: from, toOffset: to)
                    }
                    ForEach(unadoptedBuiltIns, id: \.id) { pack in
                        NavigationLink {
                            StickerPackDetailView(packID: pack.id)
                        } label: {
                            packRow(pack)
                        }
                    }
                }
            } header: {
                Text("Your packs")
            }

            // Packs to add from the directory, pulled fresh every
            // time this hub opens. Installed packs are not listed
            // here: they are already above, kept on the device.
            // Tap one to preview its stickers, then import it if
            // you want it.
            if !addableDirectoryPacks.isEmpty {
                Section {
                    ForEach(addableDirectoryPacks) { entry in
                        NavigationLink(destination: PackPreviewView(entry: entry)) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.name)
                                Text(entry.format)
                                    .font(.caption)
                                    .foregroundStyle(Color.fwMuted)
                            }
                        }
                    }
                } header: {
                    Text("Add packs")
                }
            } else if directoryPacks == nil && directoryError == nil {
                Section {
                    ProgressView("Checking the directory…")
                } header: {
                    Text("Add packs")
                }
            }

            Section {
                NavigationLink {
                    AddStickerView()
                } label: {
                    Label("Add a sticker", systemImage: "plus")
                }
                NavigationLink {
                    ImportPackView()
                } label: {
                    Label("Import a pack", systemImage: "square.and.arrow.down")
                }
            } header: {
                Text("Add by link")
            }
        }
        .scrollContentBackground(.hidden)
        .background(Color.fwBackground)
        .navigationTitle("Stickers")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Done") { dismiss() }
            }
            // Reorder the installed packs: the drag handles appear
            // in edit mode. Only shown when there are two or more
            // installed packs to order; with one there is nothing
            // to reorder, and swipe-to-delete already covers removal.
            if installedPacks.count > 1 {
                ToolbarItem(placement: .primaryAction) {
                    EditButton()
                }
            }
        }
        // The directory is pulled fresh every time this hub opens,
        // so a pack listed since the last visit shows up under New
        // packs. A failed fetch just hides that section; Import a
        // pack still works by link.
        .task { await loadDirectory() }
    }

    private func loadDirectory() async {
        do {
            directoryPacks = try await StickerDirectory.fetch()
        } catch {
            directoryError = "Couldn't load the directory."
        }
    }

    private func packRow(_ pack: StickerPack) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(pack.title)
                    .font(.subheadline)
                    .foregroundStyle(Color.fwText)
                Text("\(pack.stickers.count) sticker\(pack.stickers.count == 1 ? "" : "s")")
                    .font(.caption)
                    .foregroundStyle(Color.fwMuted)
            }
            Spacer()
            if StickerStore.builtInPackIDs.contains(pack.id.lowercased()) {
                Text("Built-in")
                    .font(.caption)
                    .foregroundStyle(Color.fwMuted)
            } else if pack.id.lowercased() == "mine" {
                Text("Yours")
                    .font(.caption)
                    .foregroundStyle(Color.fwMuted)
            }
        }
    }
}
