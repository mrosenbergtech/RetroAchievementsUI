//
//  SearchView.swift
//  RetroAchievementsUI
//
//  Created by Michael Rosenberg on 6/7/24.
//
//  Catalogue search results. Content only: this lives inside BrowseView,
//  which owns the navigation stack and the search field — searching and
//  browsing by console are the same job, so they share one tab.

import SwiftUI

struct SearchResultsView: View {
    @EnvironmentObject var network: Network
    @Environment(\.selectedGameID) var selectedGameID: Binding<GameSheetItem?>
    @Binding var hardcoreMode: Bool
    @Binding var showUnofficial: Bool

    /// Supplied by BrowseView's search field.
    let searchQuery: String

    /// The catalogue runs to tens of thousands of games. Showing all of them
    /// for an empty query meant building a vast array on every render for a
    /// list nobody scrolls; an empty query now shows a prompt instead.
    private var searchResults: [GameListGame] {
        let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else { return [] }

        var matches = network.gameList.filter {
            $0.title.localizedCaseInsensitiveContains(trimmed)
        }
        if !showUnofficial {
            matches = matches.filter { !$0.title.starts(with: "~") }
        }

        // Prefix matches first — searching "mario" should surface "Mario Kart"
        // before "Dr. Mario". Titles are lowercased once each, not once per
        // comparison: a short query matches thousands.
        let needle = trimmed.lowercased()
        return matches
            .map { game -> (game: GameListGame, title: String, isPrefix: Bool) in
                let title = game.title.lowercased()
                return (game, title, title.hasPrefix(needle))
            }
            .sorted { a, b in
                if a.isPrefix != b.isPrefix { return a.isPrefix }
                return a.title < b.title
            }
            .map(\.game)
    }

    private var isCatalogueReady: Bool { !network.gameList.isEmpty }

    var body: some View {
        // Once per render: this filters and sorts the whole catalogue on the
        // main thread, and three reads of it made typing stutter.
        let matches = searchResults

        Group {
            if !isCatalogueReady {
                if let error = network.gameListError {
                    RAErrorView(error: error,
                                retry: { await network.loadGameListIfNeeded() })
                } else {
                    syncing
                }
            } else if matches.isEmpty {
                ContentUnavailableView.search(text: searchQuery)
            } else {
                results(matches)
            }
        }
        .background(Color.raSurface)
    }

    // MARK: - States

    private func results(_ matches: [GameListGame]) -> some View {
        // A List (not a ScrollView) so cells are recycled — result sets can run
        // to thousands of rows.
        List {
            Section {
                ForEach(matches) { game in
                    Button {
                        selectedGameID.wrappedValue = GameSheetItem(id: game.id)
                    } label: {
                        ConsoleGameDetailView(gameListGame: game,
                                              hardcoreMode: $hardcoreMode,
                                              showConsoleName: true)
                    }
                    .buttonStyle(RowPressStyle())
                    .listRowBackground(Color.raSurfaceRaised)
                }
            } header: {
                Text("\(matches.count) result\(matches.count == 1 ? "" : "s")")
                    .font(.raStatSmall)
                    .foregroundStyle(Color.raTextTertiary)
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .duoListMargin()
    }

    private var syncing: some View {
        VStack(spacing: 16) {
            ProgressView().controlSize(.large)
            VStack(spacing: 4) {
                Text("Building the game library…")
                    .font(.raBody)
                    .foregroundStyle(Color.raTextPrimary)
                if network.isFetchingFullGameList {
                    Text("\(Int(network.syncProgressPercentage))%")
                        .font(.raStatSmall)
                        .foregroundStyle(Color.raTextTertiary)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

#Preview {
    @Previewable @State var hardcoreMode: Bool = true
    @Previewable @State var showUnofficial: Bool = false

    let network = Network()
    Task {
        await network.authenticateCredentials(webAPIUsername: debugWebAPIUsername, webAPIKey: debugWebAPIKey)
    }

    return SearchResultsView(hardcoreMode: $hardcoreMode,
                             showUnofficial: $showUnofficial,
                             searchQuery: "mario")
        .environmentObject(network)
}
