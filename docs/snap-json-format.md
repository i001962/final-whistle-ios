# Snap JSON v1

A snap is a JSON file at a public URL. Any client can fetch it and render
the snap if it knows the `type`. A client that does not know a `type`
ignores the file and shows a link preview instead.

This is a client-agnostic format. It is not tied to Final Whistle, to
Hypersnap, or to any one app. A snap is just a JSON file; the format is
the contract.

## Envelope

Every snap JSON has these fields:

| Field | Type | Required | Meaning |
| --- | --- | --- | --- |
| `version` | number | yes | Format version. Currently `1`. |
| `type` | string | yes | The snap kind, e.g. `score-square`. |
| `title` | string | yes | Human-readable name, shown by the client. |
| `match` | object | only for `score-square` / `isoglass-square` | The match. |
| `source` | string | only for scripted snaps | The snap's SnapScript source. |

A client reads `version` and `type` first. If `version` is newer than
what it supports, or `type` is unknown, it does not render the snap.

## `score-square`

A 5x5 grid. Home score down one side, away across the other. Players
claim squares; when the board fills the squares shuffle. Halftime or
fulltime score on your square wins.

```json
{
  "version": 1,
  "type": "score-square",
  "title": "Score Square",
  "match": {
    "home": "ATM",
    "away": "BAR",
    "creator": 4294967327
  }
}
```

| Field | Type | Meaning |
| --- | --- | --- |
| `match.home` | string | Home team code (3-4 letters, e.g. `ATM`). |
| `match.away` | string | Away team code. |
| `match.creator` | number, optional | FID of the snap creator. Only the creator sets the scores. Omit if unknown. |

Team codes are the club codes from the Final Whistle club registry
(3-4 letter abbreviations, e.g. `LIV`, `ARS`, `ATM`, `BAR`). A client
that does not know a code shows the code itself.

State (claims, shuffle, scores, winners) is per-client for now. A
shared-state version will use the snap's URL as the state key.

## `isoglass-square`

The Score Square game rendered as an isometric glass board. Same
`match` payload as `score-square`; only the `type` and `title`
differ. Presentation is the client's job: the JSON carries no scene,
assets, or animation. A client that knows `score-square` but not
`isoglass-square` shows a link preview, and existing Score Square
snaps are unaffected.

```json
{
  "version": 1,
  "type": "isoglass-square",
  "title": "IsoGlass Square",
  "match": {
    "home": "ATM",
    "away": "BAR",
    "creator": 4294967327
  }
}
```

## Compatibility

Version 0 (the original Final Whistle format) used `id` instead of
`type` and had no `version`. Clients should accept both: if `type` is
absent, read `id` as the type, and treat a missing `version` as `1`.

## Hosting

A snap JSON can live anywhere public. Final Whistle hosts them on
Castrater Storage (a public file URL). The file is content-addressed:
re-publishing the same JSON returns the same URL.

A snap URL serves JSON to every requester. A client that wants a rich
preview for non-snap clients should serve HTML with Open Graph and
Frame tags from its own snap URL, and the JSON from the same URL to
snap-aware clients. That split is the host's job, not the file's.
