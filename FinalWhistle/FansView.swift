import SwiftUI
import UIKit

/// Fans: self-attested club support, discovery, and follows.
///
/// The Link on Hypersnap is the source. Local state is a cache:
/// on sign-in the app re-reads linksByFid and reconciles. Clubs are
/// labelled self-declared; there is no verified badge for club
/// support, and no credibility score.
@MainActor
final class FanDirectory: ObservableObject {
    /// Fan FIDs per club, cached per session. A club's entry is the
    /// full paginated list, so opening the fan list reuses it.
    @Published private(set) var fansByClub: [String: [FID]] = [:]
    /// Fan profile details, by FID.
    @Published private(set) var users: [UInt64: UserResponse.User] = [:]
    /// A fan's clubs, by FID. Loaded per row, best-effort.
    @Published private(set) var clubsByFan: [UInt64: [Club]] = [:]

    /// Fan count for a club, when loaded. Nil means not yet loaded:
    /// show nothing, not "0".
    func fanCount(for club: Club) -> Int? {
        fansByClub[club.id]?.count
    }

    /// Load a club's fan FIDs (paginated, deduplicated). Cached: a
    /// second call for the same club returns the cache.
    func loadFans(for club: Club) async throws -> [FID] {
        if let cached = fansByClub[club.id] { return cached }
        let fids = try await FanAttestationService.fans(for: club)
        fansByClub[club.id] = fids
        return fids
    }

    /// Refresh a club's fan list from the node (after a remove, the
    /// fan must disappear on next refresh; do not rely on cache).
    func refreshFans(for club: Club) async throws -> [FID] {
        let fids = try await FanAttestationService.fans(for: club)
        fansByClub[club.id] = fids
        return fids
    }

    func loadUser(fid: FID) async {
        if users[fid.value] != nil { return }
        if let user = try? await FeedService.user(fid: fid) {
            users[fid.value] = user
        }
    }

    func loadClubs(fid: FID) async {
        if clubsByFan[fid.value] != nil { return }
        if let clubs = try? await FanAttestationService.myClubs(fid: fid) {
            clubsByFan[fid.value] = clubs
        }
    }
}

/// The Fans tab: my favorite club and my followed clubs, then the
/// clubs in one alphabetical list with their fan counts and fan
/// faces.
/// Tap a club row to follow it or unfollow it: the checkmark shows
/// it is one of my clubs. The first club picked becomes the
/// favorite automatically. Long-press a row for the actions menu:
/// set as favorite, and find other fans. A fan with no clubs yet
/// sees "Tap the clubs you support" and picks straight from the
/// list; there is no need to find Edit first. A club row shows the
/// faces of its fans; tap a face to open that fan's profile.
struct FansView: View {
    @EnvironmentObject private var identity: IdentityStore
    @EnvironmentObject private var router: Router
    @StateObject private var directory = FanDirectory()
    @State private var myClubs: [Club] = []
    @State private var favoriteClub: Club?
    @State private var loadingMyClubs = false
    @State private var showingPicker = false
    @State private var showingSignIn = false
    @State private var failed: String?

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                myClubsSection
                clubListSection
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
        .navigationDestination(for: Club.self) { club in
            FanListView(club: club, directory: directory)
        }
        .refreshable { await loadMyClubs() }
        .background(Color.fwBackground)
        .sheet(isPresented: $showingPicker) {
            ClubPickerView(selected: myClubs) { chosen in
                await saveClubs(chosen)
            }
        }
        .sheet(isPresented: $showingSignIn) {
            ProfileView()
        }
        .alert("Could not save", isPresented: .constant(failed != nil)) {
            Button("OK") { failed = nil }
        } message: {
            Text(failed ?? "")
        }
        .task { await loadMyClubs() }
        .onChange(of: identity.record?.fid) { _, _ in
            Task { await loadMyClubs() }
        }
    }

    private var myClubsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("My clubs")
                    .font(.headline)
                    .foregroundStyle(Color.fwText)
                Spacer()
                Button("Edit") {
                    if identity.record != nil {
                        showingPicker = true
                    } else {
                        showingSignIn = true
                    }
                }
                .font(.subheadline)
                .fontWeight(.semibold)
                .foregroundStyle(Color.fwAccentSoft)
            }
            if identity.record != nil, loadingMyClubs && myClubs.isEmpty && favoriteClub == nil {
                // The clubs are still being read from the node:
                // a full linksByFid scan takes a moment, so show
                // that it is working instead of an empty section.
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Loading your clubs")
                        .font(.subheadline)
                        .foregroundStyle(Color.fwMuted)
                }
            } else if identity.record != nil, !myClubs.isEmpty || favoriteClub != nil {
                if let favorite = favoriteClub {
                    Button {
                        router.openClub(favorite)
                    } label: {
                        HStack(spacing: 10) {
                            CachedImage(url: favorite.crestURL)
                                .frame(width: 48, height: 48)
                                .clipShape(RoundedRectangle(cornerRadius: 12))
                                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.fwLine, lineWidth: 1))
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Favorite")
                                    .font(.caption)
                                    .fontWeight(.semibold)
                                    .foregroundStyle(Color.fwLime)
                                Text(favorite.name)
                                    .font(.headline)
                                    .foregroundStyle(Color.fwText)
                            }
                            Spacer()
                            Image(systemName: "star.fill")
                                .foregroundStyle(Color.fwLime)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Favorite club: \(favorite.name)")
                }
                if !myClubs.isEmpty {
                    ClubChipRow(clubs: myClubs)
                        .accessibilityLabel("My clubs: \(myClubs.map { $0.name }.joined(separator: ", "))")
                }
            } else if identity.record != nil {
                // First time here with no clubs: say what to do.
                // The list below is tappable, so the fan picks
                // straight from it instead of hunting for Edit.
                Text("Tap the clubs you support")
                    .font(.subheadline)
                    .foregroundStyle(Color.fwMuted)
            } else if identity.record == nil {
                Button("Sign in to pick clubs") {
                    showingSignIn = true
                }
                .font(.subheadline)
                .foregroundStyle(Color.fwAccentSoft)
            }
        }
    }

    /// The club list, followed clubs first, then the rest, each
    /// group alphabetical. ClubRegistry.all is already alphabetical,
    /// so partitioning it keeps both groups in order.
    private var sortedClubs: [Club] {
        let followed = ClubRegistry.all.filter { myClubs.contains($0) }
        let rest = ClubRegistry.all.filter { !myClubs.contains($0) }
        return followed + rest
    }

    private var clubListSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(sortedClubs) { club in
                ClubRow(
                    club: club,
                    isSelected: myClubs.contains(club),
                    isFavorite: favoriteClub == club,
                    onToggle: { await toggleClub(club) },
                    onFavorite: { await setFavoriteClub(club) },
                    directory: directory
                )
            }
        }
    }

    /// Toggle one club in My clubs, straight from the row. No Edit
    /// sheet needed: tap picks, tap again unpicks. Signed-out fans
    /// are sent to sign in instead of writing. Only the changed
    /// club is written; the screen confirms after a re-read.
    /// Toggle a club straight from its row. The checkmark updates
    /// immediately, so one tap is enough: the write to the node
    /// happens in the background and the screen re-reads to confirm.
    /// If the write fails, the re-read restores the old state and
    /// the failure is shown. The first club a fan picks becomes
    /// their favorite automatically, so a new fan always has a star
    /// without hunting for it. Signed-out fans are sent to sign in
    /// instead of writing.
    private func toggleClub(_ club: Club) async {
        guard identity.record != nil else {
            showingSignIn = true
            return
        }
        // Do not toggle while the clubs are reloading: loadMyClubs
        // clears myClubs first, so a tap in that window would
        // compute the desired set from an empty list and unfollow
        // every other club. Wait for the reload to finish.
        guard !loadingMyClubs else { return }
        let wasEmpty = myClubs.isEmpty
        let adding = !myClubs.contains(club)
        var desired = myClubs
        if let idx = desired.firstIndex(of: club) {
            desired.remove(at: idx)
        } else {
            desired.append(club)
        }
        // Optimistic: the checkmark moves now, not after the node
        // round-trip. The re-read below confirms or reverts it.
        myClubs = desired
        if adding && wasEmpty && favoriteClub == nil {
            favoriteClub = club
        }
        let result = await FanAttestationService.setMyClubs(identity: identity, desired: desired)
        if let error = result.error {
            failed = error.localizedDescription
        }
        await loadMyClubs()
        if !result.failed.isEmpty {
            failed = "Could not save \(result.failed.map { $0.name }.joined(separator: ", "))"
        }
        // First pick becomes the favorite, but only when the pick
        // actually landed on the node.
        if adding && wasEmpty && myClubs.contains(club) && favoriteClub == nil {
            if let error = await FanAttestationService.setFavorite(identity: identity, favorite: club) {
                failed = error.localizedDescription
            }
            await loadMyClubs()
        }
    }

    private func loadMyClubs() async {
        guard let fid = identity.record?.fid else {
            myClubs = []
            favoriteClub = nil
            return
        }
        // Clear the prior account's clubs immediately, before the
        // slow linksByFid scan returns, so a profile switch never
        // shows the old account's clubs while the new account's
        // load is in flight. The loading spinner shows instead.
        myClubs = []
        favoriteClub = nil
        loadingMyClubs = true
        defer { loadingMyClubs = false }
        if let read = try? await FanAttestationService.myClubsAndFavorite(fid: fid) {
            // Only apply if the account hasn't changed while loading.
            guard identity.record?.fid == fid else { return }
            myClubs = read.clubs
            favoriteClub = read.favorite
        }
    }

    /// Set the favorite club, from the row's long-press menu. One
    /// favorite at a time; choosing the current favorite clears it.
    /// The favorite is also followed. Signed-out fans are sent to
    /// sign in instead of writing.
    private func setFavoriteClub(_ club: Club) async {
        guard identity.record != nil else {
            showingSignIn = true
            return
        }
        let next: Club? = (favoriteClub == club) ? nil : club
        if let error = await FanAttestationService.setFavorite(identity: identity, favorite: next) {
            failed = error.localizedDescription
        }
        await loadMyClubs()
    }

    /// Save the picked clubs. Only changed clubs are written; the
    /// screen confirms only after a re-read from the node. A club
    /// that failed to write stays in its old state.
    private func saveClubs(_ chosen: [Club]) async {
        let result = await FanAttestationService.setMyClubs(identity: identity, desired: chosen)
        if let error = result.error {
            failed = error.localizedDescription
        }
        await loadMyClubs()
        if !result.failed.isEmpty {
            failed = "Could not save \(result.failed.map { $0.name }.joined(separator: ", "))"
        }
    }
}

/// A club row: one tap zone. Tap to follow or unfollow; a spinner
/// shows while the write is in flight, so the fan knows to wait.
/// The favorite shows as a lime star next to the name, not a
/// button: there is nothing to tap there. Long-press opens the
/// actions menu: set as favorite, and find other fans. Below, the
/// faces of its fans: tap a face to open that fan's profile. The
/// fan count and the fan faces load lazily when the row appears,
/// and only for visible rows; nothing is shown until it loads.
private struct ClubRow: View {
    let club: Club
    let isSelected: Bool
    let isFavorite: Bool
    let onToggle: () async -> Void
    let onFavorite: () async -> Void
    @ObservedObject var directory: FanDirectory
    @EnvironmentObject private var router: Router
    @State private var loading = false
    @State private var toggling = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                guard !toggling else { return }
                // A light tap so the fan feels the pick land.
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                toggling = true
                Task {
                    await onToggle()
                    toggling = false
                }
            } label: {
                HStack(spacing: 12) {
                    CachedImage(url: club.crestURL)
                        .frame(width: 36, height: 36)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                    Text(club.name)
                        .font(.headline)
                        .foregroundStyle(Color.fwText)
                    // The star marks the favorite. It is an
                    // indicator, not a button.
                    if isFavorite {
                        Image(systemName: "star.fill")
                            .font(.subheadline)
                            .foregroundStyle(Color.fwLime)
                    }
                    Spacer()
                    if let count = directory.fanCount(for: club) {
                        Text("\(count)")
                            .font(.subheadline)
                            .foregroundStyle(Color.fwMuted)
                    }
                    // While the pick is being written, a spinner
                    // stands in for the checkmark, so the fan
                    // knows to wait instead of tapping again.
                    if toggling {
                        ProgressView()
                            .controlSize(.small)
                            .tint(Color.fwMuted)
                    } else {
                        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                            .font(.title3)
                            .foregroundStyle(isSelected ? Color.fwLime : Color.fwMuted)
                    }
                }
            }
            .buttonStyle(.plain)
            .disabled(toggling)
            // Long-press: the actions menu. Set as favorite, or
            // find the other fans of this club.
            .contextMenu {
                Button {
                    Task { await onFavorite() }
                } label: {
                    Label(
                        isFavorite ? "Remove from favorites" : "Set as favorite",
                        systemImage: isFavorite ? "star.slash" : "star"
                    )
                }
                Button {
                    router.openClub(club)
                } label: {
                    Label("Find other fans", systemImage: "person.2")
                }
            }
            // The faces of the fans: affinity at a glance. Tap a
            // face to open that fan's profile.
            if let fans = directory.fansByClub[club.id], !fans.isEmpty {
                FanFaceStack(fans: fans, directory: directory)
            }
        }
        .padding(12)
        .background(Color.fwPanel, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.fwLine, lineWidth: 1))
        .task {
            guard !loading, directory.fanCount(for: club) == nil else { return }
            loading = true
            if let fans = try? await directory.loadFans(for: club) {
                // Load the first few faces so the row shows who is here.
                for fid in fans.prefix(5) {
                    await directory.loadUser(fid: fid)
                }
            }
            loading = false
        }
    }
}

/// A row of fan faces for one club: up to five overlapping circles,
/// each opening that fan's profile when tapped. A face is the fan's
/// profile picture when one is set, otherwise their initial.
private struct FanFaceStack: View {
    let fans: [FID]
    @ObservedObject var directory: FanDirectory
    @EnvironmentObject private var router: Router

    var body: some View {
        HStack(spacing: -8) {
            ForEach(fans.prefix(5), id: \.value) { fid in
                Button {
                    router.openProfile(fid)
                } label: {
                    fanFace(fid: fid)
                }
                .buttonStyle(.plain)
            }
            if fans.count > 5 {
                Text("+\(fans.count - 5)")
                    .font(.caption)
                    .fontWeight(.semibold)
                    .foregroundStyle(Color.fwMuted)
                    .padding(.leading, 12)
            }
        }
    }

    @ViewBuilder
    private func fanFace(fid: FID) -> some View {
        if let pfp = directory.users[fid.value]?.pfpURL {
            CachedImage(url: pfp)
                .frame(width: 28, height: 28)
                .clipShape(Circle())
                .overlay(Circle().stroke(Color.fwBackground, lineWidth: 2))
        } else {
            let label = directory.users[fid.value]?.displayName
                ?? directory.users[fid.value]?.username
                ?? "?"
            Text(String(label.prefix(1)).uppercased())
                .font(.caption)
                .fontWeight(.bold)
                .foregroundStyle(Color.fwText)
                .frame(width: 28, height: 28)
                .background(Color.fwPanelSoft, in: Circle())
                .overlay(Circle().stroke(Color.fwBackground, lineWidth: 2))
        }
    }
}

/// A row of crest chips. Tap a chip to open that club's fan list.
/// The chip itself is the crest; the name is the accessibility label.
/// The My clubs crest chips. Tap a crest to open that club's fan
/// list, the same panel as long-press "Find other fans". Uses the
/// router, not a NavigationLink: the link form did not fire from
/// this section.
private struct ClubChipRow: View {
    let clubs: [Club]
    @EnvironmentObject private var router: Router

    var body: some View {
        HStack(spacing: 8) {
            ForEach(clubs) { club in
                Button {
                    router.openClub(club)
                } label: {
                    CachedImage(url: club.crestURL)
                        .frame(width: 40, height: 40)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.fwLine, lineWidth: 1))
                        .accessibilityLabel(club.name)
                }
                .buttonStyle(.plain)
            }
        }
    }
}

/// The club picker: a grid of the 20 clubs, crest plus name, tap to
/// toggle. A check marks selected clubs. Save writes only the clubs
/// that changed.
private struct ClubPickerView: View {
    let selected: [Club]
    let onSave: ([Club]) async -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var chosen: Set<String>
    @State private var saving = false

    init(selected: [Club], onSave: @escaping ([Club]) async -> Void) {
        self.selected = selected
        self.onSave = onSave
        _chosen = State(initialValue: Set(selected.map { $0.id }))
    }

    private let columns = [GridItem(.adaptive(minimum: 96), spacing: 12)]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    LazyVGrid(columns: columns, spacing: 12) {
                        ForEach(ClubRegistry.all) { club in
                            Button {
                                if chosen.contains(club.id) {
                                    chosen.remove(club.id)
                                } else {
                                    chosen.insert(club.id)
                                }
                            } label: {
                                VStack(spacing: 6) {
                                    ZStack(alignment: .topTrailing) {
                                        CachedImage(url: club.crestURL)
                                            .frame(width: 56, height: 56)
                                            .clipShape(RoundedRectangle(cornerRadius: 12))
                                        if chosen.contains(club.id) {
                                            Image(systemName: "checkmark.circle.fill")
                                                .foregroundStyle(Color.fwLime)
                                                .background(Color.fwBackground, in: Circle())
                                                .offset(x: 6, y: -6)
                                        }
                                    }
                                    Text(club.name)
                                        .font(.caption)
                                        .fontWeight(chosen.contains(club.id) ? .semibold : .regular)
                                        .foregroundStyle(Color.fwText)
                                        .multilineTextAlignment(.center)
                                        .lineLimit(2)
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                                .background(
                                    chosen.contains(club.id) ? Color.fwPanelSoft : Color.fwPanel,
                                    in: RoundedRectangle(cornerRadius: 16)
                                )
                                .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.fwLine, lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("\(club.name)\(chosen.contains(club.id) ? ", selected" : "")")
                        }
                    }
                }
                .padding(16)
            }
            .background(Color.fwBackground)
            .navigationTitle("My clubs")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        saving = true
                        Task {
                            let clubs = ClubRegistry.all.filter { chosen.contains($0.id) }
                            await onSave(clubs)
                            saving = false
                            dismiss()
                        }
                    }
                    .disabled(saving)
                }
            }
        }
    }

}

/// The fan list for one club: rows with pfp, display name or
/// username, FID, and their other clubs as small crest chips when
/// loaded. Tap a row to open that fan's profile. The viewer is not
/// shown in the list for their own club.
private struct FanListView: View {
    let club: Club
    @ObservedObject var directory: FanDirectory
    @EnvironmentObject private var identity: IdentityStore
    @EnvironmentObject private var router: Router
    @State private var fanFIDs: [FID] = []
    @State private var loading = false
    @State private var failed: String?

    var body: some View {
        Group {
            if loading && fanFIDs.isEmpty {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if fanFIDs.isEmpty {
                VStack(spacing: 8) {
                    CachedImage(url: club.crestURL)
                        .frame(width: 72, height: 72)
                        .clipShape(RoundedRectangle(cornerRadius: 16))
                    Text(club.name)
                        .font(.headline)
                        .foregroundStyle(Color.fwText)
                    if let failed {
                        Text(failed)
                            .font(.subheadline)
                            .foregroundStyle(Color.fwMuted)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 32)
                    } else {
                        Text("No fans yet")
                            .font(.subheadline)
                            .foregroundStyle(Color.fwMuted)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(fanFIDs, id: \.self) { fid in
                            FanRow(fid: fid, directory: directory)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                }
                .refreshable {
                    await refresh()
                }
            }
        }
        .background(Color.fwBackground)
        .navigationTitle(club.name)
        .navigationBarTitleDisplayMode(.inline)
        .task { await refresh() }
    }

    private func refresh() async {
        loading = true
        defer { loading = false }
        do {
            var fids = try await directory.refreshFans(for: club)
            // The viewer is not shown in the list for their own club.
            if let me = identity.record?.fid {
                fids.removeAll { $0 == me }
            }
            // Blocked fans stay hidden.
            fids.removeAll { ModerationStore.shared.isBlocked($0) }
            fanFIDs = fids
            failed = nil
            for fid in fids {
                await directory.loadUser(fid: fid)
                await directory.loadClubs(fid: fid)
            }
        } catch {
            failed = error.localizedDescription
        }
    }
}

/// One fan row: pfp, display name or username, FID, other clubs as
/// small crest chips, and a Follow button that toggles to Following.
/// Long-press reports or blocks, the same as the feed.
private struct FanRow: View {
    let fid: FID
    @ObservedObject var directory: FanDirectory
    @EnvironmentObject private var identity: IdentityStore
    @EnvironmentObject private var router: Router
    @State private var following: Bool?
    @State private var busy = false

    private var user: UserResponse.User? { directory.users[fid.value] }
    private var clubs: [Club] { directory.clubsByFan[fid.value] ?? [] }

    var body: some View {
        Button {
            router.openProfile(fid)
        } label: {
            HStack(spacing: 12) {
                CachedImage(url: user?.pfpURL)
                    .frame(width: 44, height: 44)
                    .clipShape(Circle())
                VStack(alignment: .leading, spacing: 3) {
                    Text(user?.displayName ?? user?.username ?? fid.fallbackUsername)
                        .font(.headline)
                        .foregroundStyle(Color.fwText)
                        .lineLimit(1)
                    Text("FID \(fid.value)")
                        .font(.caption)
                        .foregroundStyle(Color.fwMuted)
                    if !clubs.isEmpty {
                        HStack(spacing: 4) {
                            ForEach(clubs) { club in
                                CachedImage(url: club.crestURL)
                                    .frame(width: 20, height: 20)
                                    .clipShape(RoundedRectangle(cornerRadius: 5))
                                    .accessibilityLabel(club.name)
                            }
                        }
                    }
                }
                Spacer()
                if identity.record != nil {
                    Button(following == true ? "Following" : "Follow") {
                        Task { await toggleFollow() }
                    }
                    .font(.subheadline)
                    .fontWeight(.semibold)
                    .foregroundStyle(following == true ? Color.fwMuted : Color.fwAccentSoft)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Color.fwPanelSoft, in: Capsule())
                    .disabled(busy || following == nil)
                }
            }
            .padding(12)
            .background(Color.fwPanel, in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.fwLine, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("Report") {
                report()
            }
            Button("Block", role: .destructive) {
                ModerationStore.shared.block(
                    fid: fid,
                    username: user?.username ?? fid.fallbackUsername,
                    displayName: user?.displayName
                )
            }
        }
        .task {
            if following == nil {
                following = await FanAttestationService.isFollowing(identity: identity, fanFID: fid)
            }
        }
    }

    private func toggleFollow() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            if following == true {
                _ = try await FanAttestationService.unfollow(identity: identity, fanFID: fid)
                following = false
            } else {
                _ = try await FanAttestationService.follow(identity: identity, fanFID: fid)
                following = true
            }
        } catch {
            // Leave the button in its old state; the read on next
            // appear corrects it.
        }
    }

    private func report() {
        var components = URLComponents()
        components.scheme = "mailto"
        components.path = Moderation.reportEmail
        let body = "Reported fan on Final Whistle\n\nFan: @\(user?.username ?? fid.fallbackUsername) (FID \(fid.value))"
        components.queryItems = [
            URLQueryItem(name: "subject", value: "Report: @\(user?.username ?? fid.fallbackUsername)"),
            URLQueryItem(name: "body", value: body),
        ]
        if let url = components.url {
            UIApplication.shared.open(url)
        }
    }
}
