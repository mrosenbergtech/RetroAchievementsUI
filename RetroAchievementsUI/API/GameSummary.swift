//
//  GameSummary.swift
//  RetroAchievementsUI
//
//  Created by Michael Rosenberg on 6/7/24.
//

import Foundation

struct GameSummary: Codable {
    let id: Int
    let title: String
    let consoleID: Int
    let forumTopicID: Int?
    let flags: Int? // Note: Use Optional<Int> instead of Int if flags can be null
    let imageIcon: String
    let imageTitle: String
    let imageIngame: String
    let imageBoxArt: String
    let publisher: String?
    let developer: String?
    let genre: String?
    /// Null for event games ("Achievement of the Week", "Bounty Hunters
    /// Villains" and friends), which have no release date. Those turn up in
    /// recent achievements often, and a non-optional String here failed the
    /// whole decode.
    let released: String?
    let isFinal: Bool
    let richPresencePatch: String
    let playersTotal: Int?
    let achievementsPublished: Int?
    let pointsTotal: Int?
    let guideURL: String? // Note: Use Optional<String> instead of String if guideURL can be null
    let consoleName: String
    let parentGameID: Int? // Note: Use Optional<Int> instead of Int if parentGameID can be null
    let numDistinctPlayers: Int
    let numAchievements: Int
    let achievements: [String: Achievement]
    let numAwardedToUser: Int
    let numAwardedToUserHardcore: Int
    let numDistinctPlayersCasual: Int
    let numDistinctPlayersHardcore: Int
    let userCompletion: String
    let userCompletionHardcore: String
    /// **Seconds** this user has spent in the game, as RetroAchievements
    /// measures it. Optional: absent on games the user has never opened,
    /// and the field itself postdates some of the API's own examples.
    ///
    /// The unit is not documented and the docs' sample value is 60, which
    /// reads equally well as either. It is seconds: Super Mario 64 returns
    /// 98232 for an account with 59/114 unlocked — 27h, not 1637h. Shipped
    /// as minutes in 5.0.0 and reported by a user within a day (issue #8):
    /// 36 minutes of play displayed as 36 hours.
    let userTotalPlaytime: Int?
    let highestAwardKind: String?
    let highestAwardDate: String?
    
    enum CodingKeys: String, CodingKey {
        case id = "ID"
        case title = "Title"
        case consoleID = "ConsoleID"
        case forumTopicID = "ForumTopicID"
        case flags = "Flags"
        case imageIcon = "ImageIcon"
        case imageTitle = "ImageTitle"
        case imageIngame = "ImageIngame"
        case imageBoxArt = "ImageBoxArt"
        case publisher = "Publisher"
        case developer = "Developer"
        case genre = "Genre"
        case released = "Released"
        case isFinal = "IsFinal"
        case richPresencePatch = "RichPresencePatch"
        case playersTotal = "players_total"
        case achievementsPublished = "achievements_published"
        case pointsTotal = "points_total"
        case guideURL = "GuideURL"
        case consoleName = "ConsoleName"
        case parentGameID = "ParentGameID"
        case numDistinctPlayers = "NumDistinctPlayers"
        case numAchievements = "NumAchievements"
        case achievements = "Achievements"
        case numAwardedToUser = "NumAwardedToUser"
        case numAwardedToUserHardcore = "NumAwardedToUserHardcore"
        case numDistinctPlayersCasual = "NumDistinctPlayersCasual"
        case numDistinctPlayersHardcore = "NumDistinctPlayersHardcore"
        case userTotalPlaytime = "UserTotalPlaytime"
        case userCompletion = "UserCompletion"
        case userCompletionHardcore = "UserCompletionHardcore"
        case highestAwardKind = "HighestAwardKind"
        case highestAwardDate = "HighestAwardDate"
    }
}

extension GameSummary {
    /// Achievements in the order the set author intended.
    ///
    /// The API delivers these as a dictionary keyed by stringified ID. Sorting
    /// by that key is lexicographic — "10" lands before "9" — which is what the
    /// achievements list used to do, so sets appeared shuffled.
    var orderedAchievements: [Achievement] {
        achievements.values.sorted {
            $0.displayOrder == $1.displayOrder
                ? $0.id < $1.id
                : $0.displayOrder < $1.displayOrder
        }
    }
}

extension GameSummary {
    /// Playtime as a human reads it: "45m", "3h 12m", "1h".
    ///
    /// Nil rather than "0m" when the user has never played the game, so a
    /// caller can leave the stat out entirely instead of printing a zero that
    /// looks like a measurement.
    var playtimeDescription: String? {
        Self.playtimeDescription(seconds: userTotalPlaytime)
    }

    /// The parameter is named for its unit deliberately: reading this field
    /// as minutes is the bug in issue #8, and an unlabelled Int invited it.
    static func playtimeDescription(seconds: Int?) -> String? {
        guard let seconds, seconds > 0 else { return nil }

        let hours = seconds / 3600
        let minutes = (seconds % 3600) / 60
        if hours == 0 {
            // Under a minute is still time played — "0m" would read as none.
            return minutes == 0 ? "<1m" : "\(minutes)m"
        }
        if minutes == 0 { return "\(hours)h" }
        return "\(hours)h \(minutes)m"
    }
}

// MARK: - Decoding

extension GameSummary {
    /// Written out so that a count nobody has filled in yet does not fail the
    /// whole game. RetroAchievements sends null for a game's player and
    /// achievement counts until it has worked them out, which is the case for
    /// sets nobody has played.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(Int.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        consoleID = try c.decode(Int.self, forKey: .consoleID)
        forumTopicID = try c.decodeIfPresent(Int.self, forKey: .forumTopicID)
        flags = try c.decodeIfPresent(Int.self, forKey: .flags)
        imageIcon = try c.decodeIfPresent(String.self, forKey: .imageIcon) ?? ""
        imageTitle = try c.decodeIfPresent(String.self, forKey: .imageTitle) ?? ""
        imageIngame = try c.decodeIfPresent(String.self, forKey: .imageIngame) ?? ""
        imageBoxArt = try c.decodeIfPresent(String.self, forKey: .imageBoxArt) ?? ""
        publisher = try c.decodeIfPresent(String.self, forKey: .publisher)
        developer = try c.decodeIfPresent(String.self, forKey: .developer)
        genre = try c.decodeIfPresent(String.self, forKey: .genre)
        released = try c.decodeIfPresent(String.self, forKey: .released)
        isFinal = try c.decodeIfPresent(Bool.self, forKey: .isFinal) ?? false
        richPresencePatch = try c.decodeIfPresent(String.self, forKey: .richPresencePatch) ?? ""
        playersTotal = try c.decodeIfPresent(Int.self, forKey: .playersTotal)
        achievementsPublished = try c.decodeIfPresent(Int.self, forKey: .achievementsPublished)
        pointsTotal = try c.decodeIfPresent(Int.self, forKey: .pointsTotal)
        guideURL = try c.decodeIfPresent(String.self, forKey: .guideURL)
        consoleName = try c.decode(String.self, forKey: .consoleName)
        parentGameID = try c.decodeIfPresent(Int.self, forKey: .parentGameID)
        numDistinctPlayers = try c.decodeIfPresent(Int.self, forKey: .numDistinctPlayers) ?? 0
        achievements = try c.decode([String: Achievement].self, forKey: .achievements)
        numAchievements = try c.decodeIfPresent(Int.self, forKey: .numAchievements)
            ?? achievements.count
        numAwardedToUser = try c.decodeIfPresent(Int.self, forKey: .numAwardedToUser) ?? 0
        numAwardedToUserHardcore = try c.decodeIfPresent(Int.self, forKey: .numAwardedToUserHardcore) ?? 0
        numDistinctPlayersCasual = try c.decodeIfPresent(Int.self, forKey: .numDistinctPlayersCasual) ?? 0
        numDistinctPlayersHardcore = try c.decodeIfPresent(Int.self, forKey: .numDistinctPlayersHardcore) ?? 0
        userCompletion = try c.decodeIfPresent(String.self, forKey: .userCompletion) ?? "0.00%"
        userCompletionHardcore = try c.decodeIfPresent(String.self, forKey: .userCompletionHardcore) ?? "0.00%"
        userTotalPlaytime = try c.decodeIfPresent(Int.self, forKey: .userTotalPlaytime)
        highestAwardKind = try c.decodeIfPresent(String.self, forKey: .highestAwardKind)
        highestAwardDate = try c.decodeIfPresent(String.self, forKey: .highestAwardDate)
    }
}
