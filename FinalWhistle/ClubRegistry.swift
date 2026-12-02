import Foundation

/// One club: the id, the display name, the 3-letter code, the crest
/// URL (a Wikipedia thumbnail), and the league it plays in. A club
/// that plays in two leagues has two entries here, one per league,
/// with distinct ids and distinct Link types: the Link type is the
/// code plus a 2-letter ISO qualifier for the league ("EN" for the
/// Premier League, "UC" for the Champions League), so following
/// Liverpool in both leagues writes two Links. Do not invent new
/// codes; if a club is added later, add one row here and one Link
/// type, and do not change existing codes. All codes are 3
/// characters, distinct within a league, and every Link type fits
/// the 8-character limit.
struct Club: Identifiable, Hashable {
    let id: String
    let name: String
    /// The 3-letter code, shared by a club's entries in both leagues.
    let code: String
    let crestURL: URL
    /// "Premier League" or "Champions League". Used to group the list.
    let league: String

    /// The 2-letter ISO qualifier for this league entry: "EN" for
    /// the Premier League (England), "UC" for the Champions League.
    /// Two letters, not one, so the qualifier is a generally known
    /// ISO code rather than an invented letter. Add a new league by
    /// adding its qualifier here and a row in the table below.
    var leagueQualifier: String {
        league == "Champions League" ? "UC" : "EN"
    }

    /// The Hypersnap Link type for this league entry: the 3-letter
    /// code plus the 2-letter league qualifier, e.g. "LIVEN" for
    /// Premier League Liverpool, "LIVUC" for Champions League
    /// Liverpool. A club in both leagues has two distinct Links and
    /// can be followed and unfollowed per league. Legacy Link types
    /// ("LIV", "LIVU") still resolve via club(forLinkType:), so
    /// nothing a fan already picked is lost.
    var linkType: String {
        code + leagueQualifier
    }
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

/// The club table for 2026-27, verified live Dec 1, 2026.
///
/// Premier League 20: the 17 survivors from 2025-26 plus the three
/// promoted from the Championship — Coventry City (champions),
/// Ipswich Town (runners-up), Hull City (play-off winners). They
/// replaced West Ham United, Burnley, and Wolverhampton Wanderers,
/// relegated at the end of 2025-26. Coventry and Ipswich ARE in the
/// Premier League this season; the 2025-26 table that left them out
/// is last season's.
///
/// Champions League 36: the 2026-27 league phase, from UEFA. The
/// five English clubs (Arsenal, Aston Villa, Liverpool, Man City,
/// Man United) appear here as well as in the Premier League list,
/// each with its own Link type, so a fan can follow a club in one
/// league, the other, or both.
enum ClubRegistry {
    static let premierLeague: [Club] = [
        Club(id: "arsenal", name: "Arsenal", code: "ARS", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/5/53/Arsenal_FC.svg/330px-Arsenal_FC.svg.png")!, league: "Premier League"),
        Club(id: "aston-villa", name: "Aston Villa", code: "AVL", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/9/9a/Aston_Villa_FC_new_crest.svg/330px-Aston_Villa_FC_new_crest.svg.png")!, league: "Premier League"),
        Club(id: "bournemouth", name: "Bournemouth", code: "BOU", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/e/e5/AFC_Bournemouth_%282013%29.svg/330px-AFC_Bournemouth_%282013%29.svg.png")!, league: "Premier League"),
        Club(id: "brentford", name: "Brentford", code: "BRE", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/2/2a/Brentford_FC_crest.svg/330px-Brentford_FC_crest.svg.png")!, league: "Premier League"),
        Club(id: "brighton", name: "Brighton & Hove Albion", code: "BHA", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/d/d0/Brighton_and_Hove_Albion_FC_crest.svg/330px-Brighton_and_Hove_Albion_FC_crest.svg.png")!, league: "Premier League"),
        Club(id: "chelsea", name: "Chelsea", code: "CHE", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/c/cc/Chelsea_FC.svg/330px-Chelsea_FC.svg.png")!, league: "Premier League"),
        Club(id: "coventry", name: "Coventry City", code: "COV", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/7/7b/Coventry_City_FC_crest.svg/330px-Coventry_City_FC_crest.svg.png")!, league: "Premier League"),
        Club(id: "crystal-palace", name: "Crystal Palace", code: "CRY", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/a/a2/Crystal_Palace_FC_logo_%282022%29.svg/330px-Crystal_Palace_FC_logo_%282022%29.svg.png")!, league: "Premier League"),
        Club(id: "everton", name: "Everton", code: "EVE", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/7/7c/Everton_FC_logo.svg/330px-Everton_FC_logo.svg.png")!, league: "Premier League"),
        Club(id: "fulham", name: "Fulham", code: "FUL", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/e/eb/Fulham_FC_%28shield%29.svg/330px-Fulham_FC_%28shield%29.svg.png")!, league: "Premier League"),
        Club(id: "hull", name: "Hull City", code: "HUL", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/5/54/Hull_City_A.F.C._logo.svg/330px-Hull_City_A.F.C._logo.svg.png")!, league: "Premier League"),
        Club(id: "ipswich", name: "Ipswich Town", code: "IPS", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/4/43/Ipswich_Town.svg/330px-Ipswich_Town.svg.png")!, league: "Premier League"),
        Club(id: "leeds", name: "Leeds United", code: "LEE", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/5/54/Leeds_United_F.C._logo.svg/330px-Leeds_United_F.C._logo.svg.png")!, league: "Premier League"),
        Club(id: "liverpool", name: "Liverpool", code: "LIV", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/0/0c/Liverpool_FC.svg/330px-Liverpool_FC.svg.png")!, league: "Premier League"),
        Club(id: "man-city", name: "Manchester City", code: "MCI", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/e/eb/Manchester_City_FC_badge.svg/330px-Manchester_City_FC_badge.svg.png")!, league: "Premier League"),
        Club(id: "man-utd", name: "Manchester United", code: "MUN", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/7/7a/Manchester_United_FC_crest.svg/330px-Manchester_United_FC_crest.svg.png")!, league: "Premier League"),
        Club(id: "newcastle", name: "Newcastle United", code: "NEW", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/8/87/Newcastle_United_FC_2026_crest.svg/330px-Newcastle_United_FC_2026_crest.svg.png")!, league: "Premier League"),
        Club(id: "nottingham-forest", name: "Nottingham Forest", code: "NFO", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/e/e5/Nottingham_Forest_F.C._logo.svg/330px-Nottingham_Forest_F.C._logo.svg.png")!, league: "Premier League"),
        Club(id: "sunderland", name: "Sunderland", code: "SUN", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/7/77/Logo_Sunderland.svg/330px-Logo_Sunderland.svg.png")!, league: "Premier League"),
        Club(id: "tottenham", name: "Tottenham Hotspur", code: "TOT", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/b/b4/Tottenham_Hotspur.svg/330px-Tottenham_Hotspur.svg.png")!, league: "Premier League"),
    ]

    /// The Champions League league phase for 2026-27 (36 clubs,
    /// from UEFA). Crests are the Wikipedia thumbnails, same 330px
    /// form as the Premier League set.
    static let championsLeague: [Club] = [
        Club(id: "arsenal-ucl", name: "Arsenal", code: "ARS", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/5/53/Arsenal_FC.svg/330px-Arsenal_FC.svg.png")!, league: "Champions League"),
        Club(id: "aston-villa-ucl", name: "Aston Villa", code: "AVL", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/9/9a/Aston_Villa_FC_new_crest.svg/330px-Aston_Villa_FC_new_crest.svg.png")!, league: "Champions League"),
        Club(id: "liverpool-ucl", name: "Liverpool", code: "LIV", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/0/0c/Liverpool_FC.svg/330px-Liverpool_FC.svg.png")!, league: "Champions League"),
        Club(id: "man-city-ucl", name: "Manchester City", code: "MCI", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/e/eb/Manchester_City_FC_badge.svg/330px-Manchester_City_FC_badge.svg.png")!, league: "Champions League"),
        Club(id: "man-utd-ucl", name: "Manchester United", code: "MUN", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/7/7a/Manchester_United_FC_crest.svg/330px-Manchester_United_FC_crest.svg.png")!, league: "Champions League"),
        Club(id: "real-madrid", name: "Real Madrid", code: "RMA", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/5/56/Real_Madrid_CF.svg/330px-Real_Madrid_CF.svg.png")!, league: "Champions League"),
        Club(id: "barcelona", name: "Barcelona", code: "BAR", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/4/47/FC_Barcelona_%28crest%29.svg/330px-FC_Barcelona_%28crest%29.svg.png")!, league: "Champions League"),
        Club(id: "atletico-madrid", name: "Atlético Madrid", code: "ATM", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/f/f9/Atletico_Madrid_Logo_2024.svg/330px-Atletico_Madrid_Logo_2024.svg.png")!, league: "Champions League"),
        Club(id: "real-betis", name: "Real Betis", code: "BET", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/2/2f/Real_Betis_2022_logo.svg/330px-Real_Betis_2022_logo.svg.png")!, league: "Champions League"),
        Club(id: "villarreal", name: "Villarreal", code: "VIL", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/b/b9/Villarreal_CF_logo-en.svg/330px-Villarreal_CF_logo-en.svg.png")!, league: "Champions League"),
        Club(id: "psg", name: "Paris Saint-Germain", code: "PSG", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/a/a7/Paris_Saint-Germain_F.C..svg/330px-Paris_Saint-Germain_F.C..svg.png")!, league: "Champions League"),
        Club(id: "lens", name: "Lens", code: "LEN", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/c/cc/RC_Lens_logo.svg/330px-RC_Lens_logo.svg.png")!, league: "Champions League"),
        Club(id: "lille", name: "Lille", code: "LIL", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/3/3f/Lille_OSC_2018_logo.svg/330px-Lille_OSC_2018_logo.svg.png")!, league: "Champions League"),
        Club(id: "bayern", name: "Bayern Munich", code: "BAY", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/commons/thumb/8/8d/FC_Bayern_M%C3%BCnchen_logo_%282024%29.svg/330px-FC_Bayern_M%C3%BCnchen_logo_%282024%29.svg.png")!, league: "Champions League"),
        Club(id: "dortmund", name: "Borussia Dortmund", code: "BVB", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/commons/thumb/6/67/Borussia_Dortmund_logo.svg/330px-Borussia_Dortmund_logo.svg.png")!, league: "Champions League"),
        Club(id: "leipzig", name: "RB Leipzig", code: "RBL", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/0/04/RB_Leipzig_2014_logo.svg/330px-RB_Leipzig_2014_logo.svg.png")!, league: "Champions League"),
        Club(id: "stuttgart", name: "VfB Stuttgart", code: "STU", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/commons/thumb/e/eb/VfB_Stuttgart_1893_Logo.svg/330px-VfB_Stuttgart_1893_Logo.svg.png")!, league: "Champions League"),
        Club(id: "inter", name: "Inter", code: "INT", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/commons/thumb/0/05/FC_Internazionale_Milano_2021.svg/330px-FC_Internazionale_Milano_2021.svg.png")!, league: "Champions League"),
        Club(id: "napoli", name: "Napoli", code: "NAP", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/commons/thumb/4/4d/SSC_Napoli_2025_%28white_and_azure%29.svg/330px-SSC_Napoli_2025_%28white_and_azure%29.svg.png")!, league: "Champions League"),
        Club(id: "roma", name: "Roma", code: "ROM", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/f/f7/AS_Roma_logo_%282017%29.svg/330px-AS_Roma_logo_%282017%29.svg.png")!, league: "Champions League"),
        Club(id: "como", name: "Como", code: "COM", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/commons/thumb/9/99/Calcio_Como_-_logo_%28Italy%2C_2019-%29.svg/330px-Calcio_Como_-_logo_%28Italy%2C_2019-%29.svg.png")!, league: "Champions League"),
        Club(id: "psv", name: "PSV Eindhoven", code: "PSV", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/0/05/PSV_Eindhoven.svg/330px-PSV_Eindhoven.svg.png")!, league: "Champions League"),
        Club(id: "feyenoord", name: "Feyenoord", code: "FEY", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/commons/thumb/f/f9/Feyenoord_logo_since_2024.svg/330px-Feyenoord_logo_since_2024.svg.png")!, league: "Champions League"),
        Club(id: "sporting", name: "Sporting CP", code: "SPO", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/9/97/Sporting_Clube_de_Portugal_logo_%282026%29.svg/330px-Sporting_Clube_de_Portugal_logo_%282026%29.svg.png")!, league: "Champions League"),
        Club(id: "porto", name: "Porto", code: "POR", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/f/f1/FC_Porto.svg/330px-FC_Porto.svg.png")!, league: "Champions League"),
        Club(id: "club-brugge", name: "Club Brugge", code: "BRU", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/d/d0/Club_Brugge_KV_logo.svg/330px-Club_Brugge_KV_logo.svg.png")!, league: "Champions League"),
        Club(id: "aek", name: "AEK Athens", code: "AEK", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/0/04/AEK_Athens_FC_logo.svg/330px-AEK_Athens_FC_logo.svg.png")!, league: "Champions League"),
        Club(id: "fenerbahce", name: "Fenerbahçe", code: "FEN", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/3/39/Fenerbah%C3%A7e.svg/330px-Fenerbah%C3%A7e.svg.png")!, league: "Champions League"),
        Club(id: "galatasaray", name: "Galatasaray", code: "GAL", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/commons/thumb/0/07/Galatasaray_S.K._Logo_2026_5-stars.svg/330px-Galatasaray_S.K._Logo_2026_5-stars.svg.png")!, league: "Champions League"),
        Club(id: "shakhtar", name: "Shakhtar Donetsk", code: "SHK", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/a/a1/FC_Shakhtar_Donetsk.svg/330px-FC_Shakhtar_Donetsk.svg.png")!, league: "Champions League"),
        Club(id: "slavia", name: "Slavia Praha", code: "SLA", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/commons/thumb/2/2b/SK_Slavia_Praha_full_logo.svg/330px-SK_Slavia_Praha_full_logo.svg.png")!, league: "Champions League"),
        Club(id: "slovan", name: "Slovan Bratislava", code: "SLO", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/commons/thumb/0/01/SK_Slovan_Bratislava_logo.svg/330px-SK_Slovan_Bratislava_logo.svg.png")!, league: "Champions League"),
        Club(id: "lask", name: "LASK", code: "LAS", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/commons/thumb/a/a2/LASK-Logo_2023.svg/330px-LASK-Logo_2023.svg.png")!, league: "Champions League"),
        Club(id: "sabah", name: "Sabah", code: "SAB", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/1/17/Sabah_FK_%28Azerbaijan%29_logo.svg/330px-Sabah_FK_%28Azerbaijan%29_logo.svg.png")!, league: "Champions League"),
        Club(id: "viking", name: "Viking", code: "VIK", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/1/13/Viking_FK_logo_2020.svg/330px-Viking_FK_logo_2020.svg.png")!, league: "Champions League"),
        Club(id: "bodo-glimt", name: "Bodø/Glimt", code: "BOD", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/8/8d/FK_Bodo_Glimt_logo.svg/330px-FK_Bodo_Glimt_logo.svg.png")!, league: "Champions League"),
    ]

    /// Every club, Premier League first, then Champions League.
    static let all: [Club] = premierLeague + championsLeague

    /// The club for a Link type, or nil when the type is not in the
    /// registry (a future club, or a typo). Callers ignore such
    /// Links for display: they do not crash and do not show an
    /// unknown club chip. The Link type is league-specific: "LIVEN"
    /// is Premier League Liverpool, "LIVUC" is Champions League
    /// Liverpool. Legacy types still resolve so nothing a fan
    /// already picked is lost: the bare code ("LIV") is Premier
    /// League Liverpool, and code plus "U" ("LIVU") is Champions
    /// League Liverpool. A legacy plain code for a Champions League
    /// club whose code is not in the Premier League (the first UCL
    /// release used the plain code, e.g. "RMA") still resolves to
    /// that UCL club.
    static func club(forLinkType linkType: String) -> Club? {
        // New format: code + 2-letter qualifier (e.g. "LIVEN", "LIVUC").
        if let club = all.first(where: { $0.linkType == linkType }) {
            return club
        }
        // Legacy: code + "U" for UCL (e.g. "LIVU").
        if linkType.count == 4, linkType.hasSuffix("U") {
            let code = String(linkType.dropLast())
            if let club = championsLeague.first(where: { $0.code == code }) {
                return club
            }
        }
        // Legacy: bare code (e.g. "LIV"). Prefer the Premier League
        // entry; fall back to Champions League for codes that only
        // exist there.
        if let club = premierLeague.first(where: { $0.code == linkType }) {
            return club
        }
        return championsLeague.first { $0.code == linkType }
    }

    /// Every Link type that can name this league entry, new and
    /// legacy. Premier League: the new type ("LIVEN") and the legacy
    /// bare code ("LIV"). Champions League: the new type ("LIVUC")
    /// and the legacy "U" suffix ("LIVU"), plus the bare code when
    /// the code is not in the Premier League (the first UCL release
    /// used plain codes, e.g. "RMA"). Used when removing a follow,
    /// so a legacy Link is removed even though new follows write
    /// the new type.
    static func allLinkTypes(for club: Club) -> [String] {
        if club.league == "Champions League" {
            var types = [club.linkType, club.code + "U"]
            if premierLeague.first(where: { $0.code == club.code }) == nil {
                types.append(club.code)
            }
            return types
        } else {
            return [club.linkType, club.code]
        }
    }

    /// Every Link type that names this club across leagues, new and
    /// legacy, plus the favorite. Used by the fan list so fans with
    /// legacy Links still show up.
    static func allLinkTypesForClub(code: String) -> [String] {
        var types: [String] = []
        for entry in all where entry.code == code {
            types.append(contentsOf: allLinkTypes(for: entry))
        }
        types.append("FAV" + code)
        return Array(Set(types))
    }

    /// The club for a 3-letter code, preferring the Premier League
    /// entry when a club plays in both leagues. Kept for callers
    /// that only have a code, not a full Link type.
    static func club(forCode code: String) -> Club? {
        premierLeague.first { $0.code == code }
            ?? championsLeague.first { $0.code == code }
    }

    static func club(forID id: String) -> Club? {
        all.first { $0.id == id }
    }
}
