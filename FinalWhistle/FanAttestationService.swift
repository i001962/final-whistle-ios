import Foundation

/// Fans: self-attested club support via Hypersnap Links.
///
/// The Link on Hypersnap is the source of truth; local state is a
/// cache, not the source. A fan's clubs are Links from their FID to
/// the Fans registry FID, one per club, with the type set to the
/// club's 3-letter code. A fan follow is a separate Link: type
/// "follow" to the fan's FID. Do not confuse the two.
///
/// A Link is not verification. Anyone can claim any club. The UI
/// labels clubs as self-declared and never shows a verified badge
/// for club support.
enum FanAttestationService {
    /// The clubs one FID supports, read live from Hypersnap. Only
    /// Links to the registry FID whose type is a known club code
    /// count; a Link with an unknown code (a future club, or a typo)
    /// is ignored, not shown and not a crash.
    static func myClubs(fid: FID) async throws -> [Club] {
        var out: [Club] = []
        var token: String? = nil
        repeat {
            let page = try await FeedService.linksByFid(fid: fid, pageToken: token)
            for message in page.messages {
                guard let body = message.data?.linkBody,
                      body.targetFid?.value == FansRegistry.targetFID,
                      let type = body.type,
                      let club = ClubRegistry.club(forCode: type),
                      !out.contains(club) else { continue }
                out.append(club)
            }
            token = page.nextPageToken
        } while token != nil && !token!.isEmpty
        return out.sorted { $0.name < $1.name }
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
        do {
            current = try await myClubs(fid: fid)
        } catch {
            return ([], error)
        }
        let currentCodes = Set(current.map { $0.code })
        let desiredCodes = Set(desired.map { $0.code })
        var failed: [Club] = []
        var firstError: Error?
        // Adds first, then removes: a fan who swaps clubs never
        // briefly holds neither.
        for club in desired where !currentCodes.contains(club.code) {
            do {
                _ = try await identity.link(type: club.code, targetFID: FansRegistry.targetFID)
            } catch {
                failed.append(club)
                if firstError == nil { firstError = error }
            }
        }
        for club in current where !desiredCodes.contains(club.code) {
            do {
                _ = try await identity.link(type: club.code, targetFID: FansRegistry.targetFID, remove: true)
            } catch {
                failed.append(club)
                if firstError == nil { firstError = error }
            }
        }
        return (failed, firstError)
    }

    /// The FIDs that declared one club, newest first by the node's
    /// page order. Follows pagination; deduplicated by FID.
    static func fans(for club: Club) async throws -> [FID] {
        try await FeedService.fanFIDs(for: club)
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
