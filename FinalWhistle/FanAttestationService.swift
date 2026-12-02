import Foundation

/// Fans: self-attested club support via Hypersnap Links.
///
/// The Link on Hypersnap is the source of truth; local state is a
/// cache, not the source. A fan's clubs are Links from their FID to
/// the Fans registry FID, one per club, with the type set to the
/// club's 3- or 4-letter code, e.g. "LIV" for Liverpool. There are
/// no leagues: one club, one Link. A fan follow is a separate Link:
/// type "follow" to the fan's FID. Do not confuse the two.
///
/// A fan has one favorite club and any number of followed clubs.
/// The favorite is a Link too, with the type "FAV" plus the club
/// code (6 chars, inside the 8-char Link type limit), e.g. "FAVLIV"
/// for Liverpool. Only one favorite Link exists at a time; setting
/// a new favorite removes the old one. The favorite club is also
/// kept in the followed set, so it shows in both places.
///
/// A Link is not verification. Anyone can claim any club. The UI
/// labels clubs as self-declared and never shows a verified badge
/// for club support.
///
/// Legacy Link types ("LIVU", "LIVEN", "LIVUC") still resolve: the
/// fan list queries them alongside the bare code, and unfollowing
/// removes them, so nothing a fan already picked is lost.
enum FanAttestationService {
    /// The Link type for a favorite club: "FAV" plus the 3-letter code.
    static func favoriteLinkType(for club: Club) -> String {
        "FAV" + club.code
    }

    /// The club for a favorite Link type ("FAVxxx"), or nil when the
    /// type is not a favorite Link.
    static func club(forFavoriteLinkType type: String) -> Club? {
        guard type.hasPrefix("FAV") else { return nil }
        return ClubRegistry.club(forCode: String(type.dropFirst(3)))
    }

    /// The clubs one FID supports, read live from Hypersnap. Only
    /// Links to the registry FID whose type is a known club code
    /// count; a Link with an unknown code (a future club, or a typo)
    /// is ignored, not shown and not a crash. Favorite Links
    /// ("FAVxxx") are not followed clubs; they are read separately.
    static func myClubs(fid: FID) async throws -> [Club] {
        try await myClubsAndFavorite(fid: fid).clubs
    }

    /// The favorite club for one FID, read live from Hypersnap, or
    /// nil when no favorite is set. Shares one scan with myClubs.
    static func favoriteClub(fid: FID) async throws -> Club? {
        try await myClubsAndFavorite(fid: fid).favorite
    }

    /// The followed clubs and the favorite club for one FID, read
    /// live from Hypersnap in a single scan of linksByFid. Only
    /// Links to the registry FID count. A 3-letter code is a
    /// followed club; a "FAVxxx" type is the favorite. Also returns
    /// the actual Link type each club was read from, keyed by club
    /// id: unfollowing removes exactly those types, never more.
    /// One club is one Link, so a fan with only the new bare code
    /// has exactly one type to remove; a fan with a legacy type
    /// ("LIVU", "LIVEN", "LIVUC") has that type removed too, so
    /// nothing they already picked is left behind.
    static func myClubsAndFavorite(fid: FID) async throws -> (clubs: [Club], favorite: Club?, linkTypesByClub: [String: [String]]) {
        var clubs: [Club] = []
        var favorite: Club?
        var linkTypesByClub: [String: [String]] = [:]
        var token: String? = nil
        var previousToken: String? = nil
        repeat {
            let page = try await FeedService.linksByFid(fid: fid, pageToken: token)
            for message in page.messages {
                guard let body = message.data?.linkBody,
                      body.targetFid?.value == FansRegistry.targetFID,
                      let type = body.type else { continue }
                if let club = ClubRegistry.club(forLinkType: type) {
                    if !clubs.contains(club) {
                        clubs.append(club)
                    }
                    if !(linkTypesByClub[club.id]?.contains(type) ?? false) {
                        linkTypesByClub[club.id, default: []].append(type)
                    }
                } else if favorite == nil, let club = club(forFavoriteLinkType: type) {
                    favorite = club
                }
            }
            // Same pagination guard as fanFIDs: stop on an empty
            // page, a missing token, or a token that did not
            // advance. The node can return a non-empty token on the
            // last page and repeat the same page if followed.
            if page.messages.isEmpty { break }
            previousToken = token
            token = page.nextPageToken
            if token == nil || token!.isEmpty { break }
            if token == previousToken { break }
        } while true
        return (clubs.sorted { $0.name < $1.name }, favorite, linkTypesByClub)
    }

    /// Reconcile the signed-in fan's clubs to the desired set. Writes
    /// one LinkAdd per newly selected club and one LinkRemove per
    /// deselected club, in that order, and only for clubs that
    /// changed. Clubs already selected are not re-sent. Returns the
    /// clubs that failed to write, so the caller can leave those in
    /// their old state and show the failure plainly. Callers confirm
    /// on screen only after re-reading from the node.
    ///
    /// MainActor: IdentityStore is @MainActor, so its `record` and
    /// `link` are main-actor-isolated; a non-isolated static func
    /// cannot touch them. The network calls inside are async, so
    /// they suspend rather than block the main thread.
    @MainActor
    static func setMyClubs(
        identity: IdentityStore, desired: [Club]
    ) async -> (failed: [Club], error: Error?) {
        guard let fid = identity.record?.fid else { return ([], IdentityStore.IdentityError.notSignedIn) }
        let current: [Club]
        let favorite: Club?
        let linkTypesByClub: [String: [String]]
        do {
            let read = try await myClubsAndFavorite(fid: fid)
            current = read.clubs
            favorite = read.favorite
            linkTypesByClub = read.linkTypesByClub
        } catch {
            return ([], error)
        }
        let currentTypes = Set(current.map { $0.linkType })
        let desiredTypes = Set(desired.map { $0.linkType })
        var failed: [Club] = []
        var firstError: Error?
        // Adds first, then removes: a fan who swaps clubs never
        // briefly holds neither. One club, one Link.
        for club in desired where !currentTypes.contains(club.linkType) {
            do {
                _ = try await identity.link(type: club.linkType, targetFID: FansRegistry.targetFID)
            } catch {
                failed.append(club)
                if firstError == nil { firstError = error }
            }
        }
        // Removes exactly the Link types this fan actually holds
        // for the deselected club, never more. One club is one
        // Link, so a fan with only the new bare code removes one
        // type; a fan with a legacy type has that type removed too.
        // No speculative removes: a LinkRemove is only sent for a
        // type the scan just saw on the node.
        for club in current where !desiredTypes.contains(club.linkType) {
            let candidates = linkTypesByClub[club.id] ?? [club.linkType]
            var removed = false
            var lastError: Error?
            for type in candidates {
                do {
                    _ = try await identity.link(type: type, targetFID: FansRegistry.targetFID, remove: true)
                    removed = true
                } catch {
                    lastError = error
                }
            }
            if !removed, let err = lastError {
                failed.append(club)
                if firstError == nil { firstError = err }
            }
        }
        // Unfollowing the favorite clears it: a favorite is always
        // followed, so it cannot survive outside the followed set.
        if let favorite, !desiredTypes.contains(favorite.linkType) {
            do {
                _ = try await identity.link(type: favoriteLinkType(for: favorite), targetFID: FansRegistry.targetFID, remove: true)
            } catch {
                if firstError == nil { firstError = error }
            }
        }
        return (failed, firstError)
    }

    /// Set the favorite club. Writes one "FAVxxx" LinkAdd for the
    /// new favorite and one LinkRemove for the old favorite, so only
    /// one favorite exists at a time. The favorite club is also
    /// added to the followed set when it is not already there, so a
    /// favorite is always followed. Pass nil to clear the favorite
    /// without changing the followed clubs. Returns the first error,
    /// if any; the caller re-reads from the node to confirm.
    ///
    /// MainActor: IdentityStore is @MainActor, so its `record` and
    /// `link` are main-actor-isolated.
    @MainActor
    static func setFavorite(
        identity: IdentityStore, favorite: Club?
    ) async -> Error? {
        guard let fid = identity.record?.fid else { return IdentityStore.IdentityError.notSignedIn }
        let current: Club?
        let followed: [Club]
        do {
            let read = try await myClubsAndFavorite(fid: fid)
            current = read.favorite
            followed = read.clubs
        } catch {
            return error
        }
        // Nothing to do when the favorite is unchanged.
        if current == favorite { return nil }
        // Remove the old favorite Link.
        if let old = current {
            do {
                _ = try await identity.link(type: favoriteLinkType(for: old), targetFID: FansRegistry.targetFID, remove: true)
            } catch {
                return error
            }
        }
        guard let favorite else { return nil }
        // Add the new favorite Link.
        do {
            _ = try await identity.link(type: favoriteLinkType(for: favorite), targetFID: FansRegistry.targetFID)
        } catch {
            return error
        }
        // A favorite is always followed.
        if !followed.contains(where: { $0.linkType == favorite.linkType }) {
            do {
                _ = try await identity.link(type: favorite.linkType, targetFID: FansRegistry.targetFID)
            } catch {
                return error
            }
        }
        return nil
    }

    /// The FIDs that declared one club, newest first by the node's
    /// page order. The list merges every Link that names the club:
    /// the bare code, the legacy suffixed types, and the favorite,
    /// so a fan who favorited Liverpool shows up in the Liverpool
    /// fan list even when their follow Link is missing. Legacy Link
    /// types ("LIVU", "LIVEN", "LIVUC") are queried alongside the
    /// bare code, so fans who have not migrated still show up.
    /// Follows pagination per Link type; deduplicated by FID.
    static func fans(for club: Club) async throws -> [FID] {
        // Every Link type that names this club, new and legacy, plus
        // the favorite.
        let linkTypes = ClubRegistry.allLinkTypesForClub(code: club.code)
        var out: [FID] = []
        var seen = Set<UInt64>()
        for linkType in linkTypes {
            let fids = try await FeedService.fanFIDs(forLinkType: linkType)
            for fid in fids where seen.insert(fid.value).inserted {
                out.append(fid)
            }
        }
        return out
    }

    /// Whether the signed-in fan follows this fan. Reads the follow
    /// Link directly; a 404 means not following.
    /// MainActor: reads IdentityStore.record.
    @MainActor
    static func isFollowing(identity: IdentityStore, fanFID: FID) async -> Bool {
        guard let fid = identity.record?.fid else { return false }
        do {
            _ = try await FeedService.linkById(fid: fid, targetFID: fanFID.value, linkType: "follow")
            return true
        } catch {
            return false
        }
    }

    /// Follow a fan (LinkAdd type "follow"). Returns the message hash.
    /// MainActor: calls IdentityStore.link.
    @MainActor
    static func follow(identity: IdentityStore, fanFID: FID) async throws -> String {
        try await identity.link(type: "follow", targetFID: fanFID.value)
    }

    /// Unfollow a fan (LinkRemove type "follow"). Returns the message hash.
    /// MainActor: calls IdentityStore.link.
    @MainActor
    static func unfollow(identity: IdentityStore, fanFID: FID) async throws -> String {
        try await identity.link(type: "follow", targetFID: fanFID.value, remove: true)
    }
}
