import Foundation
import SwiftUI

// MARK: - Cast text with mentions put back (Quilcast shared.ts castText)

/// A cast's display text, split into pieces: plain text, an @mention, a
/// /channel, or a bare link. Hypersnap leaves mentions OUT of `text` and
/// gives their UTF-8 byte offsets instead (mentioned_profiles +
/// mentioned_profiles_ranges, zero-width ranges = insertion points), so
/// the raw text reads broken — "today is  birthday" — until the names
/// are spliced back in at their offsets. Channels work the same way.
/// Links are detected in the plain pieces (NSDataDetector), so a URL
/// pasted in the text is tappable without being a separate embed.
enum CastTextSegment: Hashable {
    case text(String)
    case mention(fid: FID, username: String)
    case channel(name: String)
    case link(url: URL, display: String)
    /// An inline emoji: `:packid:emojiconid:` in the text whose image
    /// is one of this cast's embeds, or a Markdown image notation
    /// `![alt](url)` whose image renders inline. Client-side only
    /// (no protocol change): the shortcode resolves to its image by
    /// an `#e=` compact key, a `#sticker=v1` fragment on the embed,
    /// by the sticker catalog, or by positional pairing when there
    /// is one image per code. It only renders inline when the
    /// resolved URL is actually attached to this cast. Otherwise it
    /// stays literal text.
    case emoji(url: URL, alt: String)
}

/// A `:packid:emojiconid:` shortcode in the text. Pack and sticker ids
/// use the FIP label charset: `[a-z0-9_][a-z0-9_-]{0,31}`.
private let shortcodePattern = #":([a-z0-9_][a-z0-9_-]{0,31}):([a-z0-9_][a-z0-9_-]{0,31}):"#

extension Cast {
    /// The shortcodes in this cast's text that resolve to an image
    /// embed actually attached to the cast. Each entry is the
    /// shortcode's range in the raw text plus the resolved image URL.
    /// A shortcode with no matching embed is literal text, not emoji.
    /// Resolution, in order: an `#e=` compact key on an embed, the
    /// FNV-1a of the shortcode's lowercase `pack:sticker`; a
    /// `#sticker=v1` fragment on an embed naming this pack and id;
    /// the sticker catalog resolving the shortcode to an embed URL;
    /// and, when the pack is not installed and no fragment names it,
    /// positional pairing — the codes pair with the sticker images
    /// in order when there is one image per code. A shortcode whose
    /// pack IS installed but whose image is not attached stays
    /// literal text; it is not positionally paired with some other
    /// picture.
    var inlineEmojiMatches: [(range: Range<String.Index>, url: URL)] {
        // A shortcode inside a rendering Markdown image notation's
        // alt label belongs to the notation, not to the text: the
        // segment pipeline consumes the notation first, so the
        // shortcode never renders on its own. Dropping it here keeps
        // the consumed list and the strip from double-counting it,
        // and keeps the strip's back-to-front removal from cutting
        // overlapping ranges.
        let notationRanges = markdownImageMatches.map(\.range)
        return Self.resolveInlineEmoji(in: text, embeds: imageEmbedURLs).filter { match in
            !notationRanges.contains { $0.contains(match.range.lowerBound) }
        }
    }

    /// The shortcodes that resolve by an explicit binding only: an
    /// `#e=` key, a `#sticker=v1` fragment, or the sticker catalog.
    /// Positional pairing is excluded — order alone is not evidence
    /// an image is a sticker, so it must not qualify a reply for the
    /// sticker-only reaction strip.
    var explicitInlineEmojiMatches: [(range: Range<String.Index>, url: URL)] {
        let notationRanges = markdownImageMatches.map(\.range)
        return Self.resolveInlineEmoji(in: text, embeds: imageEmbedURLs, allowPositional: false).filter { match in
            !notationRanges.contains { $0.contains(match.range.lowerBound) }
        }
    }

    /// Resolve `:packid:emojiconid:` shortcodes in a piece of text
    /// against this cast's image embeds. Shared by
    /// `inlineEmojiMatches` (the full text) and `emojify` (a
    /// plain-text piece). Returns the matches in text order.
    /// `allowPositional` keeps the positional fallback; pass false
    /// for matches that must be explicit (fragment, `#e=` key, or
    /// catalog), with no inference from embed order.
    private static func resolveInlineEmoji(in text: String, embeds: [URL], allowPositional: Bool = true) -> [(range: Range<String.Index>, url: URL)] {
        guard let regex = try? NSRegularExpression(pattern: shortcodePattern),
              !embeds.isEmpty
        else { return [] }
        let nsText = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: nsText.length))
        struct Code {
            let packID: String
            let stickerID: String
            let range: Range<String.Index>
        }
        var codes: [Code] = []
        for match in matches {
            guard match.numberOfRanges == 3,
                  let packRange = Range(match.range(at: 1), in: text),
                  let stickerRange = Range(match.range(at: 2), in: text),
                  let fullRange = Range(match.range, in: text)
            else { continue }
            codes.append(Code(packID: String(text[packRange]), stickerID: String(text[stickerRange]), range: fullRange))
        }
        guard !codes.isEmpty else { return [] }
        // Compact binding keys, precomputed: a key that names more
        // than one distinct shortcode in the text is ambiguous and
        // is ignored, so a hash collision (or a reused key) never
        // binds the wrong sticker.
        var keyCodes: [String: Set<String>] = [:]
        for code in codes {
            let key = StickerStore.bindingKey(packID: code.packID, stickerID: code.stickerID)
            keyCodes[key, default: []].insert("\(code.packID.lowercased()):\(code.stickerID.lowercased())")
        }
        var out: [(range: Range<String.Index>, url: URL)] = []
        var claimedEmbeds = Set<URL>()
        var unmatched: [Code] = []
        for code in codes {
            // Compact binding: an embed whose `#e=` key is the
            // FNV-1a of this shortcode's lowercase `pack:sticker`.
            // First, before the `#sticker=v1` fragment, so an
            // explicit key wins regardless of embed order. Works
            // even when the pack is not installed.
            let myKey = StickerStore.bindingKey(packID: code.packID, stickerID: code.stickerID)
            if keyCodes[myKey]?.count == 1,
               let embed = embeds.first(where: { StickerFragment.bindingKey($0) == myKey && !claimedEmbeds.contains($0) }) {
                out.append((range: code.range, url: embed))
                claimedEmbeds.insert(embed)
                continue
            }
            // Fragment: an embed whose `#sticker=v1` names this pack
            // and id. Works even when the pack is not installed.
            if let embed = embeds.first(where: { embed in
                guard let frag = StickerFragment.parse(embed) else { return false }
                return frag.packID.lowercased() == code.packID.lowercased()
                    && frag.stickerID.lowercased() == code.stickerID.lowercased()
            }) {
                out.append((range: code.range, url: embed))
                claimedEmbeds.insert(embed)
                continue
            }
            // Catalog: the pack resolves the shortcode to an embed URL.
            if let url = StickerStore.shared.stickerURL(packID: code.packID, stickerID: code.stickerID) {
                // The match strips the fragment: a client may append
                // one to the embed (`redcard.webp#e=65f63a70`), and the
                // fragment is never sent to the host, so the marked URL
                // and the manifest URL are the same picture. The match
                // returns the embed as attached (fragment and all), so
                // the consumed list still lines up with the cast's embeds.
                if let embed = embeds.first(where: { StickerFragment.strippingFragment($0) == url }) {
                    out.append((range: code.range, url: embed))
                    claimedEmbeds.insert(embed)
                }
                // The pack is installed: whether or not its image is
                // attached, the shortcode is decided here. If the image
                // is not attached the sender did not send this sticker,
                // so it stays literal text and is never positionally
                // paired with another picture.
                continue
            }
            // Pack not installed, no fragment names it: a candidate
            // for positional pairing.
            unmatched.append(code)
        }
        // Positional: the codes that could not be resolved pair with
        // the embeds nobody claimed, in order, when there is one
        // image per code. Skipped when only explicit matches count:
        // order alone is not evidence an image is a sticker.
        if allowPositional && !unmatched.isEmpty {
            let freeEmbeds = embeds.filter { !claimedEmbeds.contains($0) }
            if freeEmbeds.count == unmatched.count {
                for (code, embed) in zip(unmatched, freeEmbeds) {
                    out.append((range: code.range, url: embed))
                }
            }
        }
        return out.sorted { $0.range.lowerBound < $1.range.lowerBound }
    }

    /// The Markdown image notations `![alt](url)` in this cast's
    /// text that render inline as stickers. Each entry is the
    /// notation's range in the raw text, the image URL (the embed's
    /// URL when the notation's URL names an embed, so the consumed
    /// list lines up with the cast's embeds), and the alt label —
    /// "Sticker" when the notation's alt is empty.
    var markdownImageMatches: [(range: Range<String.Index>, url: URL, alt: String)] {
        Self.resolveMarkdownImages(in: text, embeds: imageEmbedURLs)
    }

    /// The Markdown image notations `![alt](url)` in a piece of text
    /// that render inline as stickers, in order. A notation renders
    /// when its URL is a public HTTPS WebP/PNG/GIF image. At most 4
    /// distinct URLs render per string; a repeated URL renders once,
    /// at its first occurrence. Backslash-escaped notation and
    /// notation with an unsupported URL are not returned — they stay
    /// literal text. The returned URL is the matching embed's URL
    /// when the notation's URL names an embed (compared with the
    /// fragment stripped), so the consumed list lines up with the
    /// cast's embeds; otherwise it is the notation's own URL, and
    /// the image still renders as a fallback.
    private static func resolveMarkdownImages(in text: String, embeds: [URL]) -> [(range: Range<String.Index>, url: URL, alt: String)] {
        guard let regex = try? NSRegularExpression(pattern: #"!\[([^\]\n]{0,200})\]\(([^)\s]+)\)"#) else { return [] }
        let nsText = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: nsText.length))
        var out: [(range: Range<String.Index>, url: URL, alt: String)] = []
        var seenURLs = Set<URL>()
        for match in matches {
            guard match.numberOfRanges == 3,
                  let fullRange = Range(match.range, in: text),
                  let altRange = Range(match.range(at: 1), in: text),
                  let urlRange = Range(match.range(at: 2), in: text)
            else { continue }
            // Backslash-escaped: an odd run of backslashes
            // immediately before the `!` means the notation is
            // literal text, not an image.
            let backslashes = text[..<fullRange.lowerBound].reversed().prefix(while: { $0 == "\\" }).count
            if backslashes % 2 == 1 { continue }
            let raw = String(text[urlRange])
            guard let url = URL(string: raw),
                  url.scheme?.lowercased() == "https",
                  ["webp", "png", "gif"].contains(url.pathExtension.lowercased())
            else { continue }
            // A repeated URL renders once, at its first occurrence;
            // at most 4 distinct URLs render. Compared with the
            // fragment stripped: the same picture with a different
            // binding fragment is still the same picture.
            let bare = StickerFragment.strippingFragment(url)
            if seenURLs.contains(bare) { continue }
            if seenURLs.count >= 4 { continue }
            seenURLs.insert(bare)
            let alt = String(text[altRange])
            let embedURL = embeds.first(where: { StickerFragment.strippingFragment($0) == bare }) ?? url
            out.append((range: fullRange, url: embedURL, alt: alt.isEmpty ? "Sticker" : alt))
        }
        return out
    }

    /// The embed URLs consumed by inline emoji in this cast, plus
    /// the URLs of inline Markdown images. The embeds view skips
    /// these so a matched image is not also shown as a block below
    /// the text.
    var consumedInlineEmojiURLs: [URL] {
        inlineEmojiMatches.map(\.url) + markdownImageMatches.map(\.url)
    }

    /// True when the text is nothing but 1–3 inline emoji shortcodes
    /// (plus whitespace), all resolved to embeds. Per the FIP, those
    /// render large, at sticker size, instead of at line height.
    /// Four or more shortcodes render inline.
    var isShortcodeOnlyEmojiMessage: Bool {
        let matches = inlineEmojiMatches
        guard (1...3).contains(matches.count) else { return false }
        var remainder = text
        // The match ranges point into the original text. Replacing
        // front to back shifts the string, so the second range lands
        // past the end of the shortened remainder and the app
        // crashes (EXC_BAD_ACCESS) on any cast with two inline
        // emoji. Replacing back to front keeps every earlier range
        // valid, because each cut only moves text after it.
        for match in matches.reversed() {
            remainder = remainder.replacingCharacters(in: match.range, with: "")
        }
        return remainder.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// True when this cast is a sticker-only reply: its text is
    /// nothing but sticker shortcodes (explicitly bound) and/or
    /// Markdown image notation (plus whitespace), or empty, and
    /// every image embed is a known sticker or an explicit notation
    /// target. Such replies compact into a reaction strip under
    /// their parent. A reply with other text, quotes, videos, link
    /// embeds, unknown images, or children stays a normal reply.
    /// This is presentation only; the reply remains an ordinary cast.
    var isStickerOnlyReply: Bool {
        guard (directReplies ?? []).isEmpty,
              quotedCasts.isEmpty,
              videoEmbedURLs.isEmpty,
              linkEmbedURLs.isEmpty
        else { return false }
        let explicit = explicitInlineEmojiMatches
        let notations = markdownImageMatches
        // The text must be only stickers and whitespace.
        var remainder = text
        let ranges = (explicit.map(\.range) + notations.map(\.range))
            .sorted { $0.lowerBound > $1.lowerBound }
        for range in ranges {
            remainder = remainder.replacingCharacters(in: range, with: "")
        }
        guard remainder.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        // At least one sticker: a resolved shortcode, a notation,
        // or (for an empty-text reply) a sticker embed.
        guard !explicit.isEmpty || !notations.isEmpty || !imageEmbedURLs.isEmpty else { return false }
        // Every image embed is a known sticker, an explicitly
        // bound image, or an explicit notation target.
        let notationURLs = Set(notations.map { StickerFragment.strippingFragment($0.url) })
        for embed in imageEmbedURLs {
            if StickerStore.shared.isSticker(embed) { continue }
            if StickerFragment.bindingKey(embed) != nil { continue }
            if notationURLs.contains(StickerFragment.strippingFragment(embed)) { continue }
            return false
        }
        return true
    }

    /// The sticker images a sticker-only reply carries, in order,
    /// with a label for each. Empty when this is not a
    /// sticker-only reply. Shortcodes and notations in text order,
    /// deduplicated by image; an empty-text reply contributes its
    /// sticker embeds.
    var stickerOnlyReplyStickers: [(url: URL, label: String)] {
        guard isStickerOnlyReply else { return [] }
        var out: [(url: URL, label: String)] = []
        var seen = Set<URL>()
        func add(_ url: URL, _ label: String) {
            let bare = StickerFragment.strippingFragment(url)
            guard !seen.contains(bare) else { return }
            seen.insert(bare)
            out.append((url: url, label: label))
        }
        var items: [(range: Range<String.Index>, url: URL, label: String)] = []
        for match in explicitInlineEmojiMatches {
            items.append((range: match.range, url: match.url, label: String(text[match.range])))
        }
        for match in markdownImageMatches {
            items.append((range: match.range, url: match.url, label: match.alt))
        }
        for item in items.sorted(by: { $0.range.lowerBound < $1.range.lowerBound }) {
            add(item.url, item.label)
        }
        if out.isEmpty {
            for embed in imageEmbedURLs
            where StickerStore.shared.isSticker(embed) || StickerFragment.bindingKey(embed) != nil {
                add(embed, "Sticker")
            }
        }
        return out
    }
}

extension Cast {
    /// The cast's text as it reads, with @mentions and /channels spliced
    /// back in at their byte offsets and bare links split out. Built on
    /// UTF-8 bytes, exactly like Quilcast's castText (TextEncoder /
    /// TextDecoder): String indices would silently misplace a mention
    /// after any multi-byte character.
    var textSegments: [CastTextSegment] {
        let bytes = [UInt8](text.utf8)
        struct Insertion {
            let offset: Int
            let end: Int // bytes the insertion replaces; == offset for a pure insertion
            let segment: CastTextSegment
            let order: Int
        }
        var insertions: [Insertion] = []
        for (i, range) in mentionedProfilesRanges.enumerated() {
            guard i < mentionedProfiles.count,
                  let username = mentionedProfiles[i].username, !username.isEmpty
            else { continue }
            let start = max(0, range.start)
            guard start <= bytes.count else { continue }
            let end = max(start, min(range.end, bytes.count))
            insertions.append(Insertion(
                offset: start, end: end,
                segment: .mention(fid: mentionedProfiles[i].fid, username: username),
                order: insertions.count
            ))
        }
        for (i, range) in mentionedChannelsRanges.enumerated() {
            guard i < mentionedChannels.count,
                  let name = mentionedChannels[i].name ?? mentionedChannels[i].id, !name.isEmpty
            else { continue }
            let start = max(0, range.start)
            guard start <= bytes.count else { continue }
            let end = max(start, min(range.end, bytes.count))
            insertions.append(Insertion(
                offset: start, end: end,
                segment: .channel(name: name),
                order: insertions.count
            ))
        }
        insertions.sort { ($0.offset, $0.order) < ($1.offset, $1.order) }

        var pieces: [CastTextSegment] = []
        var cursor = 0
        for insertion in insertions {
            if insertion.offset > cursor {
                let run = bytes[cursor..<insertion.offset]
                if !run.isEmpty { pieces.append(.text(String(decoding: run, as: UTF8.self))) }
            }
            pieces.append(insertion.segment)
            cursor = max(cursor, insertion.end)
        }
        if cursor < bytes.count {
            pieces.append(.text(String(decoding: bytes[cursor...], as: UTF8.self)))
        }
        return pieces.flatMap { piece -> [CastTextSegment] in
            guard case .text(let string) = piece else { return [piece] }
            return Self.markdownImage(string, embeds: imageEmbedURLs)
        }.flatMap { piece -> [CastTextSegment] in
            guard case .text(let string) = piece else { return [piece] }
            return Self.markdownLinkify(string)
        }.flatMap { piece -> [CastTextSegment] in
            guard case .text(let string) = piece else { return [piece] }
            return Self.linkify(string)
        }.flatMap { piece -> [CastTextSegment] in
            guard case .text(let string) = piece else { return [piece] }
            return Self.emojify(string, embeds: imageEmbedURLs)
        }
    }

    /// Split a plain-text piece on Markdown image notation
    /// `![alt](url)`. A notation becomes an emoji segment when its
    /// URL is a public HTTPS WebP/PNG/GIF image (see
    /// `resolveMarkdownImages`); anything else stays literal text.
    /// Runs before markdownLinkify, so the `!` prefix is consumed
    /// first and the inner `[label](url)` is not also linkified.
    /// The emoji segment's alt is the original notation, so a failed
    /// image and a copied cast both show the notation, not a bare
    /// label.
    private static func markdownImage(_ text: String, embeds: [URL]) -> [CastTextSegment] {
        let matches = resolveMarkdownImages(in: text, embeds: embeds)
        guard !matches.isEmpty else { return [.text(text)] }
        var out: [CastTextSegment] = []
        var cursor = text.startIndex
        for (range, url, _) in matches {
            if range.lowerBound > cursor {
                out.append(.text(String(text[cursor..<range.lowerBound])))
            }
            out.append(.emoji(url: url, alt: String(text[range])))
            cursor = range.upperBound
        }
        if cursor < text.endIndex {
            out.append(.text(String(text[cursor..<text.endIndex])))
        }
        return out.isEmpty ? [.text(text)] : out
    }

    /// Split a plain-text piece on Markdown links `[label](url)`.
    /// A Markdown link becomes a link segment whose display is the
    /// label, not the URL — the "if you know you know" way to write
    /// a labeled link. Anything that is not a well-formed Markdown
    /// link stays literal text, so a stray `[` or `(` never breaks
    /// the render. Runs before linkify, so the URL inside the
    /// parens is not also picked up as a bare link. The label is
    /// display text only: it is not scanned for shortcodes.
    private static func markdownLinkify(_ text: String) -> [CastTextSegment] {
        guard let regex = try? NSRegularExpression(pattern: #"\[([^\]]+)\]\(([^)\s]+)\)"#) else {
            return [.text(text)]
        }
        let nsText = text as NSString
        let matches = regex.matches(in: text, options: [], range: NSRange(location: 0, length: nsText.length))
        guard !matches.isEmpty else { return [.text(text)] }
        var out: [CastTextSegment] = []
        var cursor = text.startIndex
        for match in matches {
            guard match.numberOfRanges == 3,
                  let fullRange = Range(match.range, in: text),
                  let labelRange = Range(match.range(at: 1), in: text),
                  let urlRange = Range(match.range(at: 2), in: text)
            else { continue }
            // A `[label](url)` immediately preceded by `!` is image
            // notation, not a link. The markdownImage pass already
            // consumed the valid ones; the rest (unsupported URL,
            // escaped, repeated, over the cap) stay literal text
            // instead of linkifying here.
            if fullRange.lowerBound > text.startIndex,
               text[text.index(before: fullRange.lowerBound)] == "!" {
                continue
            }
            if fullRange.lowerBound > cursor {
                out.append(.text(String(text[cursor..<fullRange.lowerBound])))
            }
            let label = String(text[labelRange])
            let raw = String(text[urlRange])
            let href = raw.contains("://") ? raw : "https://" + raw
            if let url = URL(string: href) {
                out.append(.link(url: url, display: label))
            } else {
                out.append(.text(String(text[fullRange])))
            }
            cursor = fullRange.upperBound
        }
        if cursor < text.endIndex {
            out.append(.text(String(text[cursor..<text.endIndex])))
        }
        return out.isEmpty ? [.text(text)] : out
    }

    /// Split a plain-text piece on `:packid:emojiconid:` shortcodes.
    /// A shortcode becomes an emoji segment only when it resolves to
    /// an image embed actually attached to this cast — by `#e=` key,
    /// by fragment, by catalog URL, or by positional pairing (see
    /// `resolveInlineEmoji`). Anything else stays literal text.
    private static func emojify(_ text: String, embeds: [URL]) -> [CastTextSegment] {
        let resolved = resolveInlineEmoji(in: text, embeds: embeds)
        guard !resolved.isEmpty else { return [.text(text)] }
        var out: [CastTextSegment] = []
        var cursor = text.startIndex
        for (range, url) in resolved {
            if range.lowerBound > cursor {
                out.append(.text(String(text[cursor..<range.lowerBound])))
            }
            out.append(.emoji(url: url, alt: String(text[range])))
            cursor = range.upperBound
        }
        if cursor < text.endIndex {
            out.append(.text(String(text[cursor..<text.endIndex])))
        }
        return out.isEmpty ? [.text(text)] : out
    }

    /// The segments as one AttributedString: mentions and channels in the
    /// accent colour, links as links. A mention's link is the in-app
    /// `fw://mention/<fid>` URL, intercepted by the openURL environment
    /// in ContentView, which pushes that user's profile. A bare link's
    /// display is shortened (Quilcast shortUrl) but links to the full URL.
    func attributedText(font: Font = .body, textColor: Color = .fwText) -> AttributedString {
        var result = AttributedString()
        for segment in textSegments {
            switch segment {
            case .text(let string):
                var run = AttributedString(string)
                run.font = font
                run.foregroundColor = textColor
                result.append(run)
            case .mention(let fid, let username):
                var run = AttributedString("@\(username)")
                run.font = font
                run.foregroundColor = .fwAccentSoft
                run.underlineStyle = nil
                run.link = URL(string: "fw://mention/\(fid.value)")
                result.append(run)
            case .channel(let name):
                var run = AttributedString("/\(name)")
                run.font = font
                run.foregroundColor = .fwAccentSoft
                run.underlineStyle = nil
                result.append(run)
            case .link(let url, let display):
                var run = AttributedString(display)
                run.font = font
                run.foregroundColor = .fwAccentSoft
                run.underlineStyle = nil
                run.link = url
                result.append(run)
            case .emoji(_, let alt):
                // The AttributedString path cannot hold an image, so
                // an emoji renders as its shortcode here. CastTextView
                // uses the segment path below to draw the real image
                // inline; this is the fallback if it is not loaded.
                var run = AttributedString(alt)
                run.font = font
                run.foregroundColor = textColor
                result.append(run)
            }
        }
        return result
    }

    private static func linkify(_ text: String) -> [CastTextSegment] {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else {
            return [.text(text)]
        }
        let fullRange = NSRange(text.startIndex..<text.endIndex, in: text)
        let matches = detector.matches(in: text, options: [], range: fullRange)
        guard !matches.isEmpty else { return [.text(text)] }
        var out: [CastTextSegment] = []
        var cursor = text.startIndex
        for match in matches {
            guard let range = Range(match.range, in: text) else { continue }
            if range.lowerBound > cursor {
                out.append(.text(String(text[cursor..<range.lowerBound])))
            }
            let raw = String(text[range])
            let href = raw.contains("://") ? raw : "https://" + raw
            if let url = URL(string: href) {
                out.append(.link(url: url, display: shortURLString(raw)))
            } else {
                out.append(.text(raw))
            }
            cursor = range.upperBound
        }
        if cursor < text.endIndex {
            out.append(.text(String(text[cursor..<text.endIndex])))
        }
        return out
    }

    /// Quilcast shortUrl: scheme and www off, 40 characters max.
    private static func shortURLString(_ string: String) -> String {
        var shortened = string
        if let range = shortened.range(of: #"^https?://(www\.)?"#, options: .regularExpression) {
            shortened.removeSubrange(range)
        }
        if shortened.count > 40 { shortened = String(shortened.prefix(40)) + "…" }
        return shortened
    }
}

/// A cast's text as a Text view, with tappable @mentions and links,
/// and inline emoji: a `:packid:emojiconid:` shortcode whose image is
/// one of the cast's embeds renders as the image itself, at line
/// height, instead of as text. The image loads asynchronously; while
/// it loads (or if it fails) the shortcode shows as text, per the FIP.
/// A message that is only 1–3 shortcodes renders no text at all here —
/// the embeds view below shows those stickers large instead.
struct CastTextView: View {
    let cast: Cast
    var font: Font = .body
    var textColor: Color = .fwText
    /// The author's name, shown inline at the start of the message
    /// (the room's IRC-style line: the name and the message share
    /// one line and wrap together). Nil means no name prefix.
    var authorName: String? = nil
    /// The author's color for that name. A stable per-author color,
    /// so a name reads as who it is at a glance.
    var authorColor: Color = .fwText
    /// Loaded emoji images, keyed by URL. Filled by the task below.
    @State private var emojiImages: [URL: UIImage] = [:]

    /// Inline emoji sit at line height: 1.2em on a 17pt body line.
    private var emojiHeight: CGFloat { 20 }

    /// The author's name as the start of the message line: the name
    /// in their color and semibold, then a space. Empty when there
    /// is no author prefix.
    private var authorPrefix: Text {
        guard let authorName else { return Text("") }
        return Text(authorName)
            .font(font)
            .fontWeight(.semibold)
            .foregroundColor(authorColor)
            + Text(" ")
    }

    var body: some View {
        Group {
            if cast.isShortcodeOnlyEmojiMessage {
                // Nothing to show as text: the stickers render large
                // in the embeds view. The author's name still shows
                // on its own line, so a sticker-only message is
                // attributed. An empty Text keeps the layout from
                // collapsing oddly in a VStack.
                authorPrefix
            } else {
                textWithInlineEmoji
            }
        }
        .task(id: cast.hash) {
            await loadEmojiImages()
        }
    }

    /// The segments as one Text, with emoji segments drawn as the
    /// loaded image inline. Text and image parts concatenate with
    /// `+`, and AttributedString runs keep mentions and links
    /// tappable. An emoji whose image has not loaded yet shows its
    /// shortcode as text. The author's name (when set) leads the
    /// line, so the name and the message share one flowing line.
    private var textWithInlineEmoji: Text {
        var result = authorPrefix
        for segment in cast.textSegments {
            switch segment {
            case .text(let string):
                var run = AttributedString(string)
                run.font = font
                run.foregroundColor = textColor
                result = result + Text(run)
            case .mention(let fid, let username):
                var run = AttributedString("@\(username)")
                run.font = font
                run.foregroundColor = .fwAccentSoft
                run.underlineStyle = nil
                run.link = URL(string: "fw://mention/\(fid.value)")
                result = result + Text(run)
            case .channel(let name):
                var run = AttributedString("/\(name)")
                run.font = font
                run.foregroundColor = .fwAccentSoft
                run.underlineStyle = nil
                result = result + Text(run)
            case .link(let url, let display):
                var run = AttributedString(display)
                run.font = font
                run.foregroundColor = .fwAccentSoft
                run.underlineStyle = nil
                run.link = url
                result = result + Text(run)
            case .emoji(let url, let alt):
                if let image = emojiImages[url] {
                    // The image is already resized to line height
                    // when loaded, so a plain Image renders inline
                    // at the right size. No view modifiers here: a
                    // modified Image is a generic View, and Text has
                    // no initializer that takes one.
                    result = result + Text(Image(uiImage: image))
                } else {
                    var run = AttributedString(alt)
                    run.font = font
                    run.foregroundColor = textColor
                    result = result + Text(run)
                }
            }
        }
        return result
    }

    /// Fetch the emoji images for this cast's segments. Cached by
    /// URLSession, so a sticker seen once does not refetch on scroll.
    /// Each image is resized to line height on load, so the Text
    /// below can use a plain Image (a modified Image is a generic
    /// View, and Text cannot take one).
    private func loadEmojiImages() async {
        let urls = Set(cast.textSegments.compactMap { segment -> URL? in
            if case .emoji(let url, _) = segment { return url }
            return nil
        })
        for url in urls where emojiImages[url] == nil {
            guard let data = await StickerStore.shared.imageData(for: url),
                  let image = UIImage(data: data)
            else { continue }
            emojiImages[url] = resizedForInline(image)
        }
    }

    /// Scale an image down to fit in an emojiHeight square, keeping
    /// its aspect ratio. Small images are left alone, never upscaled.
    private func resizedForInline(_ image: UIImage) -> UIImage {
        let size = image.size
        guard size.width > 0, size.height > 0 else { return image }
        let scale = min(emojiHeight / size.width, emojiHeight / size.height)
        guard scale < 1 else { return image }
        let newSize = CGSize(width: size.width * scale, height: size.height * scale)
        return UIGraphicsImageRenderer(size: newSize).image { _ in
            image.draw(in: CGRect(origin: .zero, size: newSize))
        }
    }
}
