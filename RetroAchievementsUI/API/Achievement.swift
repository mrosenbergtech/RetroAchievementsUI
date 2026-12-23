//
//  Achievement.swift
//  RetroAchievementsUI
//
//  Created by Michael Rosenberg on 6/13/24.
//

import Foundation

struct Achievement: Codable {
    let id: Int
    let numAwarded: Int
    let numAwardedHardcore: Int
    let title: String
    let description: String
    let points: Int
    let trueRatio: Int
    let author: String
    let dateModified: String?
    let dateCreated: String
    let badgeName: String
    let displayOrder: Int
    let memAddr: String
    let type: String?
    let dateEarnedHardcore: String?
    let dateEarned: String?
    
    enum CodingKeys: String, CodingKey {
        case id = "ID"
        case numAwarded = "NumAwarded"
        case numAwardedHardcore = "NumAwardedHardcore"
        case title = "Title"
        case description = "Description"
        case points = "Points"
        case trueRatio = "TrueRatio"
        case author = "Author"
        case dateModified = "DateModified"
        case dateCreated = "DateCreated"
        case badgeName = "BadgeName"
        case displayOrder = "DisplayOrder"
        case memAddr = "MemAddr"
        case type = "Type"
        case dateEarnedHardcore = "DateEarnedHardcore"
        case dateEarned = "DateEarned"
    }
}

// MARK: - Decoding

extension Achievement {
    /// Written out so that one achievement with a missing count does not fail
    /// its whole game. The unlock counts are null until somebody earns it.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(Int.self, forKey: .id)
        numAwarded = try c.decodeIfPresent(Int.self, forKey: .numAwarded) ?? 0
        numAwardedHardcore = try c.decodeIfPresent(Int.self, forKey: .numAwardedHardcore) ?? 0
        title = try c.decode(String.self, forKey: .title)
        description = try c.decodeIfPresent(String.self, forKey: .description) ?? ""
        points = try c.decodeIfPresent(Int.self, forKey: .points) ?? 0
        trueRatio = try c.decodeIfPresent(Int.self, forKey: .trueRatio) ?? 0
        author = try c.decodeIfPresent(String.self, forKey: .author) ?? ""
        dateModified = try c.decodeIfPresent(String.self, forKey: .dateModified)
        dateCreated = try c.decodeIfPresent(String.self, forKey: .dateCreated) ?? ""
        // RetroAchievements' own placeholder badge.
        badgeName = try c.decodeIfPresent(String.self, forKey: .badgeName) ?? "00001"
        displayOrder = try c.decodeIfPresent(Int.self, forKey: .displayOrder) ?? 0
        memAddr = try c.decodeIfPresent(String.self, forKey: .memAddr) ?? ""
        type = try c.decodeIfPresent(String.self, forKey: .type)
        dateEarnedHardcore = try c.decodeIfPresent(String.self, forKey: .dateEarnedHardcore)
        dateEarned = try c.decodeIfPresent(String.self, forKey: .dateEarned)
    }
}
