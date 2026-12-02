// SnapPublishService.swift
//
// Publishes snap JSONs to Castrater Storage as part of the compose flow,
// so a snap is a real file at a public URL instead of a JSON spoofed from
// the app bundle. The embed in the posted cast points at the Castrater URL.
//
// Flow (x402 v2, "exact" scheme, EIP-3009 TransferWithAuthorization):
//   1. POST the file to /v1/files -> HTTP 402, challenge in the
//      `payment-required` response header (base64 JSON).
//   2. Build the EIP-3009 authorization (from = this app's snap wallet,
//      to = challenge payTo, value = challenge amount) and sign it with
//      the EIP-712 domain from the challenge's `extra` (USDC: name
//      "USD Coin", version "2", chainId 8453, verifyingContract = asset).
//   3. Retry the POST with a base64 `PAYMENT-SIGNATURE` header carrying
//      the x402 v2 payload (x402Version, resource, accepted, payload,
//      extensions.payment-identifier) and parse the public URL out of
//      the response (or follow the `upload` object and PUT the bytes).
//
// The snap wallet is an app-owned secp256k1 Ethereum wallet, generated on
// first use and stored in the Keychain (account "snap-upload-wallet").
// It pays $0.03 USDC on Base per snap file. It is NOT a Farcaster custody
// key and it is NOT the user's Privy wallet. Fund it once with a little
// USDC on Base (the address is exposed via `SnapWallet.address()`);
// $1 covers ~33 snap publishes. If it is empty the upload fails with a
// clear error naming the address to fund.
//
// Verified against the live endpoint 2026-12-02: POST /v1/files returns
// 402 with a `payment-required` header (base64 x402 v2 challenge:
// scheme "exact", network "eip155:8453", amount "30000", asset USDC
// 0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913, payTo
// 0xa21e61165a97cba8e02558ece645da45ae4eaf0a, extra name "USD Coin"
// version "2", extensions.payment-identifier required, id 16-128 chars).
// The x402 v2 payload shape (four fields, not three) and the EIP-3009
// signing follow the x402 v2 spec: {x402Version, resource, accepted,
// payload{signature, authorization}} plus extensions.

import Foundation
import Security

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

// MARK: - Snap wallet (app-owned, x402 payer)

/// An app-owned Ethereum wallet that pays the $0.03 x402 per snap file.
/// Generated on first use, kept in the Keychain. Fund with USDC on Base.
enum SnapWallet {
    static let keychainAccount = "snap-upload-wallet"
    static let chainId: UInt64 = 8453 // Base

    enum WalletError: Error, LocalizedError {
        case noKey
        case invalidKey

        var errorDescription: String? {
            switch self {
            case .noKey: return "Snap wallet is missing."
            case .invalidKey: return "Snap wallet key is invalid."
            }
        }
    }

    /// The wallet's private key (32 bytes), generating and saving it on
    /// first use. Never log it. It lives in the Keychain, not in a file.
    static func privateKey() throws -> Data {
        if let key = try? KeychainStore.load(account: keychainAccount), key.count == 32 {
            return key
        }
        let key = try CustodyKeys.generatePrivateKey()
        try KeychainStore.save(key, account: keychainAccount)
        return key
    }

    /// The wallet's Ethereum address (0x...). This is the address to fund
    /// with USDC on Base. Show it in the UI when an upload fails for funds.
    static func address() throws -> String {
        try CustodyKeys.address(privateKey: privateKey())
    }
}

// MARK: - x402 / EIP-3009

enum SnapPublishService {
    static let filesEndpoint = URL(string: "https://storage.castrater.xyz/v1/files")!

    enum PublishError: Error, LocalizedError {
        case notSnapJSON
        case uploadFailed(String)
        case paymentFailed(String)
        case noPublicURL
        case walletEmpty(address: String)

        var errorDescription: String? {
            switch self {
            case .notSnapJSON:
                return "That is not a snap file."
            case .uploadFailed(let m):
                return m.isEmpty ? "The snap upload failed." : m
            case .paymentFailed(let m):
                return m.isEmpty ? "The snap payment failed." : m
            case .noPublicURL:
                return "The snap uploaded but no public link came back."
            case .walletEmpty(let address):
                return "The snap wallet is empty. Send a little USDC on Base to \(address) and try again."
            }
        }
    }

    // MARK: EIP-712 domain with verifyingContract (USDC)

    /// EIP-712 domain separator for a domain with name, version, chainId
    /// AND verifyingContract. `Ethereum.domainSeparator` covers only the
    /// three-field domain (Farcaster); USDC's EIP-3009 domain is the
    /// four-field form, so it is built here, not by editing that helper.
    /// domainSeparator = keccak256(abiEncode(
    ///   keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)"),
    ///   keccak256(name), keccak256(version), chainId, verifyingContract))
    static func domainSeparatorWithContract(
        name: String, version: String, chainId: UInt64, verifyingContract: String
    ) -> Data {
        let typeHash = Ethereum.keccak256(Data(
            "EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)".utf8
        ))
        var encoded = Data()
        encoded.append(typeHash)
        encoded.append(Ethereum.keccak256(Data(name.utf8)))
        encoded.append(Ethereum.keccak256(Data(version.utf8)))
        encoded.append(Ethereum.abiEncodeUint256(chainId))
        encoded.append(Ethereum.abiEncodeAddress(verifyingContract))
        return Ethereum.keccak256(encoded)
    }

    /// Struct hash for
    /// TransferWithAuthorization(address from,address to,uint256 value,
    /// uint256 validAfter,uint256 validBefore,bytes32 nonce).
    static func transferWithAuthorizationStructHash(
        from: String, to: String, value: UInt64,
        validAfter: UInt64, validBefore: UInt64, nonce: Data
    ) -> Data {
        let typeHash = Ethereum.keccak256(Data(
            "TransferWithAuthorization(address from,address to,uint256 value,uint256 validAfter,uint256 validBefore,bytes32 nonce)".utf8
        ))
        var encoded = Data()
        encoded.append(typeHash)
        encoded.append(Ethereum.abiEncodeAddress(from))
        encoded.append(Ethereum.abiEncodeAddress(to))
        encoded.append(Ethereum.abiEncodeUint256(value))
        encoded.append(Ethereum.abiEncodeUint256(validAfter))
        encoded.append(Ethereum.abiEncodeUint256(validBefore))
        encoded.append(Ethereum.abiEncodeBytes32(nonce))
        return Ethereum.keccak256(encoded)
    }

    /// Sign a TransferWithAuthorization for the challenge's USDC domain.
    /// Returns the 65-byte r || s || v signature, 0x-prefixed hex.
    static func signAuthorization(
        from: String, to: String, value: UInt64,
        validAfter: UInt64, validBefore: UInt64, nonce: Data,
        domainName: String, domainVersion: String, asset: String,
        privateKey: Data
    ) throws -> String {
        let separator = domainSeparatorWithContract(
            name: domainName, version: domainVersion,
            chainId: SnapWallet.chainId, verifyingContract: asset
        )
        let structHash = transferWithAuthorizationStructHash(
            from: from, to: to, value: value,
            validAfter: validAfter, validBefore: validBefore, nonce: nonce
        )
        let digest = Ethereum.eip712Hash(domainSeparator: separator, structHash: structHash)
        let sig = try CustodyKeys.signDigest(digest, privateKey: privateKey)
        return "0x" + sig.hexString
    }

    // MARK: Challenge

    /// A decoded x402 v2 `payment-required` challenge. `resource` and
    /// `accepted` are kept as the raw JSON objects from the challenge so
    /// they are echoed back verbatim in the payment payload.
    struct Challenge {
        var resource: [String: Any]
        var accepted: [String: Any]
        var amount: UInt64
        var asset: String
        var payTo: String
        var domainName: String
        var domainVersion: String
        var maxTimeoutSeconds: Int
    }

    static func decodeChallenge(header: String) throws -> Challenge {
        guard let data = Data(base64Encoded: header),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let resource = obj["resource"] as? [String: Any],
              let accepts = obj["accepts"] as? [[String: Any]],
              let accepted = accepts.first,
              let amountStr = accepted["amount"] as? String,
              let amount = UInt64(amountStr),
              let asset = accepted["asset"] as? String,
              let payTo = accepted["payTo"] as? String
        else { throw PublishError.paymentFailed("The storage payment challenge was unreadable.") }
        let extra = accepted["extra"] as? [String: Any] ?? [:]
        let domainName = extra["name"] as? String ?? "USD Coin"
        let domainVersion = extra["version"] as? String ?? "2"
        let maxTimeout = accepted["maxTimeoutSeconds"] as? Int ?? 300
        return Challenge(
            resource: resource, accepted: accepted, amount: amount,
            asset: asset, payTo: payTo,
            domainName: domainName, domainVersion: domainVersion,
            maxTimeoutSeconds: maxTimeout
        )
    }

    // MARK: Payment payload (x402 v2)

    /// Build the base64 `PAYMENT-SIGNATURE` header value. The v2 payload
    /// has four fields (x402Version, resource, accepted, payload) plus
    /// extensions; sending {x402Version, scheme, network, payload} gets
    /// a flat 402 back. `resource` and `accepted` are echoed verbatim
    /// from the challenge.
    static func paymentSignatureHeader(
        challenge: Challenge, signature: String,
        from: String, validAfter: UInt64, validBefore: UInt64, nonce: Data,
        paymentId: String
    ) throws -> String {
        let authorization: [String: Any] = [
            "from": from,
            "to": challenge.payTo,
            "value": String(challenge.amount),
            "validAfter": String(validAfter),
            "validBefore": String(validBefore),
            "nonce": "0x" + nonce.hexString,
        ]
        let payload: [String: Any] = [
            "x402Version": 2,
            "resource": challenge.resource,
            "accepted": challenge.accepted,
            "payload": [
                "signature": signature,
                "authorization": authorization,
            ],
            "extensions": [
                "payment-identifier": ["id": paymentId],
            ],
        ]
        let data = try JSONSerialization.data(withJSONObject: payload)
        return data.base64EncodedString()
    }

    /// A payment-identifier id: 16-128 chars, [a-zA-Z0-9_-].
    static func makePaymentId() -> String {
        var bytes = [UInt8](repeating: 0, count: 16)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        let b64 = Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        return "fw-snap-\(b64)"
    }

    static func makeNonce() -> Data {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return Data(bytes)
    }

    // MARK: Upload

    /// Multipart body for one file. The field name is `file`.
    static func multipartBody(data: Data, filename: String, boundary: String) -> Data {
        var body = Data()
        body.append(Data("--\(boundary)\r\n".utf8))
        body.append(Data("Content-Disposition: form-data; name=\"file\"; filename=\"\(filename)\"\r\n".utf8))
        body.append(Data("Content-Type: application/json\r\n\r\n".utf8))
        body.append(data)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        return body
    }

    /// POST the file. Returns the HTTP status, the `payment-required`
    /// header (if any), and the response body.
    static func postFile(
        data: Data, filename: String, paymentSignature: String? = nil
    ) async throws -> (status: Int, paymentRequired: String?, body: Data) {
        let boundary = "fw-snap-\(UUID().uuidString)"
        var req = URLRequest(url: filesEndpoint)
        req.httpMethod = "POST"
        req.setValue("FinalWhistle/1.0", forHTTPHeaderField: "User-Agent")
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        if let sig = paymentSignature {
            req.setValue(sig, forHTTPHeaderField: "PAYMENT-SIGNATURE")
        }
        req.timeoutInterval = 30
        let body = multipartBody(data: data, filename: filename, boundary: boundary)
        let (respData, resp) = try await URLSession.shared.upload(for: req, from: body)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        let paymentRequired = (resp as? HTTPURLResponse)?.value(forHTTPHeaderField: "payment-required")
        return (status, paymentRequired, respData)
    }

    /// Find a public URL in a JSON response body. The create response
    /// carries the public link under `url` (or a nested key); if it
    /// instead carries an `upload` object, that is followed by the caller.
    static func publicURL(from body: Data) -> URL? {
        guard let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else { return nil }
        for key in ["url", "public_url", "publicUrl", "download_url", "downloadUrl"] {
            if let s = obj[key] as? String, let u = URL(string: s) { return u }
        }
        // Nested file object: {file: {url: ...}} / {data: {url: ...}}.
        for key in ["file", "data", "result"] {
            if let nested = obj[key] as? [String: Any] {
                for k in ["url", "public_url", "publicUrl"] {
                    if let s = nested[k] as? String, let u = URL(string: s) { return u }
                }
            }
        }
        return nil
    }

    /// The upload object from a create response, if the file bytes must
    /// be PUT separately (method "provider_proxy"). Returns the upload
    /// URL and the access token to authorise the PUT with.
    static func uploadTarget(from body: Data) -> (url: URL, accessToken: String?)? {
        guard let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let upload = obj["upload"] as? [String: Any],
              let urlStr = (upload["url"] as? String) ?? (upload["upload_url"] as? String),
              let url = URL(string: urlStr)
        else { return nil }
        let token = (obj["access_token"] as? String)
            ?? (upload["access_token"] as? String)
            ?? (obj["token"] as? String)
        return (url, token)
    }

    /// PUT the file bytes to an upload URL (the provider_proxy step).
    /// Returns the response body; the public URL is parsed from it (or
    /// from the create response) by the caller.
    static func putBytes(_ data: Data, to url: URL, accessToken: String?) async throws -> Data {
        var req = URLRequest(url: url)
        req.httpMethod = "PUT"
        req.setValue("FinalWhistle/1.0", forHTTPHeaderField: "User-Agent")
        req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        if let token = accessToken, !token.isEmpty {
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        req.timeoutInterval = 30
        let (respData, _) = try await URLSession.shared.upload(for: req, from: data)
        return respData
    }

    /// Publish one snap JSON to Castrater Storage and return its public
    /// URL. Costs $0.03 USDC on Base from the app's snap wallet. Throws
    /// `PublishError.walletEmpty` (naming the address to fund) when the
    /// wallet cannot pay.
    static func uploadSnapJSON(data: Data, filename: String) async throws -> URL {
        // 1. First POST: expect 402 with the payment challenge.
        let first = try await postFile(data: data, filename: filename)
        if (200..<300).contains(first.status) {
            // Already paid / no payment needed: take the URL straight away.
            if let url = publicURL(from: first.body) { return url }
            if let target = uploadTarget(from: first.body) {
                let putBody = try await putBytes(data, to: target.url, accessToken: target.accessToken)
                if let url = publicURL(from: putBody) { return url }
                if let url = publicURL(from: first.body) { return url }
            }
            throw PublishError.noPublicURL
        }
        guard first.status == 402, let challengeHeader = first.paymentRequired else {
            let msg = (try? JSONSerialization.jsonObject(with: first.body) as? [String: Any])
                .flatMap { $0["error"] as? String } ?? "The snap upload was rejected (HTTP \(first.status))."
            throw PublishError.uploadFailed(msg)
        }
        // 2. Sign the EIP-3009 authorization for the challenge.
        let challenge = try decodeChallenge(header: challengeHeader)
        let key: Data
        let from: String
        do {
            key = try SnapWallet.privateKey()
            from = try CustodyKeys.address(privateKey: key)
        } catch {
            throw PublishError.paymentFailed("The snap wallet could not be read.")
        }
        let now = UInt64(Date().timeIntervalSince1970)
        let validAfter = now > 60 ? now - 60 : 0
        let validBefore = now + UInt64(min(challenge.maxTimeoutSeconds - 20, 280))
        let nonce = makeNonce()
        let signature: String
        do {
            signature = try signAuthorization(
                from: from, to: challenge.payTo, value: challenge.amount,
                validAfter: validAfter, validBefore: validBefore, nonce: nonce,
                domainName: challenge.domainName, domainVersion: challenge.domainVersion,
                asset: challenge.asset, privateKey: key
            )
        } catch {
            throw PublishError.paymentFailed("The snap payment could not be signed.")
        }
        // 3. Retry the POST with the payment header.
        let paymentId = makePaymentId()
        let header = try paymentSignatureHeader(
            challenge: challenge, signature: signature, from: from,
            validAfter: validAfter, validBefore: validBefore, nonce: nonce,
            paymentId: paymentId
        )
        let second: (status: Int, paymentRequired: String?, body: Data)
        do {
            second = try await postFile(data: data, filename: filename, paymentSignature: header)
        } catch {
            throw PublishError.uploadFailed("The snap upload failed after payment: \(error.localizedDescription)")
        }
        guard (200..<300).contains(second.status) else {
            if second.status == 402 {
                // Payment rejected (empty wallet is the common cause).
                let address = (try? SnapWallet.address()) ?? from
                throw PublishError.walletEmpty(address: address)
            }
            let msg = (try? JSONSerialization.jsonObject(with: second.body) as? [String: Any])
                .flatMap { $0["error"] as? String } ?? "The snap upload was rejected (HTTP \(second.status))."
            throw PublishError.uploadFailed(msg)
        }
        // 4. Public URL: direct, or via the provider_proxy PUT step.
        if let url = publicURL(from: second.body) { return url }
        if let target = uploadTarget(from: second.body) {
            let putBody = try await putBytes(data, to: target.url, accessToken: target.accessToken)
            if let url = publicURL(from: putBody) { return url }
            if let url = publicURL(from: second.body) { return url }
        }
        throw PublishError.noPublicURL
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
