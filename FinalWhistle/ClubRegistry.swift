import Foundation

/// One club: the id, the display name, the 3-letter link_type code
/// used for the Hypersnap Link, the crest URL (a Wikipedia thumbnail),
/// and the league it plays in. Do not invent new codes; if a club is
/// added later, add one row here and one Link type, and do not change
/// existing codes. All codes are 3 characters, distinct, and fit the
/// 8-character Link type limit.
struct Club: Identifiable, Hashable {
    let id: String
    let name: String
    /// The Link type for this club.
    let code: String
    let crestURL: URL
    /// "Premier League" or "Champions League". Used to group the list.
    let league: String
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

/// The v1 club table: the Premier League 20 plus the top Champions
/// League clubs for 2025-26. Ipswich and Leicester are NOT here:
/// both were relegated at the end of 2024-25 and play in the
/// Championship this season. Coventry are Championship too (last in
/// the Premier League in 2000-01). The bundled table in the app is
/// the registry for v1; the type definition cast from the registry
/// FID is a nice-to-have, not a blocker.
enum ClubRegistry {
    static let premierLeague: [Club] = [
        Club(id: "arsenal", name: "Arsenal", code: "ARS", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/5/53/Arsenal_FC.svg/330px-Arsenal_FC.svg.png")!, league: "Premier League"),
        Club(id: "aston-villa", name: "Aston Villa", code: "AVL", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/9/9a/Aston_Villa_FC_new_crest.svg/330px-Aston_Villa_FC_new_crest.svg.png")!, league: "Premier League"),
        Club(id: "bournemouth", name: "Bournemouth", code: "BOU", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/e/e5/AFC_Bournemouth_%282013%29.svg/330px-AFC_Bournemouth_%282013%29.svg.png")!, league: "Premier League"),
        Club(id: "brentford", name: "Brentford", code: "BRE", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/2/2a/Brentford_FC_crest.svg/330px-Brentford_FC_crest.svg.png")!, league: "Premier League"),
        Club(id: "brighton", name: "Brighton & Hove Albion", code: "BHA", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/d/d0/Brighton_and_Hove_Albion_FC_crest.svg/330px-Brighton_and_Hove_Albion_FC_crest.svg.png")!, league: "Premier League"),
        Club(id: "burnley", name: "Burnley", code: "BUR", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/6/6d/Burnley_FC_Logo.svg/330px-Burnley_FC_Logo.svg.png")!, league: "Premier League"),
        Club(id: "chelsea", name: "Chelsea", code: "CHE", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/c/cc/Chelsea_FC.svg/330px-Chelsea_FC.svg.png")!, league: "Premier League"),
        Club(id: "crystal-palace", name: "Crystal Palace", code: "CRY", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/a/a2/Crystal_Palace_FC_logo_%282022%29.svg/330px-Crystal_Palace_FC_logo_%282022%29.svg.png")!, league: "Premier League"),
        Club(id: "everton", name: "Everton", code: "EVE", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/7/7c/Everton_FC_logo.svg/330px-Everton_FC_logo.svg.png")!, league: "Premier League"),
        Club(id: "fulham", name: "Fulham", code: "FUL", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/e/eb/Fulham_FC_%28shield%29.svg/330px-Fulham_FC_%28shield%29.svg.png")!, league: "Premier League"),
        Club(id: "leeds", name: "Leeds United", code: "LEE", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/5/54/Leeds_United_F.C._logo.svg/330px-Leeds_United_F.C._logo.svg.png")!, league: "Premier League"),
        Club(id: "liverpool", name: "Liverpool", code: "LIV", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/0/0c/Liverpool_FC.svg/330px-Liverpool_FC.svg.png")!, league: "Premier League"),
        Club(id: "man-city", name: "Manchester City", code: "MCI", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/e/eb/Manchester_City_FC_badge.svg/330px-Manchester_City_FC_badge.svg.png")!, league: "Premier League"),
        Club(id: "man-utd", name: "Manchester United", code: "MUN", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/7/7a/Manchester_United_FC_crest.svg/330px-Manchester_United_FC_crest.svg.png")!, league: "Premier League"),
        Club(id: "newcastle", name: "Newcastle United", code: "NEW", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/8/87/Newcastle_United_FC_2026_crest.svg/330px-Newcastle_United_FC_2026_crest.svg.png")!, league: "Premier League"),
        Club(id: "nottingham-forest", name: "Nottingham Forest", code: "NFO", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/e/e5/Nottingham_Forest_F.C._logo.svg/330px-Nottingham_Forest_F.C._logo.svg.png")!, league: "Premier League"),
        Club(id: "sunderland", name: "Sunderland", code: "SUN", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/7/77/Logo_Sunderland.svg/330px-Logo_Sunderland.svg.png")!, league: "Premier League"),
        Club(id: "tottenham", name: "Tottenham Hotspur", code: "TOT", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/b/b4/Tottenham_Hotspur.svg/330px-Tottenham_Hotspur.svg.png")!, league: "Premier League"),
        Club(id: "west-ham", name: "West Ham United", code: "WHU", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/c/c2/West_Ham_United_FC_logo.svg/330px-West_Ham_United_FC_logo.svg.png")!, league: "Premier League"),
        Club(id: "wolves", name: "Wolverhampton Wanderers", code: "WOL", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/c/c9/Wolverhampton_Wanderers_FC_crest.svg/330px-Wolverhampton_Wanderers_FC_crest.svg.png")!, league: "Premier League"),
    ]

    /// The top Champions League clubs for 2025-26 (league phase).
    /// Crests are the Wikipedia thumbnails, same 330px form as the
    /// Premier League set.
    static let championsLeague: [Club] = [
        Club(id: "real-madrid", name: "Real Madrid", code: "RMA", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/5/56/Real_Madrid_CF.svg/330px-Real_Madrid_CF.svg.png")!, league: "Champions League"),
        Club(id: "barcelona", name: "Barcelona", code: "BAR", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/4/47/FC_Barcelona_%28crest%29.svg/330px-FC_Barcelona_%28crest%29.svg.png")!, league: "Champions League"),
        Club(id: "atletico-madrid", name: "Atlético Madrid", code: "ATM", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/f/f9/Atletico_Madrid_Logo_2024.svg/330px-Atletico_Madrid_Logo_2024.svg.png")!, league: "Champions League"),
        Club(id: "psg", name: "Paris Saint-Germain", code: "PSG", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/a/a7/Paris_Saint-Germain_F.C..svg/330px-Paris_Saint-Germain_F.C..svg.png")!, league: "Champions League"),
        Club(id: "bayern", name: "Bayern Munich", code: "BAY", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/commons/thumb/8/8d/FC_Bayern_M%C3%BCnchen_logo_%282024%29.svg/330px-FC_Bayern_M%C3%BCnchen_logo_%282024%29.svg.png")!, league: "Champions League"),
        Club(id: "dortmund", name: "Borussia Dortmund", code: "BVB", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/commons/thumb/6/67/Borussia_Dortmund_logo.svg/330px-Borussia_Dortmund_logo.svg.png")!, league: "Champions League"),
        Club(id: "inter", name: "Inter", code: "INT", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/commons/thumb/0/05/FC_Internazionale_Milano_2021.svg/330px-FC_Internazionale_Milano_2021.svg.png")!, league: "Champions League"),
        Club(id: "juventus", name: "Juventus", code: "JUV", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/commons/thumb/e/ed/Juventus_FC_-_logo_black_%28Italy%2C_2020%29.svg/330px-Juventus_FC_-_logo_black_%28Italy%2C_2020%29.svg.png")!, league: "Champions League"),
        Club(id: "napoli", name: "Napoli", code: "NAP", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/commons/thumb/4/4d/SSC_Napoli_2025_%28white_and_azure%29.svg/330px-SSC_Napoli_2025_%28white_and_azure%29.svg.png")!, league: "Champions League"),
        Club(id: "atalanta", name: "Atalanta", code: "ATA", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/f/f2/Atalanta_BC_new_logo.svg/330px-Atalanta_BC_new_logo.svg.png")!, league: "Champions League"),
        Club(id: "ajax", name: "Ajax", code: "AJA", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/commons/thumb/0/0d/Logo_AFC_Ajax_%281928-1991%2C_2025-%29.png/330px-Logo_AFC_Ajax_%281928-1991%2C_2025-%29.png")!, league: "Champions League"),
        Club(id: "psv", name: "PSV Eindhoven", code: "PSV", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/0/05/PSV_Eindhoven.svg/330px-PSV_Eindhoven.svg.png")!, league: "Champions League"),
        Club(id: "benfica", name: "Benfica", code: "BEN", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/a/a2/SL_Benfica_logo.svg/330px-SL_Benfica_logo.svg.png")!, league: "Champions League"),
        Club(id: "sporting", name: "Sporting CP", code: "SPO", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/9/97/Sporting_Clube_de_Portugal_logo_%282026%29.svg/330px-Sporting_Clube_de_Portugal_logo_%282026%29.svg.png")!, league: "Champions League"),
        Club(id: "celtic", name: "Celtic", code: "CEL", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/7/71/Celtic_FC_crest.svg/330px-Celtic_FC_crest.svg.png")!, league: "Champions League"),
        Club(id: "leverkusen", name: "Bayer Leverkusen", code: "LEV", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/5/59/Bayer_04_Leverkusen_logo.svg/330px-Bayer_04_Leverkusen_logo.svg.png")!, league: "Champions League"),
        Club(id: "marseille", name: "Marseille", code: "MAR", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/commons/thumb/4/4f/Olympique_de_Marseille_2026_logo.svg/330px-Olympique_de_Marseille_2026_logo.svg.png")!, league: "Champions League"),
        Club(id: "monaco", name: "Monaco", code: "MON", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/c/cf/LogoASMonacoFC2021.svg/330px-LogoASMonacoFC2021.svg.png")!, league: "Champions League"),
        Club(id: "athletic-bilbao", name: "Athletic Bilbao", code: "ATH", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/9/98/Club_Athletic_Bilbao_logo.svg/330px-Club_Athletic_Bilbao_logo.svg.png")!, league: "Champions League"),
        Club(id: "villarreal", name: "Villarreal", code: "VIL", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/b/b9/Villarreal_CF_logo-en.svg/330px-Villarreal_CF_logo-en.svg.png")!, league: "Champions League"),
        Club(id: "frankfurt", name: "Eintracht Frankfurt", code: "FRA", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/7/7e/Eintracht_Frankfurt_crest.svg/330px-Eintracht_Frankfurt_crest.svg.png")!, league: "Champions League"),
        Club(id: "club-brugge", name: "Club Brugge", code: "BRU", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/d/d0/Club_Brugge_KV_logo.svg/330px-Club_Brugge_KV_logo.svg.png")!, league: "Champions League"),
    ]

    /// Every club, Premier League first, then Champions League.
    static let all: [Club] = premierLeague + championsLeague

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
