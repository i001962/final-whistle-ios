import Foundation
import UIKit

/// Uploads a picked photo to Castrater Storage's Final Whistle
/// image endpoint and returns its public URL, so the URL can go
/// into a cast as an image embed. The full contract lives in
/// docs/image-upload-api.md — this file implements the app side
/// of it.
///
/// A message image has to live somewhere public first. This
/// endpoint is that somewhere: one image per FID and content hash,
/// no payment, the operator covers the storage. The API key
/// identifies the app; the FID's signer signature is what
/// authorizes an upload for a given FID. The key ships in the
/// build via Secrets.swift (gitignored, never committed) — see
/// Secrets.example.swift. It is the same key as the pfp endpoint.
enum ImageUploadService {
    static let imagesEndpoint = URL(string: "https://storage.castrater.xyz/v1/files/images")!

    /// The exact bytes the FID's signer signs: binds the upload to
    /// one FID and one exact image. The server verifies this against
    /// the signer public key registered for the FID on Hypersnap.
    static func signatureMessage(fid: UInt64, sha256Hex: String) -> Data {
        Data("final-whistle-image:\(fid):\(sha256Hex)".utf8)
    }

    /// Shrink a picked photo to a 2048px JPEG, keeping its aspect
    /// ratio. Message photos are shown large in the feed, so 2048
    /// keeps them sharp without sending a multi-megabyte original.
    /// A photo already smaller than that is kept as-is, just
    /// re-encoded as JPEG. This is not a square crop like the pfp
    /// prep: a message photo keeps its own shape.
    /// Keep the multipart body below the provider's 5 MB file limit.
    /// A few detailed camera-roll photos can exceed that limit even
    /// after the first 2048px JPEG pass, so reduce quality and then
    /// dimensions until the bytes fit with room for multipart fields.
    static let maxUploadBytes = 4_700_000

    static func preparedJPEG(from image: UIImage) -> Data? {
        let size = image.size
        guard size.width > 0, size.height > 0 else { return nil }

        let qualities: [CGFloat] = [0.85, 0.76, 0.67, 0.58]
        var maxEdge: CGFloat = 2048

        for _ in 0..<4 {
            let scale = min(1, maxEdge / max(size.width, size.height))
            let scaled = CGSize(width: size.width * scale, height: size.height * scale)
            let renderer = UIGraphicsImageRenderer(size: scaled)
            let resized = renderer.image { _ in
                image.draw(in: CGRect(origin: .zero, size: scaled))
            }

            for quality in qualities {
                guard let jpeg = resized.jpegData(compressionQuality: quality) else { continue }
                if jpeg.count <= maxUploadBytes { return jpeg }
            }
            maxEdge *= 0.8
        }

        return nil
    }

    /// The image multipart body, kept pure so the tests can check
    /// its shape without touching the network.
    static func imageMultipartBody(
        jpeg: Data, fid: UInt64, signerPublicKeyHex: String,
        sha256Hex: String, signatureHex: String, boundary: String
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
        body.append(Data("Content-Disposition: form-data; name=\"file\"; filename=\"image.jpg\"\r\n".utf8))
        body.append(Data("Content-Type: image/jpeg\r\n\r\n".utf8))
        body.append(jpeg)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        return body
    }

    /// Upload the prepared JPEG as this FID's message image.
    /// Returns the public URL, stable per FID and content hash:
    /// uploading the same bytes again returns the same URL.
    static func uploadImage(
        jpeg: Data, fid: UInt64, signerPublicKeyHex: String,
        sha256Hex: String, signatureHex: String
    ) async throws -> String {
        guard !Secrets.pfpAPIKey.isEmpty else { throw UploadError.notConfigured }
        var request = URLRequest(url: imagesEndpoint)
        request.httpMethod = "POST"
        request.setValue("Bearer \(Secrets.pfpAPIKey)", forHTTPHeaderField: "Authorization")
        let boundary = "fw-\(UUID().uuidString)"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        let (data, response) = try await URLSession.shared.upload(
            for: request,
            from: imageMultipartBody(
                jpeg: jpeg, fid: fid, signerPublicKeyHex: signerPublicKeyHex,
                sha256Hex: sha256Hex, signatureHex: signatureHex, boundary: boundary
            )
        )
        guard let http = response as? HTTPURLResponse else {
            throw UploadError.invalidResponse
        }
        guard (200...299).contains(http.statusCode) else {
            struct ServerErrorResponse: Decodable {
                let message: String?
                let error: String?
            }
            let serverError = try? JSONDecoder().decode(ServerErrorResponse.self, from: data)
            let message = serverError?.message ?? serverError?.error
            throw UploadError.server(statusCode: http.statusCode, message: message)
        }

        struct ImageUploadResponse: Decodable {
            let url: String
        }
        guard let decoded = try? JSONDecoder().decode(ImageUploadResponse.self, from: data),
              let url = URL(string: decoded.url),
              url.scheme?.lowercased() == "https",
              url.host != nil else {
            throw UploadError.missingLink(statusCode: http.statusCode)
        }
        return decoded.url
    }

    enum UploadError: Error, LocalizedError {
        case notConfigured
        case invalidResponse
        case server(statusCode: Int, message: String?)
        case missingLink(statusCode: Int)

        var errorDescription: String? {
            switch self {
            case .notConfigured:
                return "Photo upload is not configured yet (no API key in this build)."
            case .invalidResponse:
                return "The storage server returned an invalid response."
            case let .server(statusCode, message):
                if let message, !message.isEmpty {
                    return "Photo upload failed (HTTP \(statusCode)): \(message)"
                }
                return "Photo upload failed (HTTP \(statusCode))."
            case let .missingLink(statusCode):
                return "The storage server returned HTTP \(statusCode) without a valid image link."
            }
        }
    }
}
