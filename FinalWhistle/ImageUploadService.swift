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
    static func preparedJPEG(from image: UIImage) -> Data? {
        let maxEdge: CGFloat = 2048
        let size = image.size
        guard size.width > 0, size.height > 0 else { return nil }
        let scale = min(1, maxEdge / max(size.width, size.height))
        let scaled = CGSize(width: size.width * scale, height: size.height * scale)
        let renderer = UIGraphicsImageRenderer(size: scaled)
        let resized = renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: scaled))
        }
        return resized.jpegData(compressionQuality: 0.85)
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
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw UploadError.badResponse
        }
        struct ImageUploadResponse: Decodable {
            let url: String
        }
        guard let decoded = try? JSONDecoder().decode(ImageUploadResponse.self, from: data),
              decoded.url.hasPrefix("https://") else {
            throw UploadError.badResponse
        }
        return decoded.url
    }

    enum UploadError: Error, LocalizedError {
        case notConfigured
        case badResponse

        var errorDescription: String? {
            switch self {
            case .notConfigured:
                return "Photo upload is not configured yet (no API key in this build)."
            case .badResponse:
                return "The photo upload did not return a link."
            }
        }
    }
}
