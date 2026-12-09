//
//  DuoShotsUITests.swift
//  RetroAchievementsUIDuoShots
//
//  App Store screenshots for the iPhone Duo, taken in Xcode Cloud. Not a
//  check: a capture aid. This Mac's Xcode has no Duo simulator, so the
//  "Duo Screenshots" workflow runs this test on Xcode Cloud's iPhone Duo
//  simulator (scheme RetroAchievementsUIDuoShots), and the attachments come
//  back in the run's result bundle.
//
//  Skipped on every other device. Every screen the device reports is
//  photographed, because nothing a test can call folds or unfolds the Duo:
//  App Store Connect takes 1398 x 2034 for the outer display.
//
//  The app signs in with `-shots-login` (Debug builds only), from the
//  credentials the workflow's secret variables write into
//  DebugCredentials.swift. Nothing here holds a credential.
//

import XCTest

final class DuoShotsUITests: XCTestCase {
    /// Page name, launch arguments, seconds to settle.
    private static let pages: [(String, [String], UInt32)] = [
        ("1-library", ["-shots.tab", "1"], 20),
        ("2-unlocks", ["-shots.tab", "2", "-shots.game", "10003"], 24),
        ("3-friends", ["-shots.tab", "5"], 20),
    ]

    /// On every launch. The store set is dark, and the Duo simulator ignores
    /// `XCUIDevice.appearance`, so the app's own Appearance setting is forced.
    /// The pinned player is the one on the live iPhone page.
    private static let common = ["-shots-login", "-appearance", "dark",
                                 "-shots.pin", "SamuraiGoroh"]

    override func setUp() {
        continueAfterFailure = true
    }

    func testPhotographTheStorePages() throws {
        let device = ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] ?? ""
        guard device.contains("Duo") else {
            throw XCTSkip("Duo screenshots only (this is \(device.isEmpty ? "not a simulator" : device))")
        }

        // Warm once: the first launch signs in and syncs, and would photograph
        // the loading skeleton.
        let warm = XCUIApplication()
        warm.launchArguments += Self.common
        warm.launch()
        sleep(30)
        warm.terminate()

        for (name, arguments, settle) in Self.pages {
            let app = XCUIApplication()
            app.launchArguments += Self.common + arguments
            app.launch()
            sleep(settle)
            for (index, screen) in XCUIScreen.screens.enumerated() {
                let shot = XCTAttachment(screenshot: screen.screenshot())
                shot.name = "\(name)-screen\(index)"
                shot.lifetime = .keepAlways
                add(shot)
            }
            app.terminate()
        }
    }
}
