import SwiftUI

// MARK: - Score Square
//
// A 5x5 grid: home score 0, 1, 2, 3, 4+ down one side, away score
// 0, 1, 2, 3, 4+ across the other. 25 squares, one per player.
// Tap a square to claim it. When the grid is full, the pfps shuffle
// to random squares and are revealed. Halftime and fulltime scores
// each have a winning square. No tokens, no money, just brags.
//
// v1: state is local to the device (like the Poll snap). Shared state
// lands with the FIP. Scores are entered manually. The match (home /
// away) is set by the composer when the snap is sent; it travels in
// the snap URL as ?home=ARS&away=CHE, and later in the Castrater
// match JSON the embed points at.

struct ScoreSquareMatch {
    let home: Club
    let away: Club
    /// The FID that posted the snap. Only the creator sees the score
    /// entry; everyone else just plays. Nil for snaps posted before
    /// the creator was recorded, in which case the entry shows to
    /// everyone (the old behaviour).
    let creatorFID: UInt64?

    var title: String { "\(home.code) vs \(away.code)" }

    static func from(url: URL) -> ScoreSquareMatch {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let homeCode = items.first { $0.name == "home" }?.value ?? "ARS"
        let awayCode = items.first { $0.name == "away" }?.value ?? "CHE"
        let home = ClubRegistry.club(forCode: homeCode) ?? ClubRegistry.all[0]
        let away = ClubRegistry.club(forCode: awayCode) ?? ClubRegistry.all[1]
        let creator = items.first { $0.name == "creator" }?.value.flatMap { UInt64($0) }
        return ScoreSquareMatch(home: home, away: away, creatorFID: creator)
    }
}

/// One Score Square game, keyed by snap id. Local only in v1.
@MainActor
final class ScoreSquareStore: ObservableObject {
    static let shared = ScoreSquareStore()

    struct Game {
        var claims: [String: UInt64] = [:]
        var assignment: [String: UInt64] = [:]
        var shuffled = false
        var halfTime: (home: Int, away: Int)? = nil
        var fullTime: (home: Int, away: Int)? = nil
    }

    @Published private(set) var games: [String: Game] = [:]

    static let labels = ["0", "1", "2", "3", "4+"]

    static var cellKeys: [String] {
        var keys: [String] = []
        for h in 0..<5 { for a in 0..<5 { keys.append("\(h)-\(a)") } }
        return keys
    }

    static func cellKey(home: Int, away: Int) -> String {
        "\(min(home, 4))-\(min(away, 4))"
    }

    func game(for snapID: String) -> Game {
        games[snapID] ?? Game()
    }

    /// Claim a square for a FID. A player can claim more than one
    /// square; that is how the board fills before kickoff. When the
    /// 25th square is claimed, the pfps shuffle to random squares.
    /// A player ends up with exactly as many squares as they claimed,
    /// just on random cells.
    func claim(snapID: String, cell: String, fid: UInt64) {
        var g = game(for: snapID)
        guard !g.shuffled else { return }
        guard g.claims[cell] == nil else { return }
        g.claims[cell] = fid
        if g.claims.count == 25 {
            let fids = g.claims.values.shuffled()
            var a: [String: UInt64] = [:]
            for (idx, key) in Self.cellKeys.enumerated() { a[key] = fids[idx] }
            g.assignment = a
            g.shuffled = true
        } else {
            g.assignment = g.claims
        }
        games[snapID] = g
    }

    func setHalfTime(snapID: String, home: Int, away: Int) {
        var g = game(for: snapID)
        g.halfTime = (home, away)
        games[snapID] = g
    }

    func setFullTime(snapID: String, home: Int, away: Int) {
        var g = game(for: snapID)
        g.fullTime = (home, away)
        games[snapID] = g
    }

    func winnerFID(for game: Game, score: (home: Int, away: Int)?) -> UInt64? {
        guard let score, game.shuffled else { return nil }
        return game.assignment[Self.cellKey(home: score.home, away: score.away)]
    }
}

/// The Score Square card: match header, 5x5 grid, status, score entry.
struct ScoreSquareView: View {
    let snapID: String
    let match: ScoreSquareMatch

    @EnvironmentObject private var identity: IdentityStore
    @ObservedObject private var store = ScoreSquareStore.shared

    /// The how-to-play sheet.
    @State private var showHowToPlay = false
    /// The cell the creator tapped to set a score. Set when the grid
    /// is full; the confirmation dialog offers halftime / fulltime.
    @State private var scoreCell: (home: Int, away: Int)? = nil

    private var game: ScoreSquareStore.Game { store.game(for: snapID) }
    private var myFID: UInt64? { identity.record?.fid.value }
    /// Only the snap creator sets the scores. If the snap predates
    /// the creator being recorded, the entry shows to everyone.
    private var canSetScore: Bool {
        guard let creator = match.creatorFID else { return true }
        return myFID == creator
    }
    private var myCells: Set<String> {
        guard let fid = myFID else { return [] }
        return Set(game.assignment.filter { $0.value == fid }.map { $0.key })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            matchHeader
            grid
            statusLine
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

    private var matchHeader: some View {
        HStack(spacing: 8) {
            CachedImage(url: match.home.crestURL)
                .frame(width: 28, height: 28)
                .clipShape(Circle())
            Text(match.home.name)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Color(hex: "#f4f6ff"))
            Text("vs")
                .font(.system(size: 13))
                .foregroundStyle(Color(hex: "#a6abd0"))
            CachedImage(url: match.away.crestURL)
                .frame(width: 28, height: 28)
                .clipShape(Circle())
            Text(match.away.name)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Color(hex: "#f4f6ff"))
            Spacer()
            Button {
                showHowToPlay = true
            } label: {
                Image(systemName: "info.circle")
                    .font(.system(size: 18))
                    .foregroundStyle(Color(hex: "#a6abd0"))
            }
            .accessibilityLabel("How to play")
            .buttonStyle(.plain)
        }
    }

    /// The grid. The score labels (0, 1, 2, 3, 4+) are hidden until
    /// the board fills and shuffles: before that, a tap is just an
    /// entry, and showing the scores would imply the pick chooses
    /// your score. After the shuffle the labels appear, so each
    /// player can see which score their square is.
    private var grid: some View {
        VStack(spacing: 4) {
            HStack(spacing: 4) {
                Text("")
                    .frame(width: 28)
                ForEach(ScoreSquareStore.labels, id: \.self) { label in
                    Text(game.shuffled ? label : "")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color(hex: "#a6abd0"))
                        .frame(width: 44)
                }
            }
            ForEach(0..<5, id: \.self) { h in
                HStack(spacing: 4) {
                    Text(game.shuffled ? ScoreSquareStore.labels[h] : "")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color(hex: "#a6abd0"))
                        .frame(width: 28)
                    ForEach(0..<5, id: \.self) { a in
                        cell(home: h, away: a)
                    }
                }
            }
        }
    }

    private func cell(home: Int, away: Int) -> some View {
        let key = "\(home)-\(away)"
        let fid = game.assignment[key]
        let isWinner = isWinningCell(key: key)
        let isMine = myCells.contains(key)
        let htBadge = game.halfTime.map { ScoreSquareStore.cellKey(home: $0.home, away: $0.away) == key } ?? false
        let ftBadge = game.fullTime.map { ScoreSquareStore.cellKey(home: $0.home, away: $0.away) == key } ?? false
        return Button {
            if game.shuffled {
                // Board full: the creator sets the score by tapping
                // the square that matches it.
                if canSetScore {
                    scoreCell = (home, away)
                }
            } else if let myFID {
                store.claim(snapID: snapID, cell: key, fid: myFID)
            }
        } label: {
            ZStack {
                RoundedRectangle(cornerRadius: 8)
                    .fill(isWinner ? Color(hex: "#a2e634").opacity(0.25) : Color(hex: "#262c52"))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(isWinner ? Color(hex: "#a2e634") : (isMine ? Color(hex: "#bd195d") : Color(hex: "#262c52")), lineWidth: isWinner || isMine ? 2 : 1)
                    )
                if let fid {
                    ScoreSquarePfp(fid: fid)
                        .frame(width: 36, height: 36)
                        .clipShape(Circle())
                }
                if htBadge || ftBadge {
                    Text(htBadge && ftBadge ? "HT FT" : (htBadge ? "HT" : "FT"))
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(Color(hex: "#a2e634"))
                        .padding(.horizontal, 3)
                        .padding(.vertical, 1)
                        .background(Color(hex: "#050712").opacity(0.8), in: RoundedRectangle(cornerRadius: 4))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                        .padding(.bottom, 2)
                }
            }
            .frame(width: 44, height: 44)
        }
        .buttonStyle(.plain)
        .disabled(game.shuffled ? !canSetScore : (fid != nil || myFID == nil))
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
                    .foregroundStyle(Color(hex: "#a2e634"))
                if canSetScore {
                    if game.halfTime == nil {
                        Text("Tap a square to set the halftime score.")
                            .font(.system(size: 13))
                            .foregroundStyle(Color(hex: "#a6abd0"))
                    } else if game.fullTime == nil {
                        Text("Halftime set. Tap a square to set the fulltime score.")
                            .font(.system(size: 13))
                            .foregroundStyle(Color(hex: "#a6abd0"))
                    }
                }
            } else if myFID != nil, !myCells.isEmpty {
                Text("You're in with \(myCells.count) square\(myCells.count == 1 ? "" : "s"). \(game.claims.count)/25 claimed.")
                    .font(.system(size: 13))
                    .foregroundStyle(Color(hex: "#a6abd0"))
            } else if myFID == nil {
                Text("Sign in to claim a square. \(game.claims.count)/25 claimed.")
                    .font(.system(size: 13))
                    .foregroundStyle(Color(hex: "#a6abd0"))
            } else {
                Text("Tap a square to claim it. \(game.claims.count)/25 claimed.")
                    .font(.system(size: 13))
                    .foregroundStyle(Color(hex: "#a6abd0"))
            }
            if let ht = game.halfTime, store.winnerFID(for: game, score: ht) != nil {
                Text("Halftime \(ht.home)-\(ht.away): square \(ScoreSquareStore.cellKey(home: ht.home, away: ht.away)) wins.")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color(hex: "#f4f6ff"))
            }
            if let ft = game.fullTime, store.winnerFID(for: game, score: ft) != nil {
                Text("Fulltime \(ft.home)-\(ft.away): square \(ScoreSquareStore.cellKey(home: ft.home, away: ft.away)) wins.")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color(hex: "#f4f6ff"))
            }
        }
    }
}

/// A claimer's pfp in a grid cell. Loads the user for the FID and
/// shows their pfp; falls back to a plain circle while loading.
private struct ScoreSquarePfp: View {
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

// MARK: - Composer team picker
//
// Shown from the bolt menu when Score Square is picked. The composer
// chooses a home and an away team (crests from the club registry,
// the same logos as the EPL sticker pack); the snap URL carries them
// as ?home=ARS&away=CHE.

struct ScoreSquareTeamPickerView: View {
    @Binding var home: Club?
    @Binding var away: Club?
    var onAttach: () -> Void
    var onCancel: () -> Void

    var body: some View {
        NavigationStack {
            Form {
                Picker("Home team", selection: $home) {
                    ForEach(ClubRegistry.all) { club in
                        HStack(spacing: 8) {
                            CachedImage(url: club.crestURL)
                                .frame(width: 24, height: 24)
                                .clipShape(Circle())
                            Text(club.name)
                        }
                        .tag(club as Club?)
                    }
                }
                Picker("Away team", selection: $away) {
                    ForEach(ClubRegistry.all) { club in
                        HStack(spacing: 8) {
                            CachedImage(url: club.crestURL)
                                .frame(width: 24, height: 24)
                                .clipShape(Circle())
                            Text(club.name)
                        }
                        .tag(club as Club?)
                    }
                }
            }
            .navigationTitle("Score Square")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onCancel)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Attach", action: onAttach)
                        .disabled(home == nil || away == nil || home == away)
                }
            }
        }
    }
}

// MARK: - How to play
//
// An info sheet that says the quiet part out loud: tapping a square
// is just an entry, the shuffle decides your final square, so it is
// luck, not skill. It also nudges the deployer to finalize the
// halftime and fulltime scores.

struct ScoreSquareHowToPlayView: View {
    let match: ScoreSquareMatch
    let game: ScoreSquareStore.Game
    let isCreator: Bool
    var onClose: () -> Void

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                Text("Score Square: \(match.home.name) vs \(match.away.name)")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Color(hex: "#f4f6ff"))
                VStack(alignment: .leading, spacing: 10) {
                    Text("Tap a square to enter. You can claim more than one.")
                    Text("When all 25 squares are claimed, the pfps shuffle to random squares and the scores are revealed.")
                    Text("Your final square is luck, not skill. The square you tapped is just your entry, the shuffle decides where you land.")
                    Text("If the halftime score matches your square, you win. If the fulltime score matches, you win. Just brags.")
                }
                .font(.system(size: 15))
                .foregroundStyle(Color(hex: "#a6abd0"))
                if isCreator {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("You posted this game.")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Color(hex: "#f4f6ff"))
                        if game.halfTime == nil {
                            Text("When the whistle goes at halftime, tap the square that matches the halftime score to set it.")
                                .font(.system(size: 15))
                                .foregroundStyle(Color(hex: "#a6abd0"))
                        } else if game.fullTime == nil {
                            Text("Halftime is set. When the match ends, tap the square that matches the fulltime score to set it.")
                                .font(.system(size: 15))
                                .foregroundStyle(Color(hex: "#a6abd0"))
                        } else {
                            Text("Both scores are set. The winners are marked on the grid.")
                                .font(.system(size: 15))
                                .foregroundStyle(Color(hex: "#a6abd0"))
                        }
                    }
                }
                Spacer()
            }
            .padding()
            .navigationTitle("How to play")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Got it", action: onClose)
                }
            }
        }
    }
}
