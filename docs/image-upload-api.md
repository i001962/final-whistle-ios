# Final Whistle image upload API

Contract between the Final Whistle iOS app and the Castrater
Storage image endpoint. The other side of this contract is built
in `i001962/quilibrium-storage-provider`
(storage.castrater.xyz). This file is the app side's statement of
what it sends and expects; if the server changes shape, this file
and `ImageUploadService` change together.

## Goal

A Final Whistle user attaches a photo to a post or a room
message. The app uploads the photo once per FID and content hash,
the server stores it in QStorage and returns a public URL, and the
app sends that URL as an image embed on the cast.
**No money changes hands**: this is not the $0.03 x402 rental
flow. The operator (who runs the storage site) covers the storage.

## Endpoint

```
POST https://storage.castrater.xyz/v1/files/images
Authorization: <redacted>
Content-Type: multipart/form-data; boundary=...
```

The API key identifies the Final Whistle app. It is not the
authorization for a given FID — the FID's signer signature is.
The key ships in the app build (see `Secrets.swift`); it must not
be committed to the repo. It is the same key as the pfp endpoint
(`Secrets.pfpAPIKey`).

## Request (multipart)

| Field | Value |
| --- | --- |
| `fid` | Decimal FID, e.g. `4294967327` |
| `signer_public_key` | Lowercase hex of the 32-byte Ed25519 signer public key |
| `sha256` | Lowercase hex SHA-256 of the exact JPEG bytes |
| `signature` | Lowercase hex Ed25519 signature over the UTF-8 bytes of `final-whistle-image:{fid}:{sha256}` |
| `file` | The JPEG bytes, filename `image.jpg`, content-type `image/jpeg` |

The app resizes the photo so its long edge is at most 2048px and
encodes it as JPEG before uploading, so bodies stay small. Accept
`image/jpeg` at minimum; `image/png` and `image/webp` are a bonus.
Reject anything over 5 MB.

## Response

```
201 {"fid": 4294967327, "url": "https://storage.castrater.xyz/..."}
```

`url` is the public URL the app sends as the cast's image embed.
It is **stable per FID and content hash**: uploading the same
bytes again for the same FID returns the same URL (store keyed by
FID and SHA-256), so a re-upload needs no new cast to take effect.

## Server rules

1. Verify the API key belongs to an agent listed in
   `TRUSTED_UPLOAD_AGENT_IDS` on the provider, and that the key
   has the `storage:upload` scope.
2. Verify `signer_public_key` is an active signer for `fid` on
   Hypersnap (same check as `GetSignersByFid` — the key must be
   registered for that FID, or the request is rejected). The check
   must use `GET /v1/signersByFid`, which covers both on-chain
   and gasless signers; `/v2/farcaster/signer` covers on-chain
   events only and returns empty for native FIDs.
3. Verify `signature` over `final-whistle-image:{fid}:{sha256}`
   with that public key, and verify `sha256` matches the uploaded
   bytes.
4. One object per FID and hash. A re-upload of the same bytes
   returns the existing URL.
5. Serve the object as a plain public image URL (correct
   `Content-Type`, no auth required to fetch it) — every Farcaster
   client fetches it directly.

## App flow

1. Pick a photo → resize to 2048px JPEG
   (`ImageUploadService.preparedJPEG`).
2. SHA-256 the JPEG, sign
   `final-whistle-image:{fid}:{sha256}` with the FID's Ed25519
   signer key (`IdentityStore.uploadImage`).
3. POST the multipart body with the app's API key
   (`ImageUploadService.uploadImage`).
4. Send the returned URL as an image embed on the cast
   (`ComposeView` / `RoomView`), counting against the 2-embed
   budget like any other link embed.

## Errors

- `401` — bad or missing API key.
- `403` — signature invalid, signer not registered for the FID,
  `sha256` does not match the bytes, or the agent is not in
  `TRUSTED_UPLOAD_AGENT_IDS`.
- `413` — file too large.
- `415` — file content does not match JPEG, PNG, or WebP.
- `507` — the trusted upload space quota is exceeded.
- Anything else non-2xx — the app shows the server's message if
  any, else "The photo upload did not return a link."

## Verification

Verified live 2026-11-30 with Peel's FID 4294967310: a 179-byte
test PNG uploaded with a valid signer signature returned 201 and
a public URL, and re-fetching that URL returned the exact same
bytes (SHA-256 match). The session check `GET /v1/session`
returns 200 for the Final Whistle space key with the
`storage:upload` scope.
