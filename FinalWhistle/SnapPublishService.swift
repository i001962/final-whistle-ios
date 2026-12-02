// SnapPublishService.swift
//
// Publishes snap JSONs to Castrater Storage as part of the compose flow,
// so a snap is a real file at a public URL instead of a JSON spoofed from
// the app bundle. The embed in the posted cast points at the Castrater URL.
//
// This uses the same service-account pattern as the PFP and message-image
// uploads: the Final Whistle space API key (Bearer, in Secrets.swift)
// plus the posting FID's signer signature. No payment, no wallet, no
// Base. The provider endpoint is POST /v1/files/json (added to the
// provider alongside /v1/files/images): the snap JSON is bound to the
// creator's FID by an Ed25519 signature over
// `final-whistle-json:{fid}:{sha256}`, content-addressed by (fid, sha256),
// so re-uploading the same JSON returns the same public URL. JSON only,
// max 64 KiB.
//
// The app-side signing mirrors ImageUploadService: IdentityStore signs
// the message with the FID's signer seed and calls `uploadJSON` here
// with the signature.

import Foundation

// MARK: - Snap JSON (the file published to Castrater)

/// The JSON we publish for a snap. One file per snap instance.
/// Score Square carries the match; the Poll carries its SnapScript source.
/// This is our own format, not the FIP SnapResponse: Score Square is a
/// native SwiftUI snap (no bytecode, no `ui` spec) and the Poll's source
/// is SnapScript text, neither of which fits `SnapResponse` cleanly.
struct PublishedSnapJSON: Codable {
    var id: String
    var title: String
    var match: ScoreSquareMatchJSON?
    var source: String?

    struct ScoreSquareMatchJSON: Codable {
        var home: String
        var away: String
        var creator: UInt64?
    }
}

enum SnapPublishService {
    static let jsonEndpoint = URL(string: "https://storage.castrater.xyz/v1/files/json")!

    enum PublishError: Error, LocalizedError {
        case notConfigured
        case uploadFailed(String)
        case noPublicURL

        var errorDescription: String? {
            switch self {
            case .notConfigured:
                return "Snap uploads are not configured."
            case .uploadFailed(let m):
                return m.isEmpty ? "The snap upload failed." : m
            case .noPublicURL:
                return "The snap uploaded but no public link came back."
            }
        }
    }

    /// The exact bytes the FID's signer signs: binds the upload to one
    /// FID and one exact snap JSON. The server verifies this against
    /// the signer public key registered for the FID on Hypersnap.
    static func signatureMessage(fid: UInt64, sha256Hex: String) -> Data {
        Data("final-whistle-json:\(fid):\(sha256Hex)".utf8)
    }

    /// The JSON multipart body, kept pure so its shape can be checked
    /// without touching the network.
    static func jsonMultipartBody(
        data: Data, filename: String, fid: UInt64,
        signerPublicKeyHex: String, sha256Hex: String, signatureHex: String,
        boundary: String
    ) -> Data {
        var body = Data()
        func field(_ name: String, _ value: String) {
            body.append(Data("--\(boundary)\r\n".utf8))
            body.append(Data("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n".utf8))
            body.append(Data("\(value)\r\n".utf8))
        }
        field("fid", "\(fid)")
        field("signer_public_key", signerPublicKeyHex)
        field("sha256", sha256Hex)
        field("signature", signatureHex)
        body.append(Data("--\(boundary)\r\n".utf8))
        body.append(Data("Content-Disposition: form-data; name=\"file\"; filename=\"\(filename)\"\r\n".utf8))
        body.append(Data("Content-Type: application/json\r\n\r\n".utf8))
        body.append(data)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        return body
    }

    /// Upload the snap JSON as this FID's snap file. Returns the public
    /// URL, stable per FID and content hash: uploading the same bytes
    /// again returns the same URL.
    static func uploadJSON(
        data: Data, filename: String, fid: UInt64,
        signerPublicKeyHex: String, sha256Hex: String, signatureHex: String
    ) async throws -> URL {
        guard !Secrets.pfpAPIKey.isEmpty else { throw PublishError.notConfigured }
        var request = URLRequest(url: jsonEndpoint)
        request.httpMethod = "POST"
        request.setValue("Bearer \(Secrets.pfpAPIKey)", forHTTPHeaderField: "Authorization")
        let boundary = "fw-\(UUID().uuidString)"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        let (responseData, response) = try await URLSession.shared.upload(
            for: request,
            from: jsonMultipartBody(
                data: data, filename: filename, fid: fid,
                signerPublicKeyHex: signerPublicKeyHex, sha256Hex: sha256Hex,
                signatureHex: signatureHex, boundary: boundary
            )
        )
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            throw PublishError.uploadFailed(serverMessage(from: responseData) ?? "The snap upload failed (HTTP \(status)).")
        }
        struct JSONUploadResponse: Decodable {
            let url: String
        }
        guard let decoded = try? JSONDecoder().decode(JSONUploadResponse.self, from: responseData),
              let url = URL(string: decoded.url), decoded.url.hasPrefix("https://") else {
            throw PublishError.noPublicURL
        }
        return url
    }

    /// The server's own error text, if it sent one. The provider
    /// answers errors as {"error": ..., "message": ...}.
    private static func serverMessage(from data: Data) -> String? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        if let m = obj["message"] as? String, !m.isEmpty { return m }
        if let e = obj["error"] as? String, !e.isEmpty { return e }
        return nil
    }

    // MARK: Snap JSON builders

    /// The Score Square JSON for a match. Filename is per match so a
    /// re-post of the same match reuses the same file.
    static func scoreSquareJSON(home: Club, away: Club, creator: UInt64?) throws -> (data: Data, filename: String) {
        let snap = PublishedSnapJSON(
            id: "score-square",
            title: "Score Square",
            match: PublishedSnapJSON.ScoreSquareMatchJSON(home: home.code, away: away.code, creator: creator),
            source: nil
        )
        let data = try JSONEncoder().encode(snap)
        let filename = "score-square-\(home.code)-\(away.code).json"
        return (data, filename)
    }

    /// The Poll JSON (the bundled SnapScript source). Static content, so
    /// the same file is reused every time.
    static func pollJSON(source: String) throws -> (data: Data, filename: String) {
        let snap = PublishedSnapJSON(id: "poll", title: "Poll", match: nil, source: source)
        let data = try JSONEncoder().encode(snap)
        return (data, "poll.json")
    }
}
