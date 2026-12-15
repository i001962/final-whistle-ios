import SwiftUI

// MARK: - IsoGlass Square
//
// The Score Square game rendered as an isometric glass board: 25
// extruded glass tiles on a pitch-green stage, a frosted HUD panel,
// claimed squares lifted with the claimer's pfp standing on the tile,
// winning squares glowing. Same rules, same local state store, same
// match payload as Score Square, but a separate snap type
// (`isoglass-square`), a separate fallback URL, and state keyed by
// this snap's own URL, so existing Score Square casts, boards, and
// rendering are untouched.
//
// Rendering is host-side presentation only. The board is drawn with
// SwiftUI Canvas (GPU-accelerated) plus Liquid Glass for the HUD; no
// scene code travels in the snap. The snap JSON carries only the
// match, exactly like Score Square. A future RealityKit/Metal
// backend can replace `board` without changing the snap format.

/// Isometric board geometry, shared by the Canvas drawing, the pfp
/// overlay, and tap hit-testing so all three agree on where a tile is.
private struct IsoGlassGeometry {
    let width: CGFloat
    /// Tile top-face width. Height is half of this (2:1 iso).
    var tileW: CGFloat { min(64, max(40, (width - 16) / 5)) }
    var tileH: CGFloat { tileW / 2 }
    /// Extrusion depth of a glass tile.
    let depth: CGFloat = 12
    /// Centre of the topmost tile (home 0, away 0).
    var origin: CGPoint { CGPoint(x: width / 2, y: 36) }
    var boardHeight: CGFloat { origin.y + 2 * tileW + depth + 22 }

    func center(home: Int, away: Int, lift: CGFloat = 0) -> CGPoint {
        CGPoint(
            x: origin.x + CGFloat(away - home) * tileW / 2,
            y: origin.y + CGFloat(home + away) * tileH / 2 - lift
        )
    }

    /// Inverse of `center`: which tile a tap lands on, if any.
    func cell(at point: CGPoint) -> (home: Int, away: Int)? {
        let dx = point.x - origin.x
        let dy = point.y - origin.y
        let away = Int((dx / tileW + 2 * dy / tileW).rounded())
        let home = Int((2 * dy / tileW - dx / tileW).rounded())
        guard (0..<5).contains(home), (0..<5).contains(away) else { return nil }
        // Reject taps that round to a tile but land outside its diamond.
        let c = center(home: home, away: away)
        let nx = abs(point.x - c.x) / (tileW / 2)
        let ny = abs(point.y - c.y) / (tileH / 2)
        guard nx + ny <= 1.15 else { return nil }
        return (home, away)
    }

    func topPath(center c: CGPoint) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: c.x, y: c.y - tileH / 2))
        p.addLine(to: CGPoint(x: c.x + tileW / 2, y: c.y))
        p.addLine(to: CGPoint(x: c.x, y: c.y + tileH / 2))
        p.addLine(to: CGPoint(x: c.x - tileW / 2, y: c.y))
        p.closeSubpath()
        return p
    }

    func leftPath(center c: CGPoint) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: c.x - tileW / 2, y: c.y))
        p.addLine(to: CGPoint(x: c.x, y: c.y + tileH / 2))
        p.addLine(to: CGPoint(x: c.x, y: c.y + tileH / 2 + depth))
        p.addLine(to: CGPoint(x: c.x - tileW / 2, y: c.y + depth))
        p.closeSubpath()
        return p
    }

    func rightPath(center c: CGPoint) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: c.x + tileW / 2, y: c.y))
        p.addLine(to: CGPoint(x: c.x, y: c.y + tileH / 2))
        p.addLine(to: CGPoint(x: c.x, y: c.y + tileH / 2 + depth))
        p.addLine(to: CGPoint(x: c.x + tileW / 2, y: c.y + depth))
        p.closeSubpath()
        return p
    }
}

struct IsoGlassSquareView: View {
    let snapID: String
    let match: ScoreSquareMatch
    var parentCast: Cast? = nil

    @EnvironmentObject private var identity: IdentityStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var store = ScoreSquareStore.shared

    @State private var showHowToPlay = false
    @State private var scoreCell: (home: Int, away: Int)? = nil
    @State private var finalizing = false
    @State private var finalizeError: String? = nil
    /// The square just claimed, for the pop animation.
    @State private var lastClaimedKey: String? = nil
    @State private var lastClaimedAt: Date? = nil

    private var game: ScoreSquareStore.Game { store.game(for: snapID) }
    private var myFID: UInt64? { identity.record?.fid.value }
    private var canSetScore: Bool {
        guard let creator = match.creatorFID else { return true }
        return myFID == creator
    }
    private var myCells: Set<String> {
        guard let fid = myFID else { return [] }
        return Set(game.assignment.filter { $0.value == fid }.map { $0.key })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            hud
            board
            statusLine
            if canSetScore, game.halfTime != nil, game.fullTime != nil, !game.finalized {
                Button {
                    Task { await finalizeGame() }
                } label: {
                    if finalizing {
                        ProgressView().frame(maxWidth: .infinity)
                    } else {
                        Text("Finalize")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(Color(hex: "#050712"))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(Color(hex: "#a2e634"), in: RoundedRectangle(cornerRadius: 10))
                    }
                }
                .buttonStyle(.plain)
                .disabled(finalizing)
            }
            if let finalizeError {
                Text(finalizeError)
                    .font(.system(size: 13))
                    .foregroundStyle(Color(hex: "#fea282"))
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 12)
        .sheet(isPresented: $showHowToPlay) {
            ScoreSquareHowToPlayView(
                match: match,
                game: game,
                isCreator: canSetScore,
                onClose: { showHowToPlay = false }
            )
        }
        .confirmationDialog(
            "Set the score",
            isPresented: Binding(
                get: { scoreCell != nil },
                set: { if !$0 { scoreCell = nil } }
            ),
            presenting: scoreCell
        ) { cell in
            Button("Halftime \(cell.home)-\(cell.away)") {
                store.setHalfTime(snapID: snapID, home: cell.home, away: cell.away)
                scoreCell = nil
            }
            Button("Fulltime \(cell.home)-\(cell.away)") {
                store.setFullTime(snapID: snapID, home: cell.home, away: cell.away)
                scoreCell = nil
            }
            Button("Cancel", role: .cancel) { scoreCell = nil }
        } message: { cell in
            Text("Tap a square to set the score. This square is \(cell.home)-\(cell.away).")
        }
    }

    // MARK: HUD

    /// Frosted glass panel floating over the stage: crests, match,
    /// claim count. Host chrome, never part of the snap payload.
    private var hud: some View {
        HStack(spacing: 8) {
            CachedImage(url: match.home.crestURL)
                .frame(width: 26, height: 26)
                .clipShape(Circle())
            Text(match.home.code)
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(Color.fwText)
            Text(game.halfTime.map { "\($0.home)–\($0.away)" } ?? "vs")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.fwMuted)
            Text(match.away.code)
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(Color.fwText)
            CachedImage(url: match.away.crestURL)
                .frame(width: 26, height: 26)
                .clipShape(Circle())
            Spacer()
            Text("\(game.claims.count)/25")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(Color.fwLime)
            Button {
                showHowToPlay = true
            } label: {
                Image(systemName: "info.circle")
                    .font(.system(size: 17))
                    .foregroundStyle(Color.fwMuted)
            }
            .accessibilityLabel("How to play")
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .glassEffect(.regular, in: .rect(cornerRadius: 18, style: .continuous))
    }

    // MARK: Board

    private var board: some View {
        GeometryReader { proxy in
            let geo = IsoGlassGeometry(width: proxy.size.width)
            TimelineView(.animation(minimumInterval: reduceMotion ? nil : 1.0 / 30.0, paused: reduceMotion)) { timeline in
                let phase = reduceMotion ? 0 : timeline.date.timeIntervalSinceReferenceDate
                ZStack {
                    Canvas { context, size in
                        drawStage(context: context, size: size, geo: geo, phase: phase)
                    }
                    pfpOverlay(geo: geo, phase: phase)
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onEnded { value in
                            if let cell = geo.cell(at: value.location) {
                                tap(home: cell.home, away: cell.away)
                            }
                        }
                )
            }
            .frame(height: geo.boardHeight)
        }
        .frame(height: 208)
        .background(
            LinearGradient(
                colors: [Color(hex: "#0b2e1f"), Color(hex: "#071a24"), Color(hex: "#050712")],
                startPoint: .top,
                endPoint: .bottom
            ),
            in: RoundedRectangle(cornerRadius: 18)
        )
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(Color.white.opacity(0.14), lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 18))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("IsoGlass Square board, \(game.claims.count) of 25 squares claimed")
    }

    /// Claimer pfps standing on their tiles. SwiftUI views over the
    /// Canvas so image loading and caching stay with CachedImage.
    private func pfpOverlay(geo: IsoGlassGeometry, phase: TimeInterval) -> some View {
        ZStack {
            ForEach(ScoreSquareStore.cellKeys, id: \.self) { key in
                if let fid = game.assignment[key] {
                    let parts = key.split(separator: "-").compactMap { Int($0) }
                    if parts.count == 2 {
                        let lift = liftAmount(key: key, phase: phase)
                        let c = geo.center(home: parts[0], away: parts[1], lift: lift)
                        IsoGlassPfp(fid: fid)
                            .frame(width: 27, height: 27)
                            .clipShape(Circle())
                            .overlay(Circle().stroke(myCells.contains(key) ? Color.fwAccent : Color.white.opacity(0.65), lineWidth: myCells.contains(key) ? 2 : 1))
                            .shadow(color: .black.opacity(0.45), radius: 3, y: 2)
                            .position(x: c.x, y: c.y - 7)
                    }
                }
            }
        }
        .allowsHitTesting(false)
    }

    /// Claimed tiles sit raised; a just-claimed tile pops; winning
    /// tiles breathe. All presentation, none of it in state.
    private func liftAmount(key: String, phase: TimeInterval) -> CGFloat {
        var lift: CGFloat = game.assignment[key] != nil ? 5 : 0
        if key == lastClaimedKey, let at = lastClaimedAt {
            let t = Date().timeIntervalSince(at)
            if t < 0.45 {
                lift += CGFloat(sin(t / 0.45 * .pi)) * 12
            }
        }
        if isWinningCell(key: key), !reduceMotion {
            lift += CGFloat((sin(phase * 3.2) + 1) / 2) * 5
        }
        return lift
    }

    private func drawStage(context: GraphicsContext, size: CGSize, geo: IsoGlassGeometry, phase: TimeInterval) {
        // Pitch glow under the board.
        let glowRect = CGRect(x: size.width * 0.08, y: geo.origin.y + 18, width: size.width * 0.84, height: geo.boardHeight - geo.origin.y)
        context.fill(
            Path(ellipseIn: glowRect),
            with: .radialGradient(
                Gradient(colors: [Color(hex: "#1d7a4a").opacity(0.55), Color.clear]),
                center: CGPoint(x: glowRect.midX, y: glowRect.midY),
                startRadius: 0,
                endRadius: glowRect.width / 2
            )
        )

        // Painter's order: back rows first so front tiles overlap.
        let cells = (0..<5).flatMap { h in (0..<5).map { a in (h, a) } }
            .sorted { ($0.0 + $0.1) < ($1.0 + $1.1) }
        for (h, a) in cells {
            drawTile(context: context, geo: geo, home: h, away: a, phase: phase)
        }

        // Axis crests' labels: scores appear only after the shuffle,
        // same rule as Score Square.
        if game.shuffled {
            for i in 0..<5 {
                let awayC = geo.center(home: -1, away: i)
                context.draw(
                    Text(ScoreSquareStore.labels[i])
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(Color.white.opacity(0.75)),
                    at: CGPoint(x: awayC.x, y: awayC.y - 4)
                )
                let homeC = geo.center(home: i, away: -1)
                context.draw(
                    Text(ScoreSquareStore.labels[i])
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(Color.white.opacity(0.75)),
                    at: CGPoint(x: homeC.x, y: homeC.y - 4)
                )
            }
        }

        if game.finalized {
            drawConfetti(context: context, size: size, phase: phase)
        }
    }

    private func drawTile(context: GraphicsContext, geo: IsoGlassGeometry, home h: Int, away a: Int, phase: TimeInterval) {
        let key = "\(h)-\(a)"
        let claimed = game.assignment[key] != nil
        let mine = myCells.contains(key)
        let winner = isWinningCell(key: key)
        let lift = liftAmount(key: key, phase: phase)
        let c = geo.center(home: h, away: a, lift: lift)

        // Soft shadow where the tile would sit unlifted.
        let shadowC = geo.center(home: h, away: a)
        context.fill(
            geo.topPath(center: CGPoint(x: shadowC.x, y: shadowC.y + geo.depth + 3)),
            with: .color(Color.black.opacity(0.35))
        )

        let tint: Color = winner
            ? Color(hex: "#a2e634")
            : mine
                ? Color(hex: "#bd195d")
                : claimed
                    ? Color(hex: "#5b6cff")
                    : Color(hex: "#2ee6a8")
        let topAlpha = winner ? 0.72 : claimed ? 0.52 : 0.30

        context.fill(geo.leftPath(center: c), with: .color(tint.opacity(0.30)))
        context.fill(geo.rightPath(center: c), with: .color(tint.opacity(0.18)))
        context.fill(
            geo.topPath(center: c),
            with: .linearGradient(
                Gradient(colors: [Color.white.opacity(topAlpha + 0.22), tint.opacity(topAlpha)]),
                startPoint: CGPoint(x: c.x - geo.tileW / 2, y: c.y - geo.tileH / 2),
                endPoint: CGPoint(x: c.x + geo.tileW / 2, y: c.y + geo.tileH / 2)
            )
        )
        context.stroke(
            geo.topPath(center: c),
            with: .color(winner ? Color(hex: "#d8ff8a") : Color.white.opacity(claimed ? 0.75 : 0.45)),
            lineWidth: winner ? 2 : 1
        )

        // HT / FT badge on the tile's front edge.
        let ht = game.halfTime.map { ScoreSquareStore.cellKey(home: $0.home, away: $0.away) == key } ?? false
        let ft = game.fullTime.map { ScoreSquareStore.cellKey(home: $0.home, away: $0.away) == key } ?? false
        if ht || ft {
            context.draw(
                Text(ht && ft ? "HT FT" : (ht ? "HT" : "FT"))
                    .font(.system(size: 8, weight: .heavy))
                    .foregroundColor(Color(hex: "#050712")),
                at: CGPoint(x: c.x, y: c.y + geo.tileH / 2 + 1)
            )
        }
    }

    private func drawConfetti(context: GraphicsContext, size: CGSize, phase: TimeInterval) {
        let colors = [Color(hex: "#a2e634"), Color(hex: "#fea282"), Color(hex: "#bd195d"), Color.white]
        for i in 0..<36 {
            let seed = Double(i * 37 % 101) / 101.0
            let x = seed * size.width
            let speed = 26.0 + Double(i % 5) * 9.0
            let y = reduceMotion
                ? seed * size.height * 0.6
                : (seed * size.height + phase * speed).truncatingRemainder(dividingBy: size.height)
            let r: CGFloat = i % 3 == 0 ? 3.2 : 2.2
            context.fill(
                Path(ellipseIn: CGRect(x: x, y: y, width: r * 2, height: r * 2)),
                with: .color(colors[i % colors.count].opacity(0.9))
            )
        }
    }

    // MARK: Play

    private func tap(home: Int, away: Int) {
        let key = "\(home)-\(away)"
        if game.shuffled {
            if canSetScore, !game.finalized {
                scoreCell = (home, away)
            }
        } else if let myFID, game.assignment[key] == nil {
            store.claim(snapID: snapID, cell: key, fid: myFID)
            lastClaimedKey = key
            lastClaimedAt = Date()
        }
    }

    private func isWinningCell(key: String) -> Bool {
        if let ht = game.halfTime, ScoreSquareStore.cellKey(home: ht.home, away: ht.away) == key { return true }
        if let ft = game.fullTime, ScoreSquareStore.cellKey(home: ft.home, away: ft.away) == key { return true }
        return false
    }

    private var statusLine: some View {
        Group {
            if game.shuffled {
                Text("Full! Squares shuffled.")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.fwLime)
                if game.finalized {
                    Text("Finalized. Winners posted below.")
                        .font(.system(size: 13))
                        .foregroundStyle(Color.fwMuted)
                } else if canSetScore {
                    Text(game.halfTime == nil
                        ? "Tap a tile to set the halftime score."
                        : game.fullTime == nil
                            ? "Halftime set. Tap a tile to set the fulltime score."
                            : "Both scores set. Hit Finalize to post the winners.")
                        .font(.system(size: 13))
                        .foregroundStyle(Color.fwMuted)
                }
            } else if myFID == nil {
                Text("Sign in to claim a square. \(game.claims.count)/25 claimed.")
                    .font(.system(size: 13))
                    .foregroundStyle(Color.fwMuted)
            } else if !myCells.isEmpty {
                Text("You're in with \(myCells.count) square\(myCells.count == 1 ? "" : "s"). \(game.claims.count)/25 claimed.")
                    .font(.system(size: 13))
                    .foregroundStyle(Color.fwMuted)
            } else {
                Text("Tap a glass tile to claim it. \(game.claims.count)/25 claimed.")
                    .font(.system(size: 13))
                    .foregroundStyle(Color.fwMuted)
            }
            if let ht = game.halfTime, store.winnerFID(for: game, score: ht) != nil {
                Text("Halftime \(ht.home)-\(ht.away): square \(ScoreSquareStore.cellKey(home: ht.home, away: ht.away)) wins.")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.fwText)
            }
            if let ft = game.fullTime, store.winnerFID(for: game, score: ft) != nil {
                Text("Fulltime \(ft.home)-\(ft.away): square \(ScoreSquareStore.cellKey(home: ft.home, away: ft.away)) wins.")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.fwText)
            }
        }
    }

    /// Finalize: same contract as Score Square (lock scores, post the
    /// winners reply), worded for this snap so the two never blur.
    private func finalizeGame() async {
        guard let ht = game.halfTime, let ft = game.fullTime else { return }
        guard !game.finalized else { return }
        finalizing = true
        finalizeError = nil
        defer { finalizing = false }
        let htFID = store.winnerFID(for: game, score: ht)
        let ftFID = store.winnerFID(for: game, score: ft)
        if let parentCast {
            let htTag = await tag(for: htFID)
            let ftTag = await tag(for: ftFID)
            let text: String
            if let htFID, let ftFID, htFID == ftFID {
                text = "IsoGlass Square final: \(match.home.code) \(ft.home)-\(ft.away) \(match.away.code). \(htTag) takes the pot, both halves. Just brags."
            } else {
                text = "IsoGlass Square final: \(match.home.code) \(ft.home)-\(ft.away) \(match.away.code). Halftime \(ht.home)-\(ht.away) winner \(htTag) takes 40% of the pot. Fulltime winner \(ftTag) takes 60%. Just brags."
            }
            do {
                _ = try await identity.reply(to: parentCast, text: text)
            } catch {
                finalizeError = "Could not post the winners reply. Try again."
                return
            }
        }
        store.finalize(snapID: snapID)
    }

    private func tag(for fid: UInt64?) async -> String {
        guard let fid else { return "no one" }
        if let user = try? await FeedService.user(fid: FID(fid)) {
            if let name = user.username, !name.isEmpty {
                if name.hasPrefix("fid:") {
                    return "@\(name.dropFirst(4))"
                }
                return "@\(name)"
            }
        }
        return "@\(fid)"
    }
}

/// A claimer's pfp standing on their tile.
private struct IsoGlassPfp: View {
    let fid: UInt64
    @State private var user: UserResponse.User?

    var body: some View {
        Group {
            if let url = user?.pfpURL {
                CachedImage(url: url)
            } else {
                Color.fwPanelSoft
            }
        }
        .task(id: fid) {
            if let u = try? await FeedService.user(fid: FID(fid)) { user = u }
        }
    }
}
