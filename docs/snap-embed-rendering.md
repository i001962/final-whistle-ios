# Farcaster Snap embed rendering

Final Whistle renders Farcaster Snap embeds in cast cards. This is
separate from composing the app's own Score Square snap
(`ComposeView` + `ScoreSquareView`), which is unchanged.

## How a snap embed is found

Every link embed (and Castrater public file, where published Score
Square JSON lives) is fetched with content negotiation:

```
Accept: application/vnd.farcaster.snap+json
```

That header is the whole trick. The same URL serves an HTML page to a
browser and SnapResponse JSON to a snap client. Without it, a snap
embed is indistinguishable from any other link and falls back to a
link preview. That is what happened to the Snap Compute host's Score
Square casts (`snapcompute.castrater.xyz/snap/instance/...`): HTML to
the old fetcher, a `cell_grid` snap to a client that asks properly.

The first fetch is anonymous, so probing feed links never hands a
signed identity to arbitrary hosts. Only after the anonymous answer
proves the URL is a snap (supported version `1.0`/`2.0`/`2.1`, a `ui`
tree with root and elements) does a signed-in viewer re-fetch with a
JFS `X-Snap-Payload` header, so the snap can personalize. Results are
cached per URL and viewer FID.

## Rendering

The full `@farcaster/snap` catalog renders natively in
`SnapCardView` (`FinalWhistle/SnapCompute.swift`): stack, text,
badge, button, switch, toggle_group, input, slider, progress,
separator, icon, image, item, item_group, bar_chart, cell_grid
(select off/single/multiple), paginator, and static canvas ops
(rect/circle/line/text/polygon). Theme accent and palette/hex colors
resolve against the app's dark theme. `$state` and `$template`
references resolve against collected inputs and `ui.state`.

Not drawn: canvas sprite ops and continuous-session controls. A
compute snap shows its static `ui` frame; bytecode execution is
still not implemented.

## Actions

`on.press` actions run for real:

- `submit` — POSTs the collected inputs to the target as a JFS
  envelope signed by the active FID's Ed25519 signer
  (`IdentityStore.signSnapPayload`), with the cast surface and the
  target origin as audience. The response page replaces the card.
  Plain-HTTP targets are refused (localhost excepted).
- `compose_cast` — opens the composer prefilled with the action's
  text and first embed. The user reviews and posts themselves.
- `open_url` — opens the URL.
- `open_snap` — fetches and renders the target snap inline, with a
  back button.
- `paginator_next` / `paginator_prev` / `paginator_go_to` — local.

Wallet, token, profile, channel, cast, and mini-app actions have no
native route in this app yet; the card says so instead of failing
silently.
