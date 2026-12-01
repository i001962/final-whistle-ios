import Foundation

/// One Premier League club: the id from final-whistle-epl.json, the
/// display name, the 3-letter link_type code used for the Hypersnap
/// Link, and the crest URL (the same Wikipedia thumbnail the sticker
/// pack uses). Do not invent new codes; if a club is added later, add
/// one row here and one Link type, and do not change existing codes.
struct Club: Identifiable, Hashable {
    let id: String
    let name: String
    /// The Link type for this club. All codes are 3 characters,
    /// distinct, and fit the 8-character Link type limit.
    let code: String
    let crestURL: URL
}

/// The Fans registry target.
///
/// TODO: replace the dev target with a dedicated Fans registry FID
/// before shipping. Create one new Hypersnap native FID to act as the
/// registry target (it never needs to post), record it here, and
/// nowhere else. For local dev and testing only, the target is Peel
/// FID 4294967310: the Dec 1 test proved a custom Link type to that
/// FID stores and reads correctly. Do not ship with Peel as the
/// registry target — the registry must be its own FID so Peel's
/// personal follows do not pollute fan discovery and fan discovery
/// does not pollute Peel's follows.
enum FansRegistry {
    static let targetFID: UInt64 = 4294967310
}

/// The v1 club table: Premier League only, 20 clubs. The bundled
/// table in the app is the registry for v1; the type definition cast
/// from the registry FID is a nice-to-have, not a blocker.
enum ClubRegistry {
    static let all: [Club] = [
        Club(id: "arsenal", name: "Arsenal", code: "ARS", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/5/53/Arsenal_FC.svg/330px-Arsenal_FC.svg.png")!),
        Club(id: "aston-villa", name: "Aston Villa", code: "AVL", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/9/9a/Aston_Villa_FC_new_crest.svg/330px-Aston_Villa_FC_new_crest.svg.png")!),
        Club(id: "bournemouth", name: "Bournemouth", code: "BOU", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/e/e5/AFC_Bournemouth_%282013%29.svg/330px-AFC_Bournemouth_%282013%29.svg.png")!),
        Club(id: "brentford", name: "Brentford", code: "BRE", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/2/2a/Brentford_FC_crest.svg/330px-Brentford_FC_crest.svg.png")!),
        Club(id: "brighton", name: "Brighton & Hove Albion", code: "BHA", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/d/d0/Brighton_and_Hove_Albion_FC_crest.svg/330px-Brighton_and_Hove_Albion_FC_crest.svg.png")!),
        Club(id: "burnley", name: "Burnley", code: "BUR", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/6/6d/Burnley_FC_Logo.svg/330px-Burnley_FC_Logo.svg.png")!),
        Club(id: "chelsea", name: "Chelsea", code: "CHE", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/c/cc/Chelsea_FC.svg/330px-Chelsea_FC.svg.png")!),
        Club(id: "crystal-palace", name: "Crystal Palace", code: "CRY", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/a/a2/Crystal_Palace_FC_logo_%282022%29.svg/330px-Crystal_Palace_FC_logo_%282022%29.svg.png")!),
        Club(id: "everton", name: "Everton", code: "EVE", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/7/7c/Everton_FC_logo.svg/330px-Everton_FC_logo.svg.png")!),
        Club(id: "fulham", name: "Fulham", code: "FUL", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/e/eb/Fulham_FC_%28shield%29.svg/330px-Fulham_FC_%28shield%29.svg.png")!),
        Club(id: "leeds", name: "Leeds United", code: "LEE", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/5/54/Leeds_United_F.C._logo.svg/330px-Leeds_United_F.C._logo.svg.png")!),
        Club(id: "liverpool", name: "Liverpool", code: "LIV", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/0/0c/Liverpool_FC.svg/330px-Liverpool_FC.svg.png")!),
        Club(id: "man-city", name: "Manchester City", code: "MCI", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/e/eb/Manchester_City_FC_badge.svg/330px-Manchester_City_FC_badge.svg.png")!),
        Club(id: "man-utd", name: "Manchester United", code: "MUN", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/7/7a/Manchester_United_FC_crest.svg/330px-Manchester_United_FC_crest.svg.png")!),
        Club(id: "newcastle", name: "Newcastle United", code: "NEW", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/8/87/Newcastle_United_FC_2026_crest.svg/330px-Newcastle_United_FC_2026_crest.svg.png")!),
        Club(id: "nottingham-forest", name: "Nottingham Forest", code: "NFO", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/e/e5/Nottingham_Forest_F.C._logo.svg/330px-Nottingham_Forest_F.C._logo.svg.png")!),
        Club(id: "sunderland", name: "Sunderland", code: "SUN", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/7/77/Logo_Sunderland.svg/330px-Logo_Sunderland.svg.png")!),
        Club(id: "tottenham", name: "Tottenham Hotspur", code: "TOT", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/b/b4/Tottenham_Hotspur.svg/330px-Tottenham_Hotspur.svg.png")!),
        Club(id: "west-ham", name: "West Ham United", code: "WHU", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/c/c2/West_Ham_United_FC_logo.svg/330px-West_Ham_United_FC_logo.svg.png")!),
        Club(id: "wolves", name: "Wolverhampton Wanderers", code: "WOL", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/c/c9/Wolverhampton_Wanderers_FC_crest.svg/330px-Wolverhampton_Wanderers_FC_crest.svg.png")!),
    ]

    /// The club for a Link type code, or nil when the code is not in
    /// the registry (a future club, or a typo). Callers ignore such
    /// Links for display: they do not crash and do not show an
    /// unknown club chip.
    static func club(forCode code: String) -> Club? {
        all.first { $0.code == code }
    }

    static func club(forID id: String) -> Club? {
        all.first { $0.id == id }
    }
}
