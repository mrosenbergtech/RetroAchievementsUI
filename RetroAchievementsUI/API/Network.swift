//
//  Network.swift
//  RetroAchievementsUI
//

import Foundation
import SwiftUI

@MainActor
class Network: ObservableObject {
    
    // MARK: - Static Formatters
    private static let statusDateFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd HH:mm:ss"
        df.timeZone = TimeZone(abbreviation: "UTC")
        return df
    }()

    private static let relativeFormatter: RelativeDateTimeFormatter = {
        let rf = RelativeDateTimeFormatter()
        rf.unitsStyle = .full
        return rf
    }()

    // MARK: - Storage
    /// Game and console lists live on disk in Application Support, not in
    /// UserDefaults — they are multi-megabyte, rebuildable payloads.
    private let store: GameListStore

    /// Injectable so tests can drive the API layer through MockURLProtocol
    /// instead of the network.
    private let session: URLSession

    /// Base delay for 429 backoff. Injectable so rate-limit tests don't sleep
    /// for real.
    private let retryBaseDelay: TimeInterval

    init(session: URLSession = .shared,
         store: GameListStore = GameListStore(),
         retryBaseDelay: TimeInterval = 1.0) {
        self.session = session
        self.store = store
        self.retryBaseDelay = retryBaseDelay

        // One-time moves off the legacy UserDefaults storage.
        store.migrateLegacyBlobIfNeeded(.gameList, as: [GameListGame].self)
        store.migrateLegacyBlobIfNeeded(.consoleList, as: [Console].self)

        rarityIndex = store.load(.rarityIndex, as: [Int: Double].self,
                                 ttl: GameListStore.rarityIndexTTL) ?? [:]
        recentWindowByUser = store.load(.recentWindow, as: [String: Int].self) ?? [:]
    }

    // MARK: - Achievement rarity

    /// Rarity for an achievement the app has seen the parent game for.
    func rarity(forAchievement id: Int) -> AchievementRarity? {
        rarityIndex[id].map(AchievementRarity.init(unlockPercentage:))
    }

    /// Folds a game's achievement set into the index. Called for every summary
    /// the app fetches, whoever asked for it.
    private func indexRarities(from summary: GameSummary) {
        let players = summary.numDistinctPlayers
        guard players > 0 else { return }

        var changed = false
        for achievement in summary.achievements.values {
            let share = min(Double(achievement.numAwarded) / Double(players) * 100, 100)
            if rarityIndex[achievement.id] != share {
                rarityIndex[achievement.id] = share
                changed = true
            }
        }
        if changed { store.save(rarityIndex, to: .rarityIndex) }
    }

    /// Fills in rarity for the profile's Recent Achievements deck.
    ///
    /// Deliberately keyed on *distinct games*, not achievements: thirty recent
    /// unlocks usually come from a handful of games, and anything already in
    /// the index costs nothing. On a warm index this makes no requests.
    private var rarityPrefetchTask: Task<Void, Never>?

    /// Hard ceiling on how many games one prefetch may fetch.
    ///
    /// GetUserRecentAchievements is requested with m=999999999 — the user's
    /// entire history. Walking all of it looked for 40 distinct games on a
    /// modest account, which is both wasteful and enough for the API to start
    /// throttling. The deck only ever shows its newest handful, so the newest
    /// distinct games are all that is worth warming.
    private static let maxRarityPrefetchGames = 8

    func prefetchRarityForRecentAchievements() {
        guard rarityPrefetchTask == nil else { return }

        // Ordered-distinct, newest first, then capped.
        var missing: [Int] = []
        for achievement in userRecentAchievements
        where rarityIndex[achievement.id] == nil && !missing.contains(achievement.gameID) {
            missing.append(achievement.gameID)
            if missing.count == Self.maxRarityPrefetchGames { break }
        }
        guard !missing.isEmpty else { return }

        rarityPrefetchTask = Task { @MainActor in
            // Small batches: this runs behind an already-rendered screen and
            // must not contend with anything the user is waiting on.
            for batch in Array(missing).chunked(into: 4) {
                await withTaskGroup(of: Void.self) { group in
                    for gameID in batch {
                        group.addTask { await self.getGameSummary(gameID: gameID) }
                    }
                }
            }
            self.rarityPrefetchTask = nil
        }
    }

    /// Awaits any in-flight rarity prefetch. Tests only.
    func awaitRarityPrefetchForTesting() async {
        await rarityPrefetchTask?.value
    }

    var gameListLastSynced: Date? { store.cachedAt(.gameList) }

    // MARK: - Published Properties
    @Published var profile: Profile? = nil
    @Published var awards: Awards? = nil
    @Published var userRecentlyPlayedGames: [RecentGame] = []
    @Published var userGameCompletionProgress: UserGamesCompletionProgressResult? = nil
    @Published var gameSummaryCache: [Int: GameSummary] = [:]
    /// Comments keyed by achievement ID, fetched on demand by the achievement
    /// detail sheet.
    @Published var commentsCache: [Int: [Comment]] = [:]

    // MARK: Other users
    //
    // Everything about a user other than the signed-in one is cached by
    // lowercased username. The signed-in user keeps its own dedicated
    // properties above: the profile screen is the app's centrepiece and its
    // loading rules are tuned, so pointing it at a shared dictionary would
    // risk that for no gain.
    @Published var otherProfileCache: [String: Profile] = [:]
    @Published var otherAwardsCache: [String: Awards] = [:]
    @Published var otherRecentAchievementsCache: [String: [RecentAchievement]] = [:]
    @Published var otherRecentGamesCache: [String: [RecentGame]] = [:]
    /// Another user's progress on a game: lowercased username → game ID.
    /// Separate from `gameSummaryCache`, which is always the signed-in user's
    /// own progress — mixing them would show your unlocks on their profile.
    @Published var otherGameSummaryCache: [String: [Int: GameSummary]] = [:]

    /// The signed-in user's follow list — this app's "friends".
    @Published var followedUsers: [FollowedUser] = []
    @Published var followedUsersLoaded: Bool = false

    /// Usernames pinned to the top of the Friends tab, oldest first.
    @Published private(set) var pinnedUsernames: [String] = []

    /// This week's featured achievement.
    @Published var achievementOfTheWeek: AchievementOfTheWeek? = nil

    /// The new-sets feed: claims completed recently, and claims in progress.
    @Published var completedSetClaims: [SetClaim] = []
    @Published var activeSetClaims: [SetClaim] = []
    @Published var setClaimsLoaded: Bool = false

    /// Usernames with a profile fetch in flight, so a list of rows that each
    /// ask for the same user on appear makes one request rather than several.
    private var inFlightUserProfiles: Set<String> = []

    /// Achievement ID → share of the game's players holding it, 0–100.
    ///
    /// GetUserRecentAchievements carries no award counts, so the profile deck
    /// cannot work rarity out on its own. Every GameSummary the app fetches —
    /// for any reason — contributes its whole achievement set here, and the
    /// index is persisted, so after the first run the profile shows rarity with
    /// no extra requests at all.
    @Published private(set) var rarityIndex: [Int: Double] = [:]
    @Published var initialWebAPIAuthenticationCheckComplete: Bool = false
    @Published var webAPIAuthenticated: Bool = false
    @Published var consolesCache: Consoles? = nil
    @Published var authenticatedWebAPIUsername: String = ""
    @Published var userRecentAchievements: [RecentAchievement] = []
    @Published var gameList: [GameListGame] = []
    @Published var isFetching: Bool = false

    /// Why the most recent fetch failed, if it did. Cleared as soon as anything
    /// succeeds, so it never lingers after the connection comes back.
    @Published var lastError: RANetworkError? = nil
    
    // Tracks the long-running background game list synchronization
    @Published var isFetchingFullGameList: Bool = false
    @Published var syncProgressPercentage: Double = 0.0

    /// Why the last game-list sync is unfinished, nil once one completes.
    ///
    /// Kept apart from `lastError`, which belongs to the profile. A sync that
    /// ends with `gameList` still empty always sets this, so Browse can tell
    /// "still loading" from "stopped" instead of spinning forever.
    @Published private(set) var gameListError: RANetworkError? = nil
    
    // MARK: - Private State
    private var authenticatedWebAPIKey: String = ""
    private var activeProfileTask: Task<Void, Never>?

    /// True when a screen has nothing to show and a failure explains why.
    var hasNoProfileData: Bool { profile == nil }

    /// Records a failure for the current fetch cycle, keeping the most
    /// actionable one when several concurrent requests fail together.
    ///
    /// Errors are cleared once at the start of a cycle rather than on each
    /// individual success: the fetchers run concurrently, so clearing per
    /// success made the surviving error depend on which request happened to
    /// finish last.
    private func record(_ error: RANetworkError) {
        guard let error = error.reportable else { return }
        guard let existing = lastError else {
            lastError = error
            return
        }
        if error.severity > existing.severity { lastError = error }
    }

    var isUserOnline: Bool {
        buildUserStatusMessage().contains("[Playing")
    }
    
    nonisolated func buildAuthenticationString(username: String, key: String) -> String {
        return "z=\(username)&y=\(key)"
    }
    
    // MARK: - Session Management
    func logout() {
        self.authenticatedWebAPIUsername = ""
        self.authenticatedWebAPIKey = ""
        self.webAPIAuthenticated = false
        self.gameSummaryCache = [:]
        self.userGameCompletionProgress = nil
        self.userRecentlyPlayedGames = []
        self.awards = nil
        self.profile = nil
        self.otherProfileCache = [:]
        self.otherAwardsCache = [:]
        self.otherRecentAchievementsCache = [:]
        self.otherRecentGamesCache = [:]
        self.otherGameSummaryCache = [:]
        self.followedUsers = []
        self.followedUsersLoaded = false
        self.achievementOfTheWeek = nil
        self.completedSetClaims = []
        self.activeSetClaims = []
        self.setClaimsLoaded = false
        self.isFetching = false
        self.isFetchingFullGameList = false
        self.syncProgressPercentage = 0.0
        self.lastError = nil
        self.gameListError = nil
    }

    /// Downloads the catalogue again, however fresh the cached copy is, or
    /// finishes an update that had to stop part-way.
    ///
    /// The old list stays on disk and on screen until its replacement has
    /// arrived. This used to delete it first, so a refresh that failed left
    /// Browse and search with nothing.
    func refreshGameList() async {
        store.clear(.rarityIndex)
        store.clear(.recentWindow)
        await syncGameList(ignoringCache: true)
    }
    
    // MARK: - Orchestration

    /// Fetches everything the profile screen needs, and returns once it has
    /// arrived.
    ///
    /// This used to assign `activeProfileTask` and return immediately without
    /// awaiting it, so only a *second* concurrent caller ever waited for the
    /// data. The first caller — login, and pull-to-refresh — returned before a
    /// single response landed.
    func fetchAllProfileData() async {
        if let existingTask = activeProfileTask {
            return await existingTask.value
        }

        let task = Task { @MainActor in
            self.isFetching = true
            // One cycle, one verdict — see record(_:).
            self.lastError = nil

            // Fetch core user identity and recent activity concurrently.
            await withTaskGroup(of: Void.self) { group in
                group.addTask { await self.getProfile() }
                // Cheap, once per refresh, and the profile is where it shows.
                group.addTask { await self.getAchievementOfTheWeek() }
                group.addTask { await self.getAwards() }
                group.addTask { await self.getUserRecentAchievements() }
                group.addTask { await self.getUserGameCompletionProgress() }
                group.addTask { await self.getUserRecentlyPlayedGames() } // Needed for Status Message
                group.addTask { await self.getGameConsoles() }
            }

            withAnimation(.easeInOut(duration: 0.5)) {
                self.isFetching = false
            }
        }

        activeProfileTask = task
        await task.value
        activeProfileTask = nil

        // Both of these run behind the rendered screen and are not awaited:
        // the game-list sync takes minutes, and the rarity prefetch only fires
        // for games the index has never seen.
        startGameListSyncIfNeeded()
        prefetchRarityForRecentAchievements()
    }

    private var gameListSyncTask: Task<Void, Never>?

    @discardableResult
    private func startGameListSyncIfNeeded(ignoringCache: Bool = false) -> Task<Void, Never> {
        if let running = gameListSyncTask { return running }
        let task = Task { @MainActor in
            if ignoringCache { await self.getGameConsoles(ignoringCache: true) }
            await self.getRAGameList(ignoringCache: ignoringCache)
            self.gameListSyncTask = nil
        }
        gameListSyncTask = task
        return task
    }

    private func syncGameList(ignoringCache: Bool = false) async {
        await startGameListSyncIfNeeded(ignoringCache: ignoringCache).value
    }

    /// Makes sure Browse and search have a catalogue, or a reason why not.
    ///
    /// The sync otherwise only starts after a profile load, so one that failed
    /// — or never started, because the app launched offline — was not tried
    /// again until something reloaded the profile. Runs whenever Browse
    /// appears, and from its Try Again button; costs nothing once loaded.
    func loadGameListIfNeeded() async {
        guard webAPIAuthenticated else { return }
        showCachedCatalogue()
        guard consolesCache == nil || gameList.isEmpty || gameListError != nil else { return }

        // A profile load fetches the console list and starts the sync itself.
        if let profileLoad = activeProfileTask { await profileLoad.value }
        await syncGameList()
    }

    /// Puts whatever is on disk on screen, however old. A week-old catalogue
    /// is still searchable; an empty one is a spinner.
    private func showCachedCatalogue() {
        if consolesCache == nil,
           let cached = store.load(.consoleList, as: [Console].self) {
            self.consolesCache = Consoles(consoles: cached)
        }
        if gameList.isEmpty,
           let cached = store.load(.gameList, as: [GameListGame].self) {
            self.gameList = cached
        }
    }

    /// Awaits any in-flight background game-list sync. Tests use this to keep
    /// stray requests from bleeding into the next case; the app never needs it.
    func awaitGameListSyncForTesting() async {
        await gameListSyncTask?.value
    }

    // MARK: - Network Core

    /// Performs a request, reporting *why* it failed rather than collapsing
    /// every outcome into `nil`.
    nonisolated func makeAPICall(url: URL) async -> Result<Data, RANetworkError> {
        let request = URLRequest(url: url)
        do {
            let (data, response) = try await dataRetryingDroppedConnection(for: request)
            guard let httpResponse = response as? HTTPURLResponse else {
                return .failure(.transport("The server sent an invalid response."))
            }

            switch httpResponse.statusCode {
            case 200...299:
                return .success(data)
            case 401, 403:
                // The Web API rejected the key — no amount of retrying helps.
                return .failure(.unauthorized)
            case 429:
                if let retried = await handleRateLimit(request: request) {
                    return .success(retried)
                }
                return .failure(.rateLimited)
            default:
                return .failure(.server(httpResponse.statusCode))
            }
        } catch {
            return .failure(.from(error))
        }
    }

    /// One quiet second try when the connection itself broke.
    ///
    /// The profile page sends seven requests at once, and a single one dropped
    /// mid-flight was enough to put "Something Went Wrong" over a page that had
    /// otherwise loaded. Every call here is a GET, so repeating one is safe.
    nonisolated private func dataRetryingDroppedConnection(
        for request: URLRequest
    ) async throws -> (Data, URLResponse) {
        do {
            return try await session.data(for: request)
        } catch let error as URLError where RANetworkError.isDroppedConnection(error) {
            try await Task.sleep(nanoseconds: UInt64(retryBaseDelay * 1_000_000_000))
            return try await session.data(for: request)
        }
    }

    /// Fetches and decodes in one step, so a malformed payload is reported as a
    /// decoding failure instead of silently leaving the screen empty.
    nonisolated private func fetch<T: Decodable>(
        _ url: URL?, as type: T.Type
    ) async -> Result<T, RANetworkError> {
        guard let url else {
            return .failure(.transport("Could not build a valid request URL."))
        }

        switch await makeAPICall(url: url) {
        case .success(let data):
            guard let decoded = try? JSONDecoder().decode(T.self, from: data) else {
                return .failure(.decoding)
            }
            return .success(decoded)
        case .failure(let error):
            return .failure(error)
        }
    }

    nonisolated private func handleRateLimit(request: URLRequest) async -> Data? {
        var retries = 1
        while retries < 5 {
            let retryDelay = pow(2.0, Double(retries - 1)) * retryBaseDelay
            try? await Task.sleep(nanoseconds: UInt64(retryDelay * 1_000_000_000))

            if let (data, response) = try? await session.data(for: request),
               (response as? HTTPURLResponse)?.statusCode == 200 {
                return data
            }
            retries += 1
        }
        return nil
    }
    
    func authenticateCredentials(webAPIUsername: String, webAPIKey: String) async {
        let auth = buildAuthenticationString(username: webAPIUsername, key: webAPIKey)
        let url = URL(string: "https://retroachievements.org/API/API_GetUserProfile.php?\(auth)&u=\(webAPIUsername)")

        switch await fetch(url, as: Profile.self) {
        case .success(let profile):
            self.profile = profile
            self.webAPIAuthenticated = true
            self.authenticatedWebAPIUsername = webAPIUsername
            self.authenticatedWebAPIKey = webAPIKey
            self.lastError = nil
            self.initialWebAPIAuthenticationCheckComplete = true
            await self.fetchAllProfileData()

        case .failure(.unauthorized):
            // The key really was rejected — sign the user out and say so.
            self.webAPIAuthenticated = false
            self.lastError = .unauthorized
            self.initialWebAPIAuthenticationCheckComplete = true
            self.isFetching = false

        case .failure(let error):
            // Could not reach the server. That is NOT a credential problem, so
            // don't dump a signed-in user at the login sheet every time they
            // lose signal — keep them in and let the screen offer a retry.
            self.authenticatedWebAPIUsername = webAPIUsername
            self.authenticatedWebAPIKey = webAPIKey
            self.webAPIAuthenticated = !webAPIUsername.isEmpty && !webAPIKey.isEmpty
            self.lastError = error.reportable
            self.initialWebAPIAuthenticationCheckComplete = true
            self.isFetching = false
        }
    }

    // MARK: - Game List Fetching

    /// Brings the catalogue up to date, whole or not at all.
    ///
    /// The list on screen is replaced only once every console has answered. An
    /// update that has to stop — connection lost, signed out, throttled for
    /// minutes — keeps what it has downloaded in the `gameListProgress` slot,
    /// and the next call asks only for the consoles still missing. That slot
    /// existing is what "unfinished" means.
    func getRAGameList(ignoringCache: Bool = false) async {
        let progress = store.load(.gameListProgress, as: [Int: [GameListGame]].self,
                                  ttl: GameListStore.gameListProgressTTL)

        if !ignoringCache, progress == nil,
           let cached = store.load(.gameList, as: [GameListGame].self, ttl: GameListStore.gameListTTL) {
            self.gameList = cached
            self.gameListError = nil
            return
        }

        // Expired: keep showing the old list while the new one downloads.
        showCachedCatalogue()

        self.gameListError = nil
        self.syncProgressPercentage = 0.0
        self.isFetchingFullGameList = true
        defer { self.isFetchingFullGameList = false }

        var consoleFailure: RANetworkError?
        if consolesCache == nil { consoleFailure = await getGameConsoles() }
        guard let consoles = self.consolesCache?.consoles else {
            self.gameListError = consoleFailure?.reportable ?? Self.emptyGameListError
            return
        }

        var downloaded = progress ?? [:]
        var pending = consoles.map(\.id).filter { downloaded[$0] == nil }
        /// Consoles RetroAchievements keeps answering with an error, though
        /// the others work. They must not hold the rest back forever.
        var broken: Set<Int> = []
        var attempts: [Int: Int] = [:]
        var throttles = 0
        var failedBatches = 0
        var lastFailure: RANetworkError?

        // Small batches with a pause between them. Eight at a time, back to
        // back, left the first game opened after an update throttled.
        let batchSize = 4

        while !pending.isEmpty {
            // A game somebody is waiting to see goes first.
            while let waiting = gameSummaryTasks.values.first { _ = await waiting.value }

            // Signed out part-way: whoever signs in next picks it up.
            guard !authenticatedWebAPIUsername.isEmpty else { break }
            let authString = buildAuthenticationString(username: authenticatedWebAPIUsername, key: authenticatedWebAPIKey)

            let batch = Array(pending.prefix(batchSize))
            pending.removeFirst(batch.count)

            let results = await withTaskGroup(
                of: (Int, Result<[GameListGame], RANetworkError>).self
            ) { group in
                for consoleID in batch {
                    group.addTask {
                        let urlString = "https://retroachievements.org/API/API_GetGameList.php?\(authString)&i=\(consoleID)&f=1"
                        return (consoleID, await self.fetch(URL(string: urlString),
                                                            as: [GameListGame].self))
                    }
                }

                var collected: [(Int, Result<[GameListGame], RANetworkError>)] = []
                for await result in group { collected.append(result) }
                return collected
            }

            var failures: [RANetworkError] = []
            for (consoleID, result) in results {
                switch result {
                case .success(let games):
                    downloaded[consoleID] = games
                case .failure(let error):
                    failures.append(error)
                    lastFailure = error
                    // Only an answer about this console counts against it, not
                    // a throttle or a lost connection.
                    switch error {
                    case .server, .decoding, .timedOut:
                        attempts[consoleID, default: 0] += 1
                    default:
                        break
                    }
                    if attempts[consoleID, default: 0] < 3 {
                        pending.append(consoleID)
                    } else {
                        broken.insert(consoleID)
                    }
                }
            }

            self.syncProgressPercentage =
                Double(downloaded.count) / Double(max(consoles.count, 1)) * 100

            let nothingArrived = failures.count == batch.count
            failedBatches = nothingArrived ? failedBatches + 1 : 0

            if failures.contains(.rateLimited) {
                throttles = nothingArrived ? throttles + 1 : 1
                // Waiting is all a throttle needs, so wait, longer each time.
                // Only one lasting many minutes stops the update.
                if throttles > 10 { break }
                store.save(downloaded, to: .gameListProgress)
                await pauseSync(min(15 * pow(2, Double(throttles - 1)), 60))
                continue
            }
            throttles = 0

            if nothingArrived {
                // No connection, or a rejected key: nothing more will arrive.
                let unreachable = failures.allSatisfy {
                    switch $0 {
                    case .server, .decoding, .timedOut: return false
                    default: return true
                    }
                }
                if unreachable || failedBatches >= 3 { break }
            }

            await pauseSync(1)
        }

        guard pending.isEmpty, !downloaded.isEmpty else {
            if !downloaded.isEmpty { store.save(downloaded, to: .gameListProgress) }
            self.gameListError = lastFailure?.reportable ?? Self.emptyGameListError
            return
        }

        // A broken console keeps the games already known for it, and stays
        // unfinished so that the next call asks for it again.
        let kept = self.gameList.filter { broken.contains($0.consoleID) }
        let list = consoles.flatMap { downloaded[$0.id] ?? [] } + kept
        guard !list.isEmpty else {
            store.clear(.gameListProgress)
            self.gameListError = Self.emptyGameListError
            return
        }
        self.gameList = list
        store.save(list, to: .gameList)
        if broken.isEmpty {
            store.clear(.gameListProgress)
        } else {
            store.save(downloaded, to: .gameListProgress)
            self.gameListError = lastFailure?.reportable
        }
    }

    /// Seconds, in units of the injectable retry delay so tests don't wait.
    private func pauseSync(_ seconds: Double) async {
        try? await Task.sleep(nanoseconds: UInt64(seconds * retryBaseDelay * 1_000_000_000))
    }

    /// For a sync that ended with nothing and no error worth quoting.
    private static let emptyGameListError =
        RANetworkError.transport("The game library could not be downloaded.")

    // MARK: - Individual Data Fetchers
    func getProfile() async {
        let auth = buildAuthenticationString(username: authenticatedWebAPIUsername, key: authenticatedWebAPIKey)
        let url = URL(string: "https://retroachievements.org/API/API_GetUserProfile.php?\(auth)&u=\(self.authenticatedWebAPIUsername)")
        switch await fetch(url, as: Profile.self) {
        case .success(let decoded): self.profile = decoded
        case .failure(let error): record(error)
        }
    }

    func getAwards() async {
        let auth = buildAuthenticationString(username: authenticatedWebAPIUsername, key: authenticatedWebAPIKey)
        let url = URL(string: "https://retroachievements.org/API/API_GetUserAwards.php?\(auth)&u=\(self.authenticatedWebAPIUsername)")
        switch await fetch(url, as: Awards.self) {
        case .success(let decoded): self.awards = decoded
        case .failure(let error): record(error)
        }

        // NOTE: this method used to loop over every game award and serially
        // await getGameSummary(gameID:) — one full GetGameInfoAndUserProgress
        // round-trip per award, inside the profile load. An account with 200
        // masteries paid 200 sequential requests before the profile could
        // finish. Everything the award cards need already arrives in the single
        // GetUserCompletionProgress call that runs in parallel with this one,
        // so the loop is gone. See awardCards(hardcoreMode:).
    }

    /// Award cards for the profile/collection screens, joined from the awards
    /// and completion-progress responses. No additional requests.
    func awardCards(hardcoreMode: Bool) -> [AwardCardModel] {
        guard let awards else { return [] }

        let progressByGameID = Dictionary(
            (userGameCompletionProgress?.results ?? []).map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )

        return AwardCardModel.build(
            awards: filterHighestAwardType(awards: awards.visibleUserAwards),
            progress: progressByGameID,
            hardcoreMode: hardcoreMode
        )
    }

    func getUserRecentlyPlayedGames() async {
        let auth = buildAuthenticationString(username: authenticatedWebAPIUsername, key: authenticatedWebAPIKey)
        // c=25, not the previous c=3: Recently Played is a scrollable carousel
        // now, so three games no longer fills it. This also makes the profile
        // status message far more likely to find the user's last-played game.
        let url = URL(string: "https://retroachievements.org/API/API_GetUserRecentlyPlayedGames.php?\(auth)&u=\(self.authenticatedWebAPIUsername)&c=25")
        switch await fetch(url, as: [RecentGame].self) {
        case .success(let decoded): self.userRecentlyPlayedGames = decoded
        case .failure(let error): record(error)
        }
    }

    /// GetUserRecentAchievements caps its response at 500 rows — and when the
    /// cap is hit it does **not** return the newest 500. It returns an older
    /// slice.
    ///
    /// `nonisolated` because tests read it from `MockURLProtocol`'s request
    /// handler, which is a Sendable closure running off the main actor. Both
    /// constants are immutable value types, so this is free of risk — and
    /// without it the reference is an error under the Swift 6 language mode.
    nonisolated static let recentAchievementResultCap = 500

    /// Look-back windows in minutes: 1 day, 7 days, 30 days, 180 days, 2 years.
    nonisolated static let recentAchievementWindows = [1_440, 10_080, 43_200, 259_200, 1_051_200]

    /// Index of the window to try first for a user never seen before. 30 days
    /// suits an active player: one request, comfortably under the cap.
    private static let defaultRecentWindowIndex = 2

    /// The window that last worked, per username, persisted across launches.
    ///
    /// How much history a player has does not change between refreshes, so
    /// re-deriving the window every time is wasted work: only the first refresh
    /// for a given account should pay for narrowing or widening. Keyed by
    /// username so switching accounts — or viewing someone else — cannot
    /// inherit the wrong starting point.
    private var recentWindowByUser: [String: Int] = [:]

    /// Remembers the window that settled, if it is not what we already had.
    private func rememberRecentWindow(_ index: Int, for user: String) {
        guard recentWindowByUser[user] != index else { return }
        recentWindowByUser[user] = index
        store.save(recentWindowByUser, to: .recentWindow)
    }

    /// Below this many rows the window is widened, provided widening does not
    /// hit the cap.
    ///
    /// The deck shows 30 achievements *after* the Hardcore Mode and unofficial
    /// filters run, so the raw list needs headroom: a player who mixes softcore
    /// and hardcore could see most of a small window filtered away. Four times
    /// the deck's size leaves room for that without chasing history nobody
    /// looks at.
    private static let comfortableRecentCount = 120

    /// Recent achievements, over the widest window that stays under the API's cap.
    ///
    /// This used to ask for `m=999999999` — "everything". For any player with
    /// more than 500 achievements in range that hits the cap, and the API then
    /// answers with an *old* slice rather than the newest rows. A real account
    /// (x1b2, ~19.5k points) got achievements ending 2025-10-27 while actively
    /// playing in August 2026 — ten months stale, and nothing to do with
    /// hardcore/softcore.
    ///
    /// The goal is the widest window that is still under the cap: capped rows
    /// are wrong, and a too-narrow window starves the filtered deck. Rather
    /// than start at the widest and discard two 500-row (~230 KB) responses on
    /// the way down, this starts where an active player usually lands, then
    /// narrows if capped or widens if there is room. Common case: one request.
    func getUserRecentAchievements() async {
        let windows = Self.recentAchievementWindows
        let user = authenticatedWebAPIUsername
        // Start where this account settled last time; a first-time account
        // starts at the default and pays the search once.
        var index = recentWindowByUser[user] ?? Self.defaultRecentWindowIndex
        var visited = Set<Int>()
        var best: [RecentAchievement]?
        var bestIndex = index

        while !visited.contains(index) {
            visited.insert(index)

            let auth = buildAuthenticationString(username: authenticatedWebAPIUsername, key: authenticatedWebAPIKey)
            let url = URL(string: "https://retroachievements.org/API/API_GetUserRecentAchievements.php?\(auth)&u=\(self.authenticatedWebAPIUsername)&m=\(windows[index])")

            switch await fetch(url, as: [RecentAchievement].self) {
            case .failure(let error):
                // Keep anything a narrower window already produced rather than
                // discarding good rows over a failed widening attempt.
                if let best { self.userRecentAchievements = best } else { record(error) }
                return

            case .success(let decoded):
                if decoded.count >= Self.recentAchievementResultCap {
                    // Capped: these rows are an old slice, not the newest, so
                    // they can never be the answer. Narrow and retry.
                    guard index > 0 else {
                        // Even the narrowest window is capped — a player with
                        // 500+ unlocks in a day. Best effort.
                        self.userRecentAchievements = best ?? decoded
                        rememberRecentWindow(best == nil ? index : bestIndex, for: user)
                        return
                    }
                    index -= 1
                    continue
                }

                // Under the cap, so trustworthy. Keep the largest such result.
                if decoded.count >= (best?.count ?? -1) {
                    best = decoded
                    bestIndex = index
                }

                if decoded.count < Self.comfortableRecentCount, index < windows.count - 1 {
                    // Room for more history without risking the cap.
                    index += 1
                    continue
                }

                self.userRecentAchievements = best ?? decoded
                rememberRecentWindow(bestIndex, for: user)
                return
            }
        }

        if let best {
            self.userRecentAchievements = best
            rememberRecentWindow(bestIndex, for: user)
        }
    }

    func getUserGameCompletionProgress() async {
        let auth = buildAuthenticationString(username: authenticatedWebAPIUsername, key: authenticatedWebAPIKey)
        let url = URL(string: "https://retroachievements.org/API/API_GetUserCompletionProgress.php?\(auth)&u=\(self.authenticatedWebAPIUsername)&c=500")
        switch await fetch(url, as: UserGamesCompletionProgressResult.self) {
        case .success(let decoded): self.userGameCompletionProgress = decoded
        case .failure(let error): record(error)
        }
    }

    /// Game summaries being fetched, by game ID.
    private var gameSummaryTasks: [Int: Task<RANetworkError?, Never>] = [:]

    /// One game, with the signed-in user's progress on it.
    ///
    /// The request runs in its own task rather than the caller's, and callers
    /// asking for the same game share it. A view's `.task` is cancelled when
    /// SwiftUI rebuilds the view, which happens to every sheet on the Duo as
    /// its column is measured, and that used to throw the request away.
    ///
    /// - Returns: the failure, if any, so the game sheet can show its own
    ///   error. It is not recorded in `lastError`: one game failing to load is
    ///   not a reason to tell the user their profile is broken.
    @discardableResult
    func getGameSummary(gameID: Int) async -> RANetworkError? {
        if let running = gameSummaryTasks[gameID] { return await running.value }

        let task = Task { @MainActor in
            let failure = await self.fetchGameSummary(gameID: gameID)
            self.gameSummaryTasks[gameID] = nil
            return failure
        }
        gameSummaryTasks[gameID] = task
        return await task.value
    }

    private func fetchGameSummary(gameID: Int) async -> RANetworkError? {
        let auth = buildAuthenticationString(username: authenticatedWebAPIUsername, key: authenticatedWebAPIKey)
        let url = URL(string: "https://retroachievements.org/API/API_GetGameInfoAndUserProgress.php?\(auth)&g=\(gameID)&u=\(self.authenticatedWebAPIUsername)&a=1")
        switch await fetch(url, as: GameSummary.self) {
        case .success(let decoded):
            self.gameSummaryCache[gameID] = decoded
            indexRarities(from: decoded)
            return nil
        case .failure(let error):
            return error
        }
    }

    /// Comments for one achievement.
    ///
    /// Fetched on demand — the profile load must not pay for comments on every
    /// achievement the user might tap.
    ///
    /// - Returns: the failure, if any, so the sheet can show its own error
    ///   without disturbing the app-wide banner. A comment thread failing to
    ///   load is not a reason to tell the user their profile is broken.
    @discardableResult
    func getComments(achievementID: Int, limit: Int = 50) async -> RANetworkError? {
        let auth = buildAuthenticationString(username: authenticatedWebAPIUsername, key: authenticatedWebAPIKey)
        let url = URL(string: "https://retroachievements.org/API/API_GetComments.php?\(auth)&i=\(achievementID)&t=\(CommentTarget.achievement.rawValue)&c=\(limit)")

        switch await fetch(url, as: CommentsResult.self) {
        case .success(let decoded):
            self.commentsCache[achievementID] = decoded.results
            return nil
        case .failure(let error):
            return error.reportable
        }
    }

    // MARK: - Other users

    /// Key for the per-username caches. Usernames are case-insensitive on
    /// RetroAchievements, and arrive with different casing depending on which
    /// endpoint named them, so everything keys on the lowercased form.
    nonisolated static func userKey(_ username: String) -> String {
        username.lowercased()
    }

    /// One other user's profile.
    ///
    /// - Returns: the failure, if any, so a friend row or profile page can show
    ///   its own error without disturbing the app-wide banner.
    @discardableResult
    func getUserProfile(username: String) async -> RANetworkError? {
        let key = Self.userKey(username)
        // A screen full of rows all asking on appear should make one request.
        guard !inFlightUserProfiles.contains(key) else { return nil }
        inFlightUserProfiles.insert(key)
        defer { inFlightUserProfiles.remove(key) }

        let auth = buildAuthenticationString(username: authenticatedWebAPIUsername,
                                             key: authenticatedWebAPIKey)
        let url = URL(string: "https://retroachievements.org/API/API_GetUserProfile.php?\(auth)&u=\(username)")

        switch await fetch(url, as: Profile.self) {
        case .success(let decoded):
            self.otherProfileCache[key] = decoded
            return nil
        case .failure(let error):
            return error.reportable
        }
    }

    /// Everything the other-user profile page shows, fetched concurrently.
    ///
    /// Four requests per user, so it runs when a profile is opened rather than
    /// for every row of a friends list — the API rate-limits hard enough that a
    /// list of thirty friends eagerly loading four calls each would trip it.
    @discardableResult
    func getUserOverview(username: String) async -> RANetworkError? {
        let key = Self.userKey(username)
        let auth = buildAuthenticationString(username: authenticatedWebAPIUsername,
                                             key: authenticatedWebAPIKey)
        let encoded = username

        async let profile = fetch(
            URL(string: "https://retroachievements.org/API/API_GetUserProfile.php?\(auth)&u=\(encoded)"),
            as: Profile.self)
        async let awards = fetch(
            URL(string: "https://retroachievements.org/API/API_GetUserAwards.php?\(auth)&u=\(encoded)"),
            as: Awards.self)
        async let recentGames = fetch(
            URL(string: "https://retroachievements.org/API/API_GetUserRecentlyPlayedGames.php?\(auth)&u=\(encoded)&c=25"),
            as: [RecentGame].self)
        async let recentAchievements = fetch(
            URL(string: "https://retroachievements.org/API/API_GetUserRecentAchievements.php?\(auth)&u=\(encoded)&m=\(Self.otherUserRecentWindowMinutes)"),
            as: [RecentAchievement].self)

        var failure: RANetworkError?

        switch await profile {
        case .success(let decoded): self.otherProfileCache[key] = decoded
        // The profile is the one request this page cannot do without, so its
        // failure is the one worth reporting even if another also failed.
        case .failure(let error): failure = error.reportable
        }
        switch await awards {
        case .success(let decoded): self.otherAwardsCache[key] = decoded
        case .failure(let error): failure = failure ?? error.reportable
        }
        switch await recentGames {
        case .success(let decoded): self.otherRecentGamesCache[key] = decoded
        case .failure(let error): failure = failure ?? error.reportable
        }
        switch await recentAchievements {
        case .success(let decoded): self.otherRecentAchievementsCache[key] = decoded
        case .failure(let error): failure = failure ?? error.reportable
        }

        return failure
    }

    /// Thirty days. The signed-in user's deck searches for a window that keeps
    /// the response under the API's 500-row cap (see getUserRecentAchievements);
    /// a visitor's page shows a short recent slice, where the cap cannot bite.
    static let otherUserRecentWindowMinutes = 43_200

    /// One game, as another user has played it.
    ///
    /// GetGameInfoAndUserProgress takes the username, so the achievements come
    /// back carrying *their* unlock dates — which is what makes a visitor's
    /// game page show their progress rather than yours.
    @discardableResult
    func getGameSummary(gameID: Int, username: String) async -> RANetworkError? {
        let key = Self.userKey(username)
        let auth = buildAuthenticationString(username: authenticatedWebAPIUsername,
                                             key: authenticatedWebAPIKey)
        let url = URL(string: "https://retroachievements.org/API/API_GetGameInfoAndUserProgress.php?\(auth)&g=\(gameID)&u=\(username)&a=1")

        switch await fetch(url, as: GameSummary.self) {
        case .success(let decoded):
            self.otherGameSummaryCache[key, default: [:]][decoded.id] = decoded
            // Unlock shares are a property of the game, not of whose progress
            // was asked for, so a visit feeds the rarity index like any other
            // fetch.
            indexRarities(from: decoded)
            return nil
        case .failure(let error):
            return error.reportable
        }
    }

    // MARK: - Friends

    /// The signed-in user's follow list.
    @discardableResult
    func getFollowedUsers() async -> RANetworkError? {
        let auth = buildAuthenticationString(username: authenticatedWebAPIUsername,
                                             key: authenticatedWebAPIKey)
        let url = URL(string: "https://retroachievements.org/API/API_GetUsersIFollow.php?\(auth)&c=500")

        switch await fetch(url, as: FollowedUsersResult.self) {
        case .success(let decoded):
            self.followedUsers = decoded.results
            self.followedUsersLoaded = true
            return nil
        case .failure(let error):
            return error.reportable
        }
    }

    func loadPinnedUsernames() {
        pinnedUsernames = store.load(.pinnedUsers, as: [String].self) ?? []
    }

    /// - Returns: false when the name is already pinned or is the signed-in
    ///   user, so the caller can say why nothing happened.
    @discardableResult
    func pinUser(_ username: String) -> Bool {
        let trimmed = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        guard Self.userKey(trimmed) != Self.userKey(authenticatedWebAPIUsername) else { return false }
        guard !pinnedUsernames.contains(where: { Self.userKey($0) == Self.userKey(trimmed) })
        else { return false }

        pinnedUsernames.append(trimmed)
        _ = store.save(pinnedUsernames, to: .pinnedUsers)
        return true
    }

    func unpinUser(_ username: String) {
        pinnedUsernames.removeAll { Self.userKey($0) == Self.userKey(username) }
        _ = store.save(pinnedUsernames, to: .pinnedUsers)
    }

    func isPinned(_ username: String) -> Bool {
        pinnedUsernames.contains { Self.userKey($0) == Self.userKey(username) }
    }

    // MARK: - Achievement of the Week

    @discardableResult
    func getAchievementOfTheWeek() async -> RANetworkError? {
        let auth = buildAuthenticationString(username: authenticatedWebAPIUsername,
                                             key: authenticatedWebAPIKey)
        let url = URL(string: "https://retroachievements.org/API/API_GetAchievementOfTheWeek.php?\(auth)")

        switch await fetch(url, as: AchievementOfTheWeek.self) {
        case .success(let decoded):
            self.achievementOfTheWeek = decoded
            return nil
        case .failure(let error):
            return error.reportable
        }
    }

    // MARK: - New sets and revisions

    /// The new-sets feed: completed claims (work that landed) and active ones
    /// (work under way).
    ///
    /// Two requests, run together. Neither records into `lastError` — the feed
    /// is one tab of the app, and a claims outage is no reason to tell the
    /// reader their profile is broken.
    @discardableResult
    func getSetClaims() async -> RANetworkError? {
        let auth = buildAuthenticationString(username: authenticatedWebAPIUsername,
                                             key: authenticatedWebAPIKey)

        // k=1: completed. Dropped (2) and expired (3) claims are not news —
        // they are sets that never shipped.
        async let completed = fetch(
            URL(string: "https://retroachievements.org/API/API_GetClaims.php?\(auth)&k=1"),
            as: [SetClaim].self)
        async let active = fetch(
            URL(string: "https://retroachievements.org/API/API_GetActiveClaims.php?\(auth)"),
            as: [SetClaim].self)

        var failure: RANetworkError?

        switch await completed {
        case .success(let decoded): self.completedSetClaims = decoded.asFeed()
        case .failure(let error): failure = error.reportable
        }
        switch await active {
        case .success(let decoded): self.activeSetClaims = decoded.asFeed()
        case .failure(let error): failure = failure ?? error.reportable
        }

        // Loaded means "we have something to show", so a half-failure still
        // counts and the tab does not sit on a spinner.
        self.setClaimsLoaded = !completedSetClaims.isEmpty || !activeSetClaims.isEmpty
        return failure
    }

    @discardableResult
    func getGameConsoles(ignoringCache: Bool = false) async -> RANetworkError? {
        // Console list shares the game list's TTL — it was previously cached
        // forever, so a newly supported console never appeared until the user
        // manually hit "Refresh Game List".
        if !ignoringCache,
           let cached = store.load(.consoleList, as: [Console].self, ttl: GameListStore.gameListTTL) {
            self.consolesCache = Consoles(consoles: cached)
            return nil
        }

        let auth = buildAuthenticationString(username: authenticatedWebAPIUsername, key: authenticatedWebAPIKey)
        let url = URL(string: "https://retroachievements.org/API/API_GetConsoleIDs.php?\(auth)")
        switch await fetch(url, as: [Console].self) {
        case .success(let decoded):
            self.consolesCache = Consoles(consoles: decoded)
            store.save(decoded, to: .consoleList)
            return nil
        case .failure(let error):
            record(error)
            return error
        }
    }

    // MARK: - Formatting Helpers
    func buildUserStatusMessage() -> String {
        guard let profile = self.profile else { return "Loading Profile..." }
        
        // Use userRecentlyPlayedGames to find the current/last game.
        // This array is small and fetched in the core login block.
        guard let lastPlayedGame = self.userRecentlyPlayedGames.first(where: { $0.id == profile.lastGameID }) else {
            return "Offline"
        }
        
        guard let lastPlayedDate = Self.statusDateFormatter.date(from: lastPlayedGame.lastPlayed) else {
            return "Offline"
        }
        
        // If played within last 5 minutes, assume "Playing", else "Last Seen"
        if abs(lastPlayedDate.timeIntervalSinceNow) > 300 {
            let relative = Self.relativeFormatter.localizedString(for: lastPlayedDate, relativeTo: Date.now)
            return "[Last Seen Playing '\(lastPlayedGame.title)' (\(lastPlayedGame.consoleName)) - \(relative)]"
        } else {
            return "[Playing: '\(lastPlayedGame.title)' | Game Status: \(profile.richPresenceMsg ?? "Unknown")]"
        }
    }

    /// Collapses a user's awards to the single highest tier per game.
    ///
    /// A game the user mastered also carries a "Game Beaten" award; only the
    /// mastery should be shown.
    ///
    /// Site awards are passed through untouched. The previous implementation
    /// grouped by `AwardData` (the game ID), which is `nil` for *every* site
    /// award — so all of them landed in one group and were then deleted
    /// wholesale. That went unnoticed because AwardsView read site awards from
    /// the unfiltered array.
    func filterHighestAwardType(awards: [VisibleUserAward]) -> [VisibleUserAward] {
        var highestPerGame: [Int: VisibleUserAward] = [:]
        var passthrough: [VisibleUserAward] = []

        for award in awards {
            guard let gameID = award.id, award.consoleID != nil else {
                passthrough.append(award)
                continue
            }

            guard let existing = highestPerGame[gameID] else {
                highestPerGame[gameID] = award
                continue
            }

            // Ranking by AwardTier also resolves the hardcore/softcore duplicate
            // of the same award type, which the old string comparison did not.
            if AwardTier(award: award) > AwardTier(award: existing) {
                highestPerGame[gameID] = award
            }
        }

        // Preserve the API's original ordering rather than the dictionary's.
        let kept = Set(highestPerGame.values.map(\.awardIdentity))
        return awards.filter { award in
            award.id == nil || award.consoleID == nil || kept.contains(award.awardIdentity)
        }
    }
}
