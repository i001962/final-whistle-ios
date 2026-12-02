import Foundation

/// One club: the id, the display name, the 3- or 4-letter code, and
/// the crest URL (a Wikipedia thumbnail). One entry per team, listed
/// alphabetically by name; there are no leagues. The Link type is
/// just the code, e.g. "LIV" for Liverpool. Do not invent new codes;
/// if a club is added later, add one row here. All codes are 3 or 4
/// characters, distinct across the whole list, and every Link type
/// fits the 8-character limit.
struct Club: Identifiable, Hashable {
    let id: String
    let name: String
    /// The 3- or 4-letter code. The Link type is the code itself.
    let code: String
    let crestURL: URL

    /// The Hypersnap Link type for this club: just the code, e.g.
    /// "LIV" for Liverpool. One Link per club; there is no league
    /// qualifier. Legacy Link types ("LIVU", "LIVEN", "LIVUC") still
    /// resolve via club(forLinkType:), so nothing a fan already
    /// picked is lost.
    var linkType: String {
        code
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

/// The club table: 51 teams, one entry each, alphabetical by name.
/// The 20 Premier League 2026-27 clubs plus the 31 Champions League
/// 2026-27 clubs that are not in the Premier League. The five
/// English clubs in both (Arsenal, Aston Villa, Liverpool, Man City,
/// Man United) appear once here, not twice: there are no leagues,
/// so a club has one entry and one Link type.
///
/// Premier League 20: the 17 survivors from 2025-26 plus the three
/// promoted from the Championship — Coventry City (champions),
/// Ipswich Town (runners-up), Hull City (play-off winners). They
/// replaced West Ham United, Burnley, and Wolverhampton Wanderers,
/// relegated at the end of 2025-26. Coventry and Ipswich ARE in the
/// Premier League this season; the 2025-26 table that left them out
/// is last season's.
///
/// Champions League 36: the 2026-27 league phase, from UEFA.
enum ClubRegistry {
    /// Every club, alphabetical by name.
    static let all: [Club] = [
        Club(id: "aek", name: "AEK Athens", code: "AEK", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/0/04/AEK_Athens_FC_logo.svg/330px-AEK_Athens_FC_logo.svg.png")!),
        Club(id: "arsenal", name: "Arsenal", code: "ARS", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/5/53/Arsenal_FC.svg/330px-Arsenal_FC.svg.png")!),
        Club(id: "aston-villa", name: "Aston Villa", code: "AVL", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/9/9a/Aston_Villa_FC_new_crest.svg/330px-Aston_Villa_FC_new_crest.svg.png")!),
        Club(id: "atletico-madrid", name: "Atlético Madrid", code: "ATM", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/f/f9/Atletico_Madrid_Logo_2024.svg/330px-Atletico_Madrid_Logo_2024.svg.png")!),
        Club(id: "barcelona", name: "Barcelona", code: "BAR", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/4/47/FC_Barcelona_%28crest%29.svg/330px-FC_Barcelona_%28crest%29.svg.png")!),
        Club(id: "bayern", name: "Bayern Munich", code: "BAY", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/commons/thumb/8/8d/FC_Bayern_M%C3%BCnchen_logo_%282024%29.svg/330px-FC_Bayern_M%C3%BCnchen_logo_%282024%29.svg.png")!),
        Club(id: "bodo-glimt", name: "Bodø/Glimt", code: "BOD", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/8/8d/FK_Bodo_Glimt_logo.svg/330px-FK_Bodo_Glimt_logo.svg.png")!),
        Club(id: "dortmund", name: "Borussia Dortmund", code: "BVB", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/commons/thumb/6/67/Borussia_Dortmund_logo.svg/330px-Borussia_Dortmund_logo.svg.png")!),
        Club(id: "bournemouth", name: "Bournemouth", code: "BOU", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/e/e5/AFC_Bournemouth_%282013%29.svg/330px-AFC_Bournemouth_%282013%29.svg.png")!),
        Club(id: "brentford", name: "Brentford", code: "BRE", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/2/2a/Brentford_FC_crest.svg/330px-Brentford_FC_crest.svg.png")!),
        Club(id: "brighton", name: "Brighton & Hove Albion", code: "BHA", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/d/d0/Brighton_and_Hove_Albion_FC_crest.svg/330px-Brighton_and_Hove_Albion_FC_crest.svg.png")!),
        Club(id: "chelsea", name: "Chelsea", code: "CHE", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/c/cc/Chelsea_FC.svg/330px-Chelsea_FC.svg.png")!),
        Club(id: "club-brugge", name: "Club Brugge", code: "BRU", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/d/d0/Club_Brugge_KV_logo.svg/330px-Club_Brugge_KV_logo.svg.png")!),
        Club(id: "como", name: "Como", code: "COM", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/commons/thumb/9/99/Calcio_Como_-_logo_%28Italy%2C_2019-%29.svg/330px-Calcio_Como_-_logo_%28Italy%2C_2019-%29.svg.png")!),
        Club(id: "coventry", name: "Coventry City", code: "COV", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/7/7b/Coventry_City_FC_crest.svg/330px-Coventry_City_FC_crest.svg.png")!),
        Club(id: "crystal-palace", name: "Crystal Palace", code: "CRY", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/a/a2/Crystal_Palace_FC_logo_%282022%29.svg/330px-Crystal_Palace_FC_logo_%282022%29.svg.png")!),
        Club(id: "everton", name: "Everton", code: "EVE", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/7/7c/Everton_FC_logo.svg/330px-Everton_FC_logo.svg.png")!),
        Club(id: "fenerbahce", name: "Fenerbahçe", code: "FEN", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/3/39/Fenerbah%C3%A7e.svg/330px-Fenerbah%C3%A7e.svg.png")!),
        Club(id: "feyenoord", name: "Feyenoord", code: "FEY", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/commons/thumb/f/f9/Feyenoord_logo_since_2024.svg/330px-Feyenoord_logo_since_2024.svg.png")!),
        Club(id: "fulham", name: "Fulham", code: "FUL", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/e/eb/Fulham_FC_%28shield%29.svg/330px-Fulham_FC_%28shield%29.svg.png")!),
        Club(id: "galatasaray", name: "Galatasaray", code: "GAL", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/commons/thumb/0/07/Galatasaray_S.K._Logo_2026_5-stars.svg/330px-Galatasaray_S.K._Logo_2026_5-stars.svg.png")!),
        Club(id: "hull", name: "Hull City", code: "HUL", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/5/54/Hull_City_A.F.C._logo.svg/330px-Hull_City_A.F.C._logo.svg.png")!),
        Club(id: "inter", name: "Inter", code: "INT", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/commons/thumb/0/05/FC_Internazionale_Milano_2021.svg/330px-FC_Internazionale_Milano_2021.svg.png")!),
        Club(id: "ipswich", name: "Ipswich Town", code: "IPS", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/4/43/Ipswich_Town.svg/330px-Ipswich_Town.svg.png")!),
        Club(id: "lask", name: "LASK", code: "LAS", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/commons/thumb/a/a2/LASK-Logo_2023.svg/330px-LASK-Logo_2023.svg.png")!),
        Club(id: "leeds", name: "Leeds United", code: "LEE", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/5/54/Leeds_United_F.C._logo.svg/330px-Leeds_United_F.C._logo.svg.png")!),
        Club(id: "lens", name: "Lens", code: "LEN", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/c/cc/RC_Lens_logo.svg/330px-RC_Lens_logo.svg.png")!),
        Club(id: "lille", name: "Lille", code: "LIL", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/3/3f/Lille_OSC_2018_logo.svg/330px-Lille_OSC_2018_logo.svg.png")!),
        Club(id: "liverpool", name: "Liverpool", code: "LIV", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/0/0c/Liverpool_FC.svg/330px-Liverpool_FC.svg.png")!),
        Club(id: "man-city", name: "Manchester City", code: "MCI", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/e/eb/Manchester_City_FC_badge.svg/330px-Manchester_City_FC_badge.svg.png")!),
        Club(id: "man-utd", name: "Manchester United", code: "MUN", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/7/7a/Manchester_United_FC_crest.svg/330px-Manchester_United_FC_crest.svg.png")!),
        Club(id: "napoli", name: "Napoli", code: "NAP", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/commons/thumb/4/4d/SSC_Napoli_2025_%28white_and_azure%29.svg/330px-SSC_Napoli_2025_%28white_and_azure%29.svg.png")!),
        Club(id: "newcastle", name: "Newcastle United", code: "NEW", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/8/87/Newcastle_United_FC_2026_crest.svg/330px-Newcastle_United_FC_2026_crest.svg.png")!),
        Club(id: "nottingham-forest", name: "Nottingham Forest", code: "NFO", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/e/e5/Nottingham_Forest_F.C._logo.svg/330px-Nottingham_Forest_F.C._logo.svg.png")!),
        Club(id: "psg", name: "Paris Saint-Germain", code: "PSG", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/a/a7/Paris_Saint-Germain_F.C..svg/330px-Paris_Saint-Germain_F.C..svg.png")!),
        Club(id: "porto", name: "Porto", code: "POR", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/f/f1/FC_Porto.svg/330px-FC_Porto.svg.png")!),
        Club(id: "psv", name: "PSV Eindhoven", code: "PSV", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/0/05/PSV_Eindhoven.svg/330px-PSV_Eindhoven.svg.png")!),
        Club(id: "leipzig", name: "RB Leipzig", code: "RBL", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/0/04/RB_Leipzig_2014_logo.svg/330px-RB_Leipzig_2014_logo.svg.png")!),
        Club(id: "real-betis", name: "Real Betis", code: "BET", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/2/2f/Real_Betis_2022_logo.svg/330px-Real_Betis_2022_logo.svg.png")!),
        Club(id: "real-madrid", name: "Real Madrid", code: "RMA", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/5/56/Real_Madrid_CF.svg/330px-Real_Madrid_CF.svg.png")!),
        Club(id: "roma", name: "Roma", code: "ROM", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/f/f7/AS_Roma_logo_%282017%29.svg/330px-AS_Roma_logo_%282017%29.svg.png")!),
        Club(id: "sabah", name: "Sabah", code: "SAB", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/1/17/Sabah_FK_%28Azerbaijan%29_logo.svg/330px-Sabah_FK_%28Azerbaijan%29_logo.svg.png")!),
        Club(id: "shakhtar", name: "Shakhtar Donetsk", code: "SHK", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/a/a1/FC_Shakhtar_Donetsk.svg/330px-FC_Shakhtar_Donetsk.svg.png")!),
        Club(id: "slavia", name: "Slavia Praha", code: "SLA", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/commons/thumb/2/2b/SK_Slavia_Praha_full_logo.svg/330px-SK_Slavia_Praha_full_logo.svg.png")!),
        Club(id: "slovan", name: "Slovan Bratislava", code: "SLO", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/commons/thumb/0/01/SK_Slovan_Bratislava_logo.svg/330px-SK_Slovan_Bratislava_logo.svg.png")!),
        Club(id: "sporting", name: "Sporting CP", code: "SPO", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/9/97/Sporting_Clube_de_Portugal_logo_%282026%29.svg/330px-Sporting_Clube_de_Portugal_logo_%282026%29.svg.png")!),
        Club(id: "sunderland", name: "Sunderland", code: "SUN", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/7/77/Logo_Sunderland.svg/330px-Logo_Sunderland.svg.png")!),
        Club(id: "tottenham", name: "Tottenham Hotspur", code: "TOT", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/b/b4/Tottenham_Hotspur.svg/330px-Tottenham_Hotspur.svg.png")!),
        Club(id: "stuttgart", name: "VfB Stuttgart", code: "STU", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/commons/thumb/e/eb/VfB_Stuttgart_1893_Logo.svg/330px-VfB_Stuttgart_1893_Logo.svg.png")!),
        Club(id: "viking", name: "Viking", code: "VIK", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/1/13/Viking_FK_logo_2020.svg/330px-Viking_FK_logo_2020.svg.png")!),
        Club(id: "villarreal", name: "Villarreal", code: "VIL", crestURL: URL(string: "https://thumb.wikimedia.org/wikipedia/en/thumb/b/b9/Villarreal_CF_logo-en.svg/330px-Villarreal_CF_logo-en.svg.png")!),
    ]

    /// The club for a Link type, or nil when the type is not in the
    /// registry (a future club, or a typo). Callers ignore such
    /// Links for display: they do not crash and do not show an
    /// unknown club chip. The Link type is the code itself ("LIV").
    /// Legacy types still resolve so nothing a fan already picked
    /// is lost: code plus "U" ("LIVU", the per-league UCL type),
    /// code plus "EN" ("LIVEN") and code plus "UC" ("LIVUC", the
    /// two-letter ISO qualifier types) all resolve to the same club.
    static func club(forLinkType linkType: String) -> Club? {
        // The code itself.
        if let club = all.first(where: { $0.code == linkType }) {
            return club
        }
        // Legacy: code + "U", code + "EN", code + "UC".
        for suffix in ["U", "EN", "UC"] {
            if linkType.hasSuffix(suffix), linkType.count > suffix.count {
                let code = String(linkType.dropLast(suffix.count))
                if let club = all.first(where: { $0.code == code }) {
                    return club
                }
            }
        }
        return nil
    }

    /// Every Link type that can name this club, new and legacy: the
    /// code itself, plus the legacy suffixes "U", "EN", and "UC".
    /// Used when removing a follow, so a legacy Link is removed
    /// even though new follows write the bare code.
    static func allLinkTypes(for club: Club) -> [String] {
        [club.code, club.code + "U", club.code + "EN", club.code + "UC"]
    }

    /// Every Link type that names this club, new and legacy, plus
    /// the favorite. Used by the fan list so fans with legacy Links
    /// still show up.
    static func allLinkTypesForClub(code: String) -> [String] {
        [code, code + "U", code + "EN", code + "UC", "FAV" + code]
    }

    /// The club for a 3- or 4-letter code.
    static func club(forCode code: String) -> Club? {
        all.first { $0.code == code }
    }

    static func club(forID id: String) -> Club? {
        all.first { $0.id == id }
    }
}
