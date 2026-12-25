import AuthenticationServices
import SwiftUI
import UIKit

/// Sign into Hypersnap, powered by Hyperpass.
///
/// The handoff is deliberately narrow. Final Whistle generates a fresh
/// Ed25519 signer on this phone and sends Hyperpass only its public key.
/// The user approves that public key in the system browser sheet, where
/// their synced passkey unlocks custody on the Hyperpass origin. Custody
/// signs KEY_ADD only. No custody key, seed phrase, backup, or signer
/// seed ever enters or leaves this app in the wrong direction: the
/// private signer seed is generated here, stays in the Keychain, and
/// only the approval and FID come back.
///
/// New users get their ID first, in Hyperpass, where profile name and
/// picture come before anything else. That step is separate from the
/// pairing request on purpose: pairing requests expire in five minutes,
/// and the approval panel is for approving, not for creating an ID.
/// Once the ID exists, connecting Final Whistle is one approval.
enum HyperpassService {
    static let origin = URL(string: "https://hyperpass.castrater.xyz")!
    static let scopes = [
        "cast.publish", "cast.remove",
        "reaction.like", "reaction.remove",
        "link.follow", "link.unfollow",
        "profile.update",
    ]
    static let durationDays = 30

    struct PairingRequest: Encodable {
        let pubkey: String
        let app: String
        let context: String
        let scopes: [String]
        let durationDays: Int
    }

    struct PairingCreated: Decodable {
        let id: String
        let approveUrl: String
        let expires: Double?
    }

    struct PairingStatus: Decodable {
        let status: String
        let fid: UInt64?

        enum CodingKeys: String, CodingKey { case status, fid }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            status = try container.decode(String.self, forKey: .status)
            // The pairing server stores fid as a string. Accept both
            // shapes: decoding only a number made every approved
            // response throw, and the poll swallowed it forever, so
            // the sheet never returned to the app.
            if let number = try? container.decodeIfPresent(UInt64.self, forKey: .fid) {
                fid = number
            } else if let text = try? container.decodeIfPresent(String.self, forKey: .fid) {
                fid = UInt64(text)
            } else {
                fid = nil
            }
        }
    }

    enum ServiceError: Error, LocalizedError {
        case badResponse
        case badField(String)
        case http(Int)
        case rateLimited(Int)
        case denied
        case expired
        case cancelled
        case freshSigner

        var errorDescription: String? {
            switch self {
            case .badResponse:
                return "Hyperpass sent a response Final Whistle could not read. Try again."
            case .badField(let field):
                return "Hyperpass sent a response Final Whistle could not read (\(field)). Nothing was granted. Screenshot this and try again."
            case .http(let code):
                return "Hyperpass could not start sign-in (error \(code)). Try again in a minute."
            case .rateLimited(let seconds):
                return "Too many sign-in attempts in a row. Wait about \(seconds) seconds, then tap Use my Hypersnap ID again. Nothing was granted."
            case .denied:
                return "Nothing was granted. You can try again when you are ready."
            case .expired:
                return "That approval expired before it finished. Try again."
            case .cancelled:
                return "Sign-in was cancelled. Nothing was granted."
            case .freshSigner:
                return "That signer belongs to another account. Try again and Final Whistle will make a fresh one."
            }
        }
    }

    /// Reuse a live pairing request for the same signer instead of
    /// creating a new one on every tap. The server caps request
    /// creation at 3 per 5 minutes per signer public key, and the
    /// pending signer is deliberately reused across retries, so
    /// recreating the request each time burns that cap and the user
    /// gets a 429 for doing the normal thing.
    private static func cachedRequest(signerPublicKeyHex: String) -> PairingCreated? {
        let defaults = UserDefaults.standard
        guard defaults.string(forKey: "hyperpassPairingPubkey") == signerPublicKeyHex,
              let id = defaults.string(forKey: "hyperpassPairingId"),
              let approveUrl = defaults.string(forKey: "hyperpassPairingApproveUrl") else {
            return nil
        }
        let expires = defaults.double(forKey: "hyperpassPairingExpires")
        guard expires > Date().timeIntervalSince1970 + 30 else { return nil }
        return PairingCreated(id: id, approveUrl: approveUrl, expires: expires * 1000)
    }

    static func clearCachedRequest() {
        let defaults = UserDefaults.standard
        for key in ["hyperpassPairingPubkey", "hyperpassPairingId",
                    "hyperpassPairingApproveUrl", "hyperpassPairingExpires"] {
            defaults.removeObject(forKey: key)
        }
    }

    static func fieldName(_ error: Error) -> String {
        guard let decodeError = error as? DecodingError else { return "unknown" }
        let context: DecodingError.Context
        switch decodeError {
        case .typeMismatch(_, let ctx), .valueNotFound(_, let ctx),
             .keyNotFound(_, let ctx), .dataCorrupted(let ctx):
            context = ctx
        @unknown default:
            return "unknown"
        }
        let path = context.codingPath.map { key in
            key.intValue.map { "[\($0)]" } ?? key.stringValue
        }.joined(separator: ".")
        return path.isEmpty ? context.debugDescription : path
    }

    static func createRequest(signerPublicKeyHex: String) async throws -> PairingCreated {
        if let cached = cachedRequest(signerPublicKeyHex: signerPublicKeyHex) {
            return cached
        }
        let body = PairingRequest(
            pubkey: signerPublicKeyHex,
            app: "Final Whistle",
            // Plain context, not a URL: a URL context makes Hyperpass
            // redirect the sheet there after approval. The app polls
            // and dismisses the sheet itself instead.
            context: "Final Whistle iOS app",
            scopes: scopes,
            durationDays: durationDays
        )
        var request = URLRequest(url: origin.appendingPathComponent("api/pairing-signer/request"))
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("FinalWhistle-iOS/1.0", forHTTPHeaderField: "User-Agent")
        request.httpBody = try JSONEncoder().encode(body)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw ServiceError.badResponse }
        if http.statusCode == 429 {
            struct RateLimited: Decodable { let retryAfterSeconds: Int? }
            let wait = (try? JSONDecoder().decode(RateLimited.self, from: data))?.retryAfterSeconds ?? 60
            throw ServiceError.rateLimited(max(wait, 5))
        }
        guard (200...299).contains(http.statusCode) else { throw ServiceError.http(http.statusCode) }
        let created: PairingCreated
        do {
            created = try JSONDecoder().decode(PairingCreated.self, from: data)
        } catch {
            throw ServiceError.badField(fieldName(error))
        }
        guard let approve = URL(string: created.approveUrl),
              approve.scheme == "https",
              approve.host == origin.host else {
            throw ServiceError.badResponse
        }
        let defaults = UserDefaults.standard
        defaults.set(signerPublicKeyHex, forKey: "hyperpassPairingPubkey")
        defaults.set(created.id, forKey: "hyperpassPairingId")
        defaults.set(created.approveUrl, forKey: "hyperpassPairingApproveUrl")
        // Server expires is epoch milliseconds. Cache a little short
        // of it so a reused request is never already dead.
        defaults.set(min((created.expires ?? 0) / 1000 - 15, Date().timeIntervalSince1970 + 240), forKey: "hyperpassPairingExpires")
        return created
    }

    static func status(id: String) async throws -> PairingStatus {
        var request = URLRequest(
            url: origin.appendingPathComponent("api/pairing-signer/\(id)")
        )
        request.timeoutInterval = 20
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("FinalWhistle-iOS/1.0", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw ServiceError.badResponse }
        guard (200...299).contains(http.statusCode) else { throw ServiceError.http(http.statusCode) }
        do {
            return try JSONDecoder().decode(PairingStatus.self, from: data)
        } catch {
            throw ServiceError.badField(fieldName(error))
        }
    }
}

/// The system browser sheet. This is the Apple-native surface for a
/// passkey: Safari-backed, so the synced iCloud Keychain passkey for
/// Hyperpass works with Face ID, and the app never sees the passkey,
/// the custody key, or anything typed in the sheet. A WKWebView would
/// break passkeys and trap the user in an in-app browser, so it is
/// never used for sign-in.
@MainActor
final class HyperpassWebSession: NSObject, ASWebAuthenticationPresentationContextProviding {
    private var session: ASWebAuthenticationSession?
    private var programmaticCancel = false
    private(set) var finished = false
    private(set) var userCancelled = false

    func start(url: URL) {
        finished = false
        userCancelled = false
        programmaticCancel = false
        let session = ASWebAuthenticationSession(
            url: url,
            callback: .customScheme("finalwhistle")
        ) { [weak self] _, error in
            Task { @MainActor in
                guard let self else { return }
                self.finished = true
                if !self.programmaticCancel, error != nil {
                    self.userCancelled = true
                }
            }
        }
        session.presentationContextProvider = self
        // Not ephemeral: the Hyperpass session and the synced passkey
        // must survive from getting an ID to approving Final Whistle.
        session.prefersEphemeralWebBrowserSession = false
        self.session = session
        if !session.start() {
            finished = true
            userCancelled = true
        }
    }

    /// Dismiss because the app already knows the outcome from polling.
    func dismiss() {
        programmaticCancel = true
        session?.cancel()
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        for scene in scenes {
            if let window = scene.windows.first(where: { $0.isKeyWindow }) {
                return window
            }
        }
        // The user just tapped Connect in the foreground app, so a
        // window scene exists. UIWindow() with no scene is deprecated
        // in iOS 26.
        let scene = scenes.first!
        return scene.windows.first ?? UIWindow(windowScene: scene)
    }
}

/// One thing at a time. The user never sees a FID, a signer, a scope
/// list, or a key. They see: get an ID, connect Final Whistle, done.
/// Completed steps disappear instead of stacking up as forms.
struct HyperpassSignInView: View {
    @EnvironmentObject private var identity: IdentityStore
    let onSignedIn: () -> Void

    enum Step {
        case choose
        case getID
        case connectReady
        case connecting
        case done
    }

    @State private var step: Step = .choose
    @State private var busy = false
    @State private var statusText = ""
    @State private var errorText: String?
    @State private var webSession = HyperpassWebSession()

    var body: some View {
        Form {
            switch step {
            case .choose:
                chooseSection
            case .getID:
                getIDSection
            case .connectReady:
                connectReadySection
            case .connecting:
                connectingSection
            case .done:
                doneSection
            }
            if let errorText {
                Section {
                    Text(errorText)
                        .font(.footnote)
                        .foregroundStyle(Color.fwAccent)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(Color.fwBackground)
        .navigationTitle("Sign in")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var chooseSection: some View {
        Section {
            Text("Post, reply, like, and follow as yourself.")
                .font(.headline)
                .foregroundStyle(Color.fwText)
            Text("Pick any of your Hypersnap IDs, even one you created on another device. Your existing Farcaster ID counts. No seed phrase to type here.")
                .font(.footnote)
                .foregroundStyle(Color.fwMuted)
            Button {
                Task { await connect() }
            } label: {
                Text("Use my Hypersnap ID")
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.borderedProminent)
            .tint(Color.fwAccent)
            .disabled(busy)
            Button("Create my Hypersnap ID") {
                errorText = nil
                step = .getID
            }
            .frame(maxWidth: .infinity, minHeight: 44)
        } footer: {
            Text("Sign into Hypersnap, powered by Hyperpass.")
        }
    }

    private var getIDSection: some View {
        Section {
            Text("First, your name and picture.")
                .font(.headline)
                .foregroundStyle(Color.fwText)
            Text("Hyperpass will ask for a display name and picture, then set up your passkey with Face ID. Save your backup if it asks. Final Whistle never sees any of that.")
                .font(.footnote)
                .foregroundStyle(Color.fwMuted)
            Button {
                Task { await getID() }
            } label: {
                Text("Continue")
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.borderedProminent)
            .tint(Color.fwAccent)
            .disabled(busy)
            Button("Use my Hypersnap ID") {
                Task { await connect() }
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .disabled(busy)
        }
    }

    private var connectReadySection: some View {
        Section {
            Text("Now connect Final Whistle.")
                .font(.headline)
                .foregroundStyle(Color.fwText)
            Text("Pick your ID and approve once with Face ID. Final Whistle can then post, like, follow, and update your profile for 30 days. Revoke anytime in Hyperpass.")
                .font(.footnote)
                .foregroundStyle(Color.fwMuted)
            Button {
                Task { await connect() }
            } label: {
                Text("Connect Final Whistle")
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.borderedProminent)
            .tint(Color.fwAccent)
            .disabled(busy)
            Button("Back") {
                errorText = nil
                step = .choose
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .disabled(busy)
        }
    }

    private var connectingSection: some View {
        Section {
            HStack(spacing: 12) {
                ProgressView()
                Text(statusText.isEmpty ? "Waiting for approval…" : statusText)
                    .foregroundStyle(Color.fwText)
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            Text("Approve in the sheet above. This screen finishes on its own.")
                .font(.footnote)
                .foregroundStyle(Color.fwMuted)
        }
    }

    private var doneSection: some View {
        Section {
            Text("You're in.")
                .font(.headline)
                .foregroundStyle(Color.fwText)
            if let name = identity.profile?.displayName ?? identity.record?.displayName {
                Text("Posting as \(name).")
                    .font(.footnote)
                    .foregroundStyle(Color.fwMuted)
            }
            Button {
                onSignedIn()
            } label: {
                Text("Start posting")
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.borderedProminent)
            .tint(Color.fwAccent)
        }
    }

    /// Open Hyperpass to create the ID. The app cannot see inside the
    /// sheet, so when it closes the flow moves to the one next step
    /// and offers a way back if the ID is not finished yet.
    private func getID() async {
        guard !busy else { return }
        busy = true
        errorText = nil
        defer { busy = false }
        webSession.start(url: HyperpassService.origin.appendingPathComponent("auth"))
        while !webSession.finished && !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        step = .connectReady
    }

    private func connect() async {
        guard !busy else { return }
        busy = true
        errorText = nil
        let returnStep = step
        step = .connecting
        statusText = "Preparing sign-in…"
        defer { busy = false }
        do {
            // One automatic retry with a fresh signer: Hyperpass says
            // fresh-signer when the first public key was claimed by a
            // different account during approval.
            for attempt in 0..<2 {
                do {
                    try await connectOnce(rotateSigner: attempt > 0)
                    step = .done
                    return
                } catch HyperpassService.ServiceError.freshSigner where attempt == 0 {
                    statusText = "Making a fresh sign-in key…"
                    continue
                }
            }
        } catch {
            errorText = error is DecodingError
                ? "Final Whistle could not read the response (\(HyperpassService.fieldName(error))). Nothing was granted. Screenshot this and try again."
                : error.localizedDescription
            step = returnStep == .connecting ? .choose : returnStep
        }
    }

    private func connectOnce(rotateSigner: Bool) async throws {
        let signer = try identity.pendingHyperpassSigner(rotate: rotateSigner)
        let created = try await HyperpassService.createRequest(
            signerPublicKeyHex: signer.publicKey.hexString
        )
        guard let approveURL = URL(string: created.approveUrl) else {
            throw HyperpassService.ServiceError.badResponse
        }
        statusText = "Approve with Face ID…"
        webSession.start(url: approveURL)
        // Poll while the sheet is open. Approved is only reported by
        // Hyperpass after the signer is live, and the app verifies it
        // again on the node before saving anything.
        let deadline = Date().addingTimeInterval(5 * 60)
        var pollErrors = 0
        while Date() < deadline {
            if webSession.finished && webSession.userCancelled {
                throw HyperpassService.ServiceError.cancelled
            }
            let status: HyperpassService.PairingStatus
            do {
                status = try await HyperpassService.status(id: created.id)
            } catch {
                // A dropped poll must not kill an approval the user
                // is completing in the sheet. Keep waiting, but a
                // response that never decodes must surface, not spin
                // until expiry with the sheet stuck open.
                pollErrors += 1
                if pollErrors > 5 {
                    webSession.dismiss()
                    throw error
                }
                try await Task.sleep(nanoseconds: 2_000_000_000)
                continue
            }
            pollErrors = 0
            switch status.status {
            case "approved":
                HyperpassService.clearCachedRequest()
                guard let fid = status.fid else {
                    throw HyperpassService.ServiceError.badResponse
                }
                webSession.dismiss()
                statusText = "Finishing sign-in…"
                try await identity.addHyperpassAccount(
                    fid: fid,
                    signerSeed: signer.seed,
                    signerPublicKey: signer.publicKey
                )
                return
            case "denied":
                HyperpassService.clearCachedRequest()
                webSession.dismiss()
                throw HyperpassService.ServiceError.denied
            case "expired":
                HyperpassService.clearCachedRequest()
                webSession.dismiss()
                throw HyperpassService.ServiceError.expired
            case "fresh-signer":
                HyperpassService.clearCachedRequest()
                webSession.dismiss()
                throw HyperpassService.ServiceError.freshSigner
            default:
                break
            }
            try await Task.sleep(nanoseconds: 2_000_000_000)
        }
        webSession.dismiss()
        throw HyperpassService.ServiceError.expired
    }
}
