import SwiftUI

/// Content moderation: reporting and blocking. Apple requires an app
/// that shows user-generated content to give users a way to flag
/// objectionable content and to block abusive users (App Store Review
/// Guideline 1.2). Reporting opens the user's Mail app with a report
/// pre-filled; blocking hides the author's casts on this device only.
enum Moderation {
    /// The address content reports go to. Final Whistle's contact
    /// email, user-provided 2026-10-02 and verified in use (SentiBook
    /// registration, football-docs link).
    static let reportEmail = "finalwhistle@agentmail.to"

    /// A mailto: link that opens the user's Mail app with a report
    /// about this cast pre-filled: who posted it, the cast hash, when,
    /// and the text. The user reviews and sends it; nothing is sent
    /// without them tapping Send.
    static func reportURL(for cast: Cast) -> URL? {
        var components = URLComponents()
        components.scheme = "mailto"
        components.path = reportEmail
        let body = """
        Reported cast on Final Whistle

        Author: @\(cast.author.displayUsername) (FID \(cast.author.fid))
        Hash: \(cast.hash)
        Posted: \(cast.timestamp.formatted(date: .abbreviated, time: .shortened))
        Text: \(cast.text)
        """
        components.queryItems = [
            URLQueryItem(name: "subject", value: "Report: @\(cast.author.displayUsername)"),
            URLQueryItem(name: "body", value: body),
        ]
        return components.url
    }
}

/// One blocked user: their FID (what blocking keys on) plus the name
/// to show in the Blocked list so the user recognises who it is.
struct BlockedUser: Codable, Hashable, Identifiable {
    let fid: FID
    let username: String
    let displayName: String?
    var id: FID { fid }
}

/// The block list, on the device only. Blocking hides an author's
/// casts from the feed, threads, and rooms; it does not tell the
/// network or the blocked user. Unblocking restores their casts.
/// Stored as JSON in Application Support, like the sticker packs.
final class ModerationStore: ObservableObject {
    nonisolated(unsafe) static let shared = ModerationStore()

    @Published private(set) var blocked: [BlockedUser] = []

    private let store = LocalStore<[BlockedUser]>(fileName: "blocked-users.json")

    private init() {
        blocked = (try? store.load()) ?? []
    }

    func isBlocked(_ fid: FID) -> Bool {
        blocked.contains { $0.fid == fid }
    }

    func block(_ author: CastAuthor) {
        guard !isBlocked(author.fid) else { return }
        blocked.append(BlockedUser(fid: author.fid, username: author.displayUsername, displayName: author.displayName))
        try? store.save(blocked)
    }

    /// Block by FID and name (the Fans list has a User, not a Cast,
    /// so there is no CastAuthor to pass). Same effect: hides the
    /// user's casts on this device only.
    func block(fid: FID, username: String, displayName: String?) {
        guard !isBlocked(fid) else { return }
        blocked.append(BlockedUser(fid: fid, username: username, displayName: displayName))
        try? store.save(blocked)
    }

    func unblock(_ fid: FID) {
        blocked.removeAll { $0.fid == fid }
        try? store.save(blocked)
    }
}
