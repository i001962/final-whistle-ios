import PhotosUI
import SwiftUI
import UIKit

/// Programmatic navigation for taps that can't use a NavigationLink:
/// an @mention inside a cast's text is an AttributedString link, not a
/// button, so it navigates by appending to this path. The link is the
/// in-app `fw://mention/<fid>` URL, intercepted by the openURL
/// environment on the stack below.
@MainActor
final class Router: ObservableObject {
    @Published var path = NavigationPath()

    func openProfile(_ fid: FID) {
        path.append(fid)
    }

    /// Open the fan list for a club. The Fans tab declares
    /// `.navigationDestination(for: Club.self)`, so appending the
    /// club pushes the FanListView for it.
    func openClub(_ club: Club) {
        path.append(club)
    }
}

/// The app opens straight onto the /football channel feed. No identity
/// is needed to read it. Signing in (bring a FID, or create a free
/// Hypersnap native FID) lives behind the Account button, and is only
/// needed to post, reply, like, or recast.
///
/// Navigation follows the Footy app (footy.vercel.app): one top bar
/// for the whole app — back upper left whenever something is open
/// (thread, profile, room), the /football channel icon there at the
/// top level, and your profile picture always upper right — plus a
/// bottom tab bar — Feed, Videos, Rooms. Fantasy is hidden for v1
/// (it was a ComingSoon placeholder; a dead tab is a likely App
/// Store rejection for minimum functionality) and returns when the
/// FPL mini-league feed is built. No favourite clubs/countries
/// strip yet.
///
/// LESSON (2026-11-20): the top bar was first built as toolbar items
/// on the NavigationStack's Group — they silently never rendered (the
/// bar was empty in the simulator). Both bars here are plain views, so
/// they cannot vanish like that. The system navigation bar is hidden
/// and the top bar's back chevron (plus swipe-back) is the way out of
/// a thread.
enum AppTab: CaseIterable {
    case feed, videos, rooms, fans

    var label: String {
        switch self {
        case .feed: return "Feed"
        case .videos: return "Videos"
        case .rooms: return "Rooms"
        case .fans: return "Fans"
        }
    }

    var icon: String {
        switch self {
        case .feed: return "soccerball"
        case .videos: return "play.rectangle.on.rectangle"
        case .rooms: return "bubble.left.and.bubble.right"
        case .fans: return "person.2"
        }
    }
}

struct ContentView: View {
    @EnvironmentObject private var identity: IdentityStore
    @EnvironmentObject private var feed: FeedStore
    @EnvironmentObject private var router: Router
    @State private var showingProfile = false
    @State private var selectedTab = AppTab.feed

    // /football channel image, from the channel list at
    // hypersnap-stats.qstorage.quilibrium.com/all-channels-formatted.json
    // (id "football", 25,587 followers, 1,143 members, public casting).
    private static let channelImageURL = URL(string: "https://imagedelivery.net/BXluQx4ige9GuW0Ia56BHw/e457005e-e084-4e2e-288b-d94160184700/original")!

    var body: some View {
        VStack(spacing: 0) {
            topBar

            // One NavigationStack per tab, not one stack with a
            // switched root: switching the root inside a stack while
            // a destination is pushed leaves the pushed view on
            // screen with an empty path — no back chevron, and tabs
            // that highlight but change nothing. Each tab owns its
            // stack, so the stack and the path can never disagree.
            switch selectedTab {
            case .feed:
                tabStack { FeedView() }
            case .videos:
                tabStack { VideosView() }
            case .rooms:
                tabStack { RoomsView() }
            case .fans:
                tabStack { FansView() }
            }

            tabBar
        }
        .background(Color.fwBackground)
        .sheet(isPresented: $showingProfile) {
            ProfileView()
        }
        // Mention links (fw://mention/<fid>) push that user's profile;
        // every other link (bare URLs in cast text, video tiles, link
        // cards) opens as usual.
        .environment(\.openURL, OpenURLAction { url in
            if url.scheme == "fw", url.host == "mention",
               let raw = url.pathComponents.last, let value = UInt64(raw) {
                Task { @MainActor in router.openProfile(FID(value)) }
                return .handled
            }
            return .systemAction
        })
    }

    /// Back upper left whenever something is open (thread, profile,
    /// room), the /football channel icon there at the top level; your
    /// profile picture always upper right. One bar for the whole app.
    private var topBar: some View {
        HStack(spacing: 10) {
            if !router.path.isEmpty {
                Button {
                    router.path.removeLast()
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.headline)
                        .foregroundStyle(Color.fwText)
                        .frame(width: 32, height: 32)
                        .background(Color.fwPanel, in: Circle())
                }
                .accessibilityLabel("Back")
            } else {
                AsyncImage(url: Self.channelImageURL) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    Color.fwPanelSoft
                }
                .frame(width: 32, height: 32)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .accessibilityLabel("Football channel")
            }

            Spacer()

            Button {
                showingProfile = true
            } label: {
                if let pfpURL = identity.profile?.pfpURL {
                    AsyncImage(url: pfpURL) { image in
                        image.resizable().scaledToFill()
                    } placeholder: {
                        Color.fwPanelSoft
                    }
                    .frame(width: 32, height: 32)
                    .clipShape(Circle())
                } else {
                    Image(systemName: identity.isSignedIn ? "person.crop.circle.fill" : "person.crop.circle")
                        .font(.title2)
                        .foregroundStyle(Color.fwAccent)
                }
            }
            .accessibilityLabel(identity.isSignedIn ? "Account" : "Sign in")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    /// One tab's NavigationStack, bound to the shared router path.
    /// Profiles (from @mentions) can be pushed from any tab, so the
    /// FID destination lives here; threads register their own Cast
    /// destination inside FeedView/ThreadView.
    @ViewBuilder
    private func tabStack<Root: View>(@ViewBuilder root: () -> Root) -> some View {
        NavigationStack(path: $router.path) {
            root()
                .toolbar(.hidden, for: .navigationBar)
                .navigationDestination(for: FID.self) { fid in
                    UserProfileView(fid: fid)
                }
        }
    }

    /// Footy-style floating tab bar. Switching tabs pops any open
    /// thread first, so you always land on the section's top.
    ///
    /// Tapping a tab from inside a room also dismisses the composer's
    /// keyboard first — it sits over the footer, so the tap landed
    /// on the keyboard and nothing happened.
    private var tabBar: some View {
        HStack(spacing: 0) {
            ForEach(AppTab.allCases, id: \.self) { tab in
                Button {
                    UIApplication.shared.sendAction(
                        #selector(UIResponder.resignFirstResponder),
                        to: nil, from: nil, for: nil
                    )
                    router.path = NavigationPath()
                    selectedTab = tab
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: tab.icon)
                            .font(.title3)
                        Text(tab.label)
                            .font(.caption2)
                            .fontWeight(.semibold)
                    }
                    .foregroundStyle(selectedTab == tab ? .white : Color.fwMuted)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background(
                        selectedTab == tab ? Color.fwAccent : Color.clear,
                        in: RoundedRectangle(cornerRadius: 14)
                    )
                }
                .accessibilityLabel(tab.label)
            }
        }
        .padding(6)
        // A floating Liquid Glass pill (Glazier's floating controls):
        // the glass is the background now, not a solid panel with a
        // stroke, so the bar floats over the feed. The selected tab's
        // accent fill still shows inside the glass.
        .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 22, style: .continuous))
        .padding(.horizontal, 16)
        // Sits low so the feed gets the room: a small gap above the
        // pill, and only 2pt below it — the safe area already clears
        // the home indicator, so the extra bottom padding was just
        // dead space eating the feed.
        .padding(.top, 6)
        .padding(.bottom, 2)
    }
}

/// One row in the Accounts list: pfp, display name / FID, and a
/// checkmark for the active account (a spinner while it is switching).
/// A separate View so ProfileView.body stays small enough for the
/// compiler to type-check in reasonable time.
private struct AccountRowView: View {
    let account: IdentityRecord
    let isActive: Bool
    let isSwitching: Bool
    let isDisabled: Bool
    let onSelect: () -> Void

    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: 12) {
                if let pfpString = account.pfpURL, let pfpURL = URL(string: pfpString) {
                    AsyncImage(url: pfpURL) { image in
                        image.resizable().scaledToFill()
                    } placeholder: {
                        Color.fwPanelSoft
                    }
                    .frame(width: 40, height: 40)
                    .clipShape(Circle())
                } else {
                    Image(systemName: "person.crop.circle.fill")
                        .font(.system(size: 40))
                        .foregroundStyle(Color.fwMuted)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(account.listTitle)
                        .font(.subheadline)
                        .fontWeight(.semibold)
                        .foregroundStyle(Color.fwText)
                    Text("FID \(account.fid.description)")
                        .font(.caption)
                        .foregroundStyle(Color.fwMuted)
                }
                Spacer()
                if isSwitching {
                    ProgressView()
                } else if isActive {
                    Image(systemName: "checkmark")
                        .foregroundStyle(Color.fwLime)
                }
            }
        }
        .disabled(isDisabled)
    }
}

/// The Account panel, kept deliberately small: the active account and
/// three rows, each opening one concern on its own screen. Nothing
/// else is shown until the user asks for it — no add-account, no
/// re-authorize button, no recovery key, no photo field on this screen.
struct ProfileView: View {
    @EnvironmentObject private var identity: IdentityStore
    @Environment(\.dismiss) private var dismiss
    /// Observed so the blocked count beside "Blocked users" updates
    /// when someone is blocked or unblocked.
    @ObservedObject private var moderation = ModerationStore.shared
    @State private var showingOnboarding = false

    var body: some View {
        NavigationStack {
            List {
                if identity.identities.isEmpty {
                    Section {
                        Text("You are browsing without an account. The feed works, but posting, replies, and likes need your Hypersnap ID.")
                        Button("Get started") {
                            showingOnboarding = true
                        }
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    }
                } else if let record = identity.record {
                    // The active account. Tap it to switch, add, or sign out.
                    Section {
                        NavigationLink {
                            AccountsView()
                        } label: {
                            HStack(spacing: 12) {
                                if let pfpURL = identity.profile?.pfpURL {
                                    AsyncImage(url: pfpURL) { image in
                                        image.resizable().scaledToFill()
                                    } placeholder: {
                                        Color.fwPanelSoft
                                    }
                                    .frame(width: 48, height: 48)
                                    .clipShape(Circle())
                                } else {
                                    Image(systemName: "person.crop.circle.fill")
                                        .font(.system(size: 48))
                                        .foregroundStyle(Color.fwMuted)
                                }
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(record.listTitle)
                                        .font(.headline)
                                        .foregroundStyle(Color.fwText)
                                    Text("FID \(record.fid.description)")
                                        .font(.caption)
                                        .foregroundStyle(Color.fwMuted)
                                }
                            }
                        }
                    }

                    Section {
                        NavigationLink {
                            ProfileEditView()
                        } label: {
                            Label("Profile", systemImage: "person.circle")
                        }
                        NavigationLink {
                            AuthorizationView()
                        } label: {
                            HStack {
                                Label("Authorization", systemImage: "checkmark.seal")
                                Spacer()
                                Text(identity.isAuthorized ? "Authorized" : "Not authorized")
                                    .font(.caption)
                                    .foregroundStyle(identity.isAuthorized ? Color.fwLime : Color.fwAccent)
                            }
                        }
                        NavigationLink {
                            RecoveryView()
                        } label: {
                            Label("Recovery", systemImage: "key")
                        }
                        NavigationLink {
                            BlockedUsersView()
                        } label: {
                            HStack {
                                Label("Blocked users", systemImage: "nosign")
                                Spacer()
                                Text("\(moderation.blocked.count)")
                                    .font(.caption)
                                    .foregroundStyle(Color.fwMuted)
                            }
                        }
                    }
                } else {
                    // Signed out, but accounts are saved on this phone.
                    // This branch must exist: without it the panel is
                    // an empty list and there is no way back in.
                    Section {
                        Text("You are signed out. Tap an account to sign back in.")
                        NavigationLink {
                            AccountsView()
                        } label: {
                            Label("Accounts", systemImage: "person.2.circle")
                        }
                        Button("Add account") {
                            showingOnboarding = true
                        }
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Color.fwBackground)
            .navigationTitle("Account")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .sheet(isPresented: $showingOnboarding) {
                OnboardingView()
            }
            .task {
                // So the Authorization row shows the real status without
                // opening it; the detail screen re-checks on its own.
                await identity.refreshAuthorization()
            }
        }
    }
}

/// The block list: who is blocked, with a way to unblock them.
/// Blocking hides an author's casts from the feed, threads, and
/// rooms; unblocking brings them back. Reached from the Account
/// panel's "Blocked users" row.
private struct BlockedUsersView: View {
    @ObservedObject private var moderation = ModerationStore.shared

    var body: some View {
        List {
            if moderation.blocked.isEmpty {
                Section {
                    Text("Nobody is blocked. Long-press a cast and choose Block to hide someone's posts.")
                        .foregroundStyle(Color.fwMuted)
                }
            } else {
                Section {
                    ForEach(moderation.blocked) { user in
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(user.displayName?.isEmpty == false ? user.displayName! : user.username)
                                    .font(.headline)
                                    .foregroundStyle(Color.fwText)
                                Text("@\(user.username) · FID \(user.fid)")
                                    .font(.caption)
                                    .foregroundStyle(Color.fwMuted)
                            }
                            Spacer()
                            Button("Unblock") {
                                moderation.unblock(user.fid)
                            }
                            .foregroundStyle(Color.fwAccent)
                        }
                    }
                } footer: {
                    Text("Blocked users' casts are hidden from the feed, threads, and rooms. Unblocking brings them back.")
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(Color.fwBackground)
        .navigationTitle("Blocked users")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Switch, add, and sign out. Reached from the Account panel's
/// active-account card.
private struct AccountsView: View {
    @EnvironmentObject private var identity: IdentityStore
    @State private var showingOnboarding = false
    @State private var confirmingSignOut = false
    @State private var switchingFID: UInt64?
    @State private var switchError: String?

    var body: some View {
        List {
            Section {
                ForEach(identity.identities, id: \.fid) { account in
                    AccountRowView(
                        account: account,
                        isActive: account.fid == identity.record?.fid,
                        isSwitching: switchingFID == account.fid.value,
                        isDisabled: switchingFID != nil,
                        onSelect: { Task { await switchTo(account) } }
                    )
                }
                Button { showingOnboarding = true } label: {
                    Label("Add account", systemImage: "plus.circle")
                }
                if let switchError {
                    Text(switchError)
                        .font(.caption)
                        .foregroundStyle(Color.fwAccent)
                }
            } header: {
                Text("Accounts")
            } footer: {
                Text("Tap an account to switch to it. Switching asks for Face ID or your passcode.")
            }

            Section {
                Button("Sign out", role: .destructive) {
                    confirmingSignOut = true
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            } footer: {
                Text("Signing out only deactivates this account. Tap the account above to sign back in.")
            }
        }
        .scrollContentBackground(.hidden)
        .background(Color.fwBackground)
        .navigationTitle("Accounts")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Sign out of this account?", isPresented: $confirmingSignOut, titleVisibility: .visible) {
            Button("Sign out", role: .destructive) {
                identity.signOut()
            }
            Button("Cancel", role: .cancel) {}
        }
        .sheet(isPresented: $showingOnboarding) {
            OnboardingView()
        }
    }

    /// Switch to an account from the list. Face ID / passcode gates the
    /// switch (see IdentityStore.switchTo). The sheet stays open so the
    /// user can pick another account; the feed reloads for the new FID
    /// on its own.
    private func switchTo(_ account: IdentityRecord) async {
        guard switchingFID == nil else { return }
        guard account.fid != identity.record?.fid else { return }
        switchingFID = account.fid.value
        switchError = nil
        defer { switchingFID = nil }
        do {
            try await identity.switchTo(fid: account.fid.value)
        } catch {
            switchError = error.localizedDescription
        }
    }
}

/// Photo and display name. Reached from the Account panel's Profile row.
private struct ProfileEditView: View {
    @EnvironmentObject private var identity: IdentityStore
    @State private var pfpURLField = ""
    @State private var pickedPhoto: PhotosPickerItem?
    @State private var photoBusy = false
    @State private var photoStatus: String?
    @State private var displayNameField = ""
    @State private var displayNameBusy = false
    @State private var displayNameError: String?

    var body: some View {
        List {
            Section("Profile photo") {
                HStack(spacing: 12) {
                    PhotosPicker(selection: $pickedPhoto, matching: .images) {
                        ZStack(alignment: .bottomTrailing) {
                            if let pfpURL = identity.profile?.pfpURL {
                                AsyncImage(url: pfpURL) { image in
                                    image.resizable().scaledToFill()
                                } placeholder: {
                                    Color.fwPanelSoft
                                }
                                .frame(width: 64, height: 64)
                                .clipShape(Circle())
                            } else {
                                Image(systemName: "person.crop.circle.fill")
                                    .font(.system(size: 64))
                                    .foregroundStyle(Color.fwMuted)
                            }
                            Image(systemName: "pencil")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(Color.white)
                                .padding(5)
                                .background(Color.fwAccent, in: Circle())
                                .overlay(Circle().stroke(Color.fwBackground, lineWidth: 2))
                        }
                    }
                    .disabled(photoBusy)
                    .accessibilityLabel("Change profile photo")
                    TextField("Paste an image URL", text: $pfpURLField)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .disabled(photoBusy)
                }
                HStack {
                    Button("Use URL") { Task { await setPFPFromURL() } }
                        .disabled(photoBusy || pfpURLField.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    if photoBusy {
                        ProgressView()
                    }
                }
                if let photoStatus {
                    Text(photoStatus)
                        .font(.caption)
                        .foregroundStyle(Color.fwAccent)
                }
            }

            Section("Display name") {
                HStack {
                    TextField("Display name", text: $displayNameField)
                        .disabled(displayNameBusy)
                    Button("Save") { Task { await setDisplayNameFromField() } }
                        .disabled(displayNameBusy || displayNameField.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    if displayNameBusy {
                        ProgressView()
                    }
                }
                if let displayNameError {
                    Text(displayNameError)
                        .font(.caption)
                        .foregroundStyle(Color.fwAccent)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(Color.fwBackground)
        .navigationTitle("Profile")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            // Prefill with the current name once; what the user typed
            // is never overwritten.
            if displayNameField.isEmpty {
                displayNameField = identity.profile?.displayName ?? ""
            }
        }
        .onChange(of: pickedPhoto) { _, item in
            guard let item else { return }
            pickedPhoto = nil
            Task { await uploadPickedPhoto(item) }
        }
    }

    /// Pick a photo from the device, upload it to Castrater, and save
    /// the public URL as the pfp. Uses the images endpoint (live and
    /// verified) because the pfp endpoint /v1/files/pfp returns 404
    /// on the running provider (route not deployed yet, 2026-12-01).
    /// Switch back to uploadPFP when the pfp route is live. The JPEG
    /// is the 512px square crop from ProfilePhotoService, right for a pfp.
    private func uploadPickedPhoto(_ item: PhotosPickerItem) async {
        photoBusy = true
        photoStatus = nil
        defer { photoBusy = false }
        do {
            guard let data = try await item.loadTransferable(type: Data.self),
                  let image = UIImage(data: data),
                  let jpeg = ProfilePhotoService.preparedJPEG(from: image) else {
                photoStatus = "That photo could not be read."
                return
            }
            let url = try await identity.uploadImage(jpeg: jpeg)
            _ = try await identity.setPFP(url: url)
            pfpURLField = ""
        } catch {
            photoStatus = "Could not set the photo: \(error.localizedDescription)"
        }
    }

    /// A pfp the user already has hosted somewhere: its URL goes
    /// straight into the UserDataAdd, no upload.
    private func setPFPFromURL() async {
        let url = pfpURLField.trimmingCharacters(in: .whitespacesAndNewlines)
        guard url.hasPrefix("https://") else {
            photoStatus = "That needs to be a full https:// image link."
            return
        }
        photoBusy = true
        photoStatus = nil
        defer { photoBusy = false }
        do {
            _ = try await identity.setPFP(url: url)
            pfpURLField = ""
        } catch {
            photoStatus = "Could not set the photo: \(error.localizedDescription)"
        }
    }

    /// Save the display name: UserDataAdd type 2. Farcaster caps
    /// display names at 32 characters.
    private func setDisplayNameFromField() async {
        let name = displayNameField.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            displayNameError = "Enter a display name first."
            return
        }
        guard name.count <= 32 else {
            displayNameError = "Display names are at most 32 characters."
            return
        }
        displayNameBusy = true
        displayNameError = nil
        defer { displayNameBusy = false }
        do {
            _ = try await identity.setDisplayName(name)
        } catch {
            displayNameError = "Could not set the display name: \(error.localizedDescription)"
        }
    }
}

/// Whether Final Whistle can post as this account, and the identity
/// behind it. Reached from the Account panel's Authorization row.
private struct AuthorizationView: View {
    @EnvironmentObject private var identity: IdentityStore
    @State private var authorizeBusy = false
    @State private var authorizeError: String?
    @State private var showingHyperpass = false

    var body: some View {
        List {
            Section {
                if !identity.authorizationChecked {
                    HStack {
                        Text("Checking authorization…")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        Spacer()
                        ProgressView()
                    }
                } else {
                    if identity.isAuthorized {
                        Text("Final Whistle can post, reply, like, and recast as this account.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        if let expires = identity.authorizationExpiresAt {
                            LabeledContent("Expires if unused", value: expires.formatted(date: .abbreviated, time: .omitted))
                        }
                    } else if identity.record?.isHyperpass == true {
                        Text("Final Whistle is not authorized to post as this account. Reconnect with Hyperpass to approve it again for 30 days.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("Final Whistle is not authorized to post as this account. Authorizing makes a fresh signer for the app, good for a 30-day window that renews every time you post.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    HStack {
                        // Two separate Buttons with literal titles: a ternary
                        // in the title makes the Button overload ambiguous
                        // (String vs LocalizedStringKey) and the compiler
                        // cannot pick one.
                        if identity.record?.isHyperpass == true {
                            Button("Reconnect with Hyperpass") { showingHyperpass = true }
                        } else if identity.isAuthorized {
                            Button("Re-authorize") { Task { await authorizeApp() } }
                                .disabled(authorizeBusy)
                        } else {
                            Button("Authorize Final Whistle") { Task { await authorizeApp() } }
                                .disabled(authorizeBusy)
                        }
                        if authorizeBusy {
                            ProgressView()
                        }
                    }
                    if let authorizeError {
                        Text(authorizeError)
                            .font(.caption)
                            .foregroundStyle(Color.fwAccent)
                    }
                }
                if let authError = identity.authorizationError {
                    Text("Could not check the authorization: \(authError)")
                        .font(.caption)
                        .foregroundStyle(Color.fwAccent)
                }
            } header: {
                Text("Final Whistle authorization")
            }

            if let record = identity.record {
                Section("Hypersnap identity") {
                    LabeledContent("FID", value: record.fid.description)
                    LabeledContent("Username", value: identity.profile?.username ?? record.fid.fallbackUsername)
                    if let display = identity.profile?.displayName {
                        LabeledContent("Display name", value: display)
                    }
                    LabeledContent("Custody", value: record.custodyAddress)
                    LabeledContent("Signer", value: String(record.signerPublicKeyHex.prefix(16)) + "…")
                    Text("The signer is a rolling 30-day window: it renews every time you post, reply, or like, and only expires after 30 days without use.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    if record.isHyperpass {
                        Text("Connected through Hyperpass. Your account key stays in Hyperpass; this phone holds only the approved signer in its Keychain.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("The custody key and signer seed are stored only in this phone's Keychain. They are never logged or uploaded. The key is only shown when you ask to back it up.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(Color.fwBackground)
        .navigationTitle("Authorization")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showingHyperpass) {
            NavigationStack {
                HyperpassSignInView(onSignedIn: { showingHyperpass = false })
            }
        }
        .task {
            // Check the active account's authorization on the node when
            // the screen opens, so it shows the real status instead of
            // a stale local date.
            await identity.refreshAuthorization()
        }
    }

    /// Authorize (or re-authorize) Final Whistle for the active account.
    /// This is the KeyAdd renewal, framed as authorizing the app: it
    /// makes a fresh signer, so the app can keep posting as the account.
    /// The error is shown as text only in this screen.
    private func authorizeApp() async {
        guard !authorizeBusy else { return }
        authorizeBusy = true
        authorizeError = nil
        defer { authorizeBusy = false }
        do {
            try await identity.authorizeApp()
        } catch {
            authorizeError = error.localizedDescription
        }
    }
}

/// Back up the custody key. Reached from the Account panel's Recovery row.
private struct RecoveryView: View {
    @EnvironmentObject private var identity: IdentityStore
    @State private var showingRecoveryWarning = false
    @State private var recoveryKey: String?
    @State private var recoveryCopied = false
    @State private var recoveryError: String?

    var body: some View {
        List {
            Section {
                Text("Your custody key is the only way back into this FID if you lose this phone. Signing out keeps it in this phone's Keychain, so you can always sign back in here.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                if let recoveryKey {
                    Text(recoveryKey)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                    HStack {
                        Button(recoveryCopied ? "Copied" : "Copy") { copyRecoveryKey() }
                        Spacer()
                        Button("Hide") {
                            self.recoveryKey = nil
                            recoveryCopied = false
                        }
                    }
                } else {
                    Button("Show recovery key") { showingRecoveryWarning = true }
                }
                if let recoveryError {
                    Text(recoveryError)
                        .font(.caption)
                        .foregroundStyle(Color.fwAccent)
                }
            } header: {
                Text("Recovery")
            } footer: {
                Text("There is no word phrase for this key — it was generated as raw bytes, so the private key itself is the backup. Anyone who has it can act as this account.")
            }
        }
        .scrollContentBackground(.hidden)
        .background(Color.fwBackground)
        .navigationTitle("Recovery")
        .navigationBarTitleDisplayMode(.inline)
        .alert("This key controls your FID", isPresented: $showingRecoveryWarning) {
            Button("Show key") { revealRecoveryKey() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The private key for FID \(identity.record?.fid.description ?? "this account") lets anyone post and act as this account, and add new signers. Never share it, never paste it into a website or chat, and store it somewhere only you can reach, like a password manager. If you lose it and lose this phone, the FID is gone for good.")
        }
    }

    /// Reveal the custody private key after the warning alert. The key
    /// is never logged; it only lives in this view's state until hidden
    /// or the sheet is dismissed. A brought-your-own FID has no custody
    /// key on this phone (signer only), so there is nothing to show.
    private func revealRecoveryKey() {
        recoveryError = nil
        recoveryCopied = false
        do {
            recoveryKey = try identity.custodyPrivateKeyHex()
        } catch KeychainStore.KeychainError.notFound {
            recoveryError = "No custody key is stored on this phone — this FID was signed in with a signer only, so there is nothing to back up here."
        } catch {
            recoveryError = "Could not load the recovery key: \(error.localizedDescription)"
        }
    }

    private func copyRecoveryKey() {
        guard let recoveryKey else { return }
        UIPasteboard.general.string = recoveryKey
        recoveryCopied = true
    }
}
