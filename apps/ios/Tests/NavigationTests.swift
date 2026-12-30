import Foundation
import XCTest

final class NavigationTests: XCTestCase {
    private enum FixtureFailure: Error { case unverifiedStudy }

    @MainActor
    func testUnauthenticatedDestinationsRemainReachable() throws {
        let app = try signedOutApp()
        for title in ["Listen", "Library", "Playlists", "Downloads", "Search", "Listen"] {
            let nativeTab = app.tabBars.buttons[title].firstMatch
            let tab = nativeTab.exists ? nativeTab : app.buttons[title].firstMatch
            XCTAssertTrue(tab.waitForExistence(timeout: 5), "Missing native destination: \(title)")
            guard tab.isHittable else { return XCTFail("Inaccessible tab: \(title)") }
            tab.tap()
            let screen = app.staticTexts["music.start.\(title.lowercased())"]
            XCTAssertTrue(screen.waitForExistence(timeout: 5), "Missing empty state: \(title)")
            XCTAssertTrue(app.buttons["settings.open"].isEnabled)
            assertNoAccountControls(in: app)
        }
        XCTAssertFalse(app.staticTexts["Secure account storage is unavailable."].exists)
        capture("01-onboarding", app: app)

        app.buttons["settings.open"].tap()
        let link = app.descendants(matching: .any)["settings.services"].firstMatch
        XCTAssertTrue(link.waitForExistence(timeout: 5))
        assertNoAccountControls(in: app)
        link.tap()
        XCTAssertTrue(app.navigationBars["Connected Services"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["plex.connect"].isHittable)
        XCTAssertTrue(app.descendants(matching: .any)["plex.disconnected"].firstMatch.exists)
        XCTAssertFalse(app.buttons["plex.disconnect"].exists)
        // This isolated DEBUG model rejects sign-in before any browser or service request.
        app.buttons["plex.connect"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["services.error"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["plex.connect"].label.contains("Reconnect"))
        XCTAssertFalse(app.buttons["plex.openBrowser"].exists)
        recordControls("services-recovery", app: app, identifiers: ["services.error", "plex.connect", "plex.openBrowser"])
        app.buttons["services.done"].tap()
        XCTAssertTrue(app.buttons["music.start.services"].waitForExistence(timeout: 5))
        assertNoAccountControls(in: app)
    }

    @MainActor
    func testConnectedServicesShortcutKeepsSettingsOpenAcrossLibraryChanges() throws {
        let app = try signedOutApp()
        let shortcut = app.buttons["music.start.services"]
        XCTAssertTrue(shortcut.waitForExistence(timeout: 5))
        reveal(shortcut, in: app)
        shortcut.tap()
        XCTAssertTrue(app.navigationBars["Connected Services"].waitForExistence(timeout: 5))
        let select = app.buttons["services.device.select"]
        reveal(select, in: app)
        XCTAssertTrue(select.isHittable)
        select.tap()
        let selected = app.descendants(matching: .any)["services.device.active"].firstMatch
        XCTAssertTrue(selected.waitForExistence(timeout: 10), "Selecting the device library must leave Settings open.")
        XCTAssertTrue(app.buttons["services.done"].isHittable)
        app.buttons["services.done"].tap()
        let hero = app.descendants(matching: .any)["library.device.hero"].firstMatch
        XCTAssertTrue(hero.waitForExistence(timeout: 10), "The native device library should be ready.")
        assertNoAccountControls(in: app)
        XCTAssertTrue(app.buttons["library.device.import.add"].exists)
    }

    @MainActor
    func testConnectionChecksCanBeReviewedWithoutStartingSignIn() throws {
        let app = try signedOutApp()
        let link = app.buttons["music.start.services"]
        XCTAssertTrue(link.waitForExistence(timeout: 5))
        reveal(link, in: app)
        link.tap()
        XCTAssertTrue(app.navigationBars["Connected Services"].waitForExistence(timeout: 5))
        let checks = app.descendants(matching: .any)["services.checks"].firstMatch
        reveal(checks, in: app)
        XCTAssertTrue(checks.isHittable)
        checks.tap()
        let empty = app.staticTexts["services.checks.empty"]
        XCTAssertTrue(empty.waitForExistence(timeout: 5))
        let refresh = app.buttons["services.checks.refresh"]
        reveal(refresh, in: app)
        XCTAssertTrue(refresh.isHittable)
        refresh.tap()
        XCTAssertTrue(empty.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["services.checks.clear"].exists)
        XCTAssertFalse(app.buttons["plex.openBrowser"].exists)
        app.buttons["services.done"].tap()
        XCTAssertTrue(link.waitForExistence(timeout: 5))
        assertNoAccountControls(in: app)
    }

    @MainActor
    func testArtworkSettingsStayIndependentAndSurviveReopeningTheSheet() throws {
        let app = try signedOutApp()
        let open = app.buttons["settings.open"]
        let done = app.buttons["settings.done"]
        let colours = app.switches["settings.appearance.colors"].firstMatch
        let animation = app.switches["settings.appearance.motion"].firstMatch
        func check(_ toggle: XCUIElement, _ enabled: Bool) {
            reveal(toggle, in: app)
            XCTAssertTrue(toggle.isHittable)
            let state = NSPredicate(format: "value == %@", enabled ? "1" : "0")
            let changed = XCTNSPredicateExpectation(predicate: state, object: toggle)
            XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 3), .completed)
        }

        XCTAssertTrue(open.waitForExistence(timeout: 5))
        open.tap()
        XCTAssertTrue(done.waitForExistence(timeout: 5))
        assertNoAccountControls(in: app)
        check(colours, true)
        check(animation, true)
        colours.tap()
        check(colours, false)
        check(animation, true)
        animation.tap()
        check(animation, false)
        done.tap()
        XCTAssertTrue(done.waitForNonExistence(timeout: 5))
        open.tap()
        XCTAssertTrue(done.waitForExistence(timeout: 5))
        check(colours, false)
        check(animation, false)
        colours.tap()
        check(colours, true)
        check(animation, false)
        recordControls("appearance", app: app, identifiers: ["settings.appearance.colors", "settings.appearance.motion"])
        done.tap()
        XCTAssertTrue(app.buttons["music.start.services"].waitForExistence(timeout: 5))
        assertNoAccountControls(in: app)
    }

    @MainActor
    func testInlineMusicLabelsUseIndependentPreferencesAndPrivateDefaults() throws {
        let app = try signedOutApp()
        let open = app.buttons["settings.open"]
        let done = app.buttons["settings.done"]
        let controls = ["explicit", "quality", "codec"]
        func assertLabels(_ expected: [Bool], changing: Bool = false) {
            for (name, enabled) in zip(controls, expected) {
                let control = app.switches["settings.labels.\(name)"].firstMatch
                reveal(control, in: app)
                XCTAssertTrue(control.isHittable)
                XCTAssertEqual(control.value as? String, enabled ? "1" : "0")
                if changing { control.tap() }
            }
        }
        XCTAssertTrue(open.waitForExistence(timeout: 5))
        open.tap()
        XCTAssertTrue(done.waitForExistence(timeout: 5))
        assertLabels([true, false, false], changing: true)
        assertNoAccountControls(in: app)
        done.tap()
        XCTAssertTrue(done.waitForNonExistence(timeout: 5))
        open.tap()
        XCTAssertTrue(done.waitForExistence(timeout: 5))
        assertLabels([false, true, true])
        recordControls("labels", app: app, identifiers: controls.map { "settings.labels.\($0)" })
        done.tap()
        XCTAssertTrue(done.waitForNonExistence(timeout: 5))
        assertNoAccountControls(in: app)
    }

    @MainActor
    private func signedOutApp() throws -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--signed-out-study"]
        app.launch()
        guard app.staticTexts["signedout.study.banner"].waitForExistence(timeout: 15) else {
            XCTFail("The isolated signed-out DEBUG configuration is required.")
            throw FixtureFailure.unverifiedStudy
        }
        return app
    }

    @MainActor
    private func assertNoAccountControls(in app: XCUIApplication) {
        for identifier in ["plex.connect", "plex.switchProfile", "plex.openBrowser", "plex.disconnect",
                           "home.profiles", "home.profiles.reload", "home.profile.pin", "home.profile.unlock",
                           "home.profiles.signout", "plex.refresh", "plex.retryDisconnect", "services.error", "services.checks"] {
            XCTAssertFalse(app.descendants(matching: .any)[identifier].firstMatch.exists,
                           "Account controls belong only in Settings → Connected Services: \(identifier)")
        }
    }

    @MainActor
    private func requireDesignStudy(_ app: XCUIApplication) throws {
        guard app.staticTexts["design.study.banner"].waitForExistence(timeout: 20) else {
            XCTFail("Only synthetic study content can be used for these interactions and attachments.")
            throw FixtureFailure.unverifiedStudy
        }
    }

    @MainActor
    func testListenInspectsAndQueuesTheDownloadedDailySelection() throws {
        let app = try studyApp(destination: "listen")
        XCTAssertTrue(app.buttons["player.open"].waitForExistence(timeout: 20))
        let more = app.buttons["listen.daily.more"]
        XCTAssertTrue(more.waitForExistence(timeout: 10))
        reveal(more, in: app)
        more.tap()
        let why = app.buttons["Why these songs?"]
        XCTAssertTrue(why.waitForExistence(timeout: 5))
        why.tap()
        let close = app.buttons["Close explanation"]
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        reveal(close, in: app)
        close.tap()
        let toggle = app.switches["listen.daily.downloads"].firstMatch
        reveal(toggle, in: app)
        XCTAssertTrue(toggle.isHittable)
        toggle.tap()

        let card = app.buttons.matching(identifier: "listen.daily.song").firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        XCTAssertFalse((card.value as? String ?? "").isEmpty, "Each pick needs a real reason.")
        assertNoAccountControls(in: app)
        recordControls("daily-offline", app: app, identifiers: ["listen.daily.more", "listen.daily.play",
                                                               "listen.daily.downloads", "listen.daily.song"])
        reveal(more, in: app, upwards: false)
        more.tap()
        XCTAssertTrue(app.buttons["Add to playlist"].waitForExistence(timeout: 5))
        app.buttons["Add to playlist"].tap()
        XCTAssertTrue(app.navigationBars["Add to playlist"].waitForExistence(timeout: 5))
        let preview = app.descendants(matching: .any).matching(
            NSPredicate(format: "label CONTAINS %@", "Review 6 tracks in order")).firstMatch
        XCTAssertTrue(preview.waitForExistence(timeout: 5), "Nine downloads minus three queued songs.")
        app.navigationBars["Add to playlist"].buttons["Cancel"].tap()

        let play = app.buttons["listen.daily.play"]
        XCTAssertTrue(play.waitForExistence(timeout: 5))
        play.tap()
        XCTAssertTrue(app.buttons["Replace and play"].waitForExistence(timeout: 5))
        app.buttons["Add to queue"].tap()
        XCTAssertTrue(app.staticTexts["listen.daily.feedback"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["listen.daily.empty"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["listen.daily.song"].firstMatch.exists)
        XCTAssertTrue(app.buttons["player.open"].exists)
        recordControls("daily-queued", app: app, identifiers: ["listen.daily.feedback", "listen.daily.empty", "player.open"])
    }

    @MainActor
    func testDesignStudyLibraryPlayerAndOfflineNavigation() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--design-study"]
        app.launch()
        try requireDesignStudy(app)
        XCTAssertTrue(app.buttons["player.open"].waitForExistence(timeout: 20))
        XCTAssertTrue(app.staticTexts["design.study.banner"].exists)
        capture("02-listen", app: app)

        app.tabBars.buttons["Library"].tap()
        XCTAssertTrue(app.buttons["Show list"].waitForExistence(timeout: 5))
        capture("03-library", app: app)
        app.buttons["Show list"].tap()
        XCTAssertTrue(app.buttons["Show grid"].exists)

        app.tabBars.buttons["Downloads"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["offline.header"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.otherElements["offline.empty"].exists)
        capture("04-offline", app: app)

        app.buttons["player.open"].tap()
        XCTAssertTrue(app.navigationBars["Now Playing"].waitForExistence(timeout: 5))
        capture("05-player", app: app)
        let queue = app.buttons["Queue"]
        if !queue.isHittable { app.scrollViews.firstMatch.swipeUp() }
        XCTAssertTrue(queue.isHittable)
        queue.tap()
        XCTAssertTrue(app.navigationBars["Queue"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Current queue"].exists)
        capture("06-queue", app: app)
        app.buttons["Done"].tap()

        app.buttons["Equalizer"].tap()
        XCTAssertTrue(app.navigationBars["Equalizer"].waitForExistence(timeout: 5))
        capture("07-equalizer", app: app)
    }

    @MainActor
    func testLargestTextKeepsOfflineAndPlayerControlsReachable() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--design-study", "--destination", "downloads", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        try requireDesignStudy(app)
        let heading = app.staticTexts["offline.header"]
        XCTAssertTrue(heading.waitForExistence(timeout: 20))
        XCTAssertGreaterThan(heading.frame.height, 70, "This check requires the largest accessibility text category.")
        capture("08-offline-largest-text", app: app)
        app.scrollViews.firstMatch.swipeUp()
        app.scrollViews.firstMatch.swipeUp()
        capture("09-offline-largest-text-scrolled", app: app)
        XCTAssertTrue(app.buttons["player.open"].isHittable)
        app.buttons["player.open"].tap()
        XCTAssertTrue(app.navigationBars["Now Playing"].waitForExistence(timeout: 5))
        capture("10-player-largest-text", app: app)
        let queue = app.buttons["Queue"]
        for _ in 0..<8 {
            if queue.isHittable { break }
            app.scrollViews.firstMatch.swipeUp()
        }
        XCTAssertTrue(queue.isHittable, "Queue must remain reachable with large text.")
        capture("11-player-largest-text-controls", app: app)
        queue.tap()
        XCTAssertTrue(app.navigationBars["Queue"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Done"].isHittable)
    }

    @MainActor
    func testVisualizerRendersBothResolutionsAndCanBeDisabled() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--design-study"]
        app.launch()
        try requireDesignStudy(app)
        XCTAssertTrue(app.buttons["player.open"].waitForExistence(timeout: 20))
        app.buttons["player.open"].tap()
        let open = app.buttons["visualizer.open"]
        for _ in 0..<5 {
            if open.isHittable { break }
            app.scrollViews.firstMatch.swipeUp()
        }
        XCTAssertTrue(open.isHittable)
        open.tap()
        XCTAssertTrue(app.navigationBars["Visualiser"].waitForExistence(timeout: 5))
        let quality = app.buttons["visualizer.quality"]
        XCTAssertTrue(quality.waitForExistence(timeout: 5))
        let resolution = app.descendants(matching: .any)["visualizer.renderResolution"].firstMatch
        for (option, pattern, captureName) in [
            ("Standard · Full HD", ".*1.?920.*1.?080.*", "12-visualizer-full-hd"),
            ("4K · Ultra HD", ".*3.?840.*2.?160.*", "13-visualizer-4k")
        ] {
            quality.tap()
            app.buttons[option].tap()
            let rendered = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND label MATCHES %@", pattern), object: resolution)
            XCTAssertEqual(XCTWaiter.wait(for: [rendered], timeout: 20), .completed, "No completed render at \(option)")
            capture(captureName, app: app)
        }
        quality.tap()
        app.buttons["Off"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["visualizer.off"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(resolution.exists)
    }

    @MainActor
    func testSearchCombinesMetadataInsideDownloadedMusic() throws {
        let app = try studyApp(destination: "search")
        let downloaded = app.switches["search.downloadedOnly"]
        XCTAssertTrue(downloaded.waitForExistence(timeout: 15))
        downloaded.tap()
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 10))
        search.tap()
        search.typeText("artist:“Study Ensemble 2” title:quiet year:2020-2026 genre:synthetic format:wav")
        let selected = app.buttons["Play The shape of a quiet morning, Study Ensemble 2"]
        XCTAssertTrue(selected.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["Play The shape of a quiet morning, Study Ensemble 1"].exists)
        XCTAssertFalse(app.buttons["Play First light, Study Ensemble 2"].exists)
        capture("search-downloaded-fields", app: app)
        selected.tap()
        let transport = app.buttons["player.transport"]
        XCTAssertTrue(transport.waitForExistence(timeout: 10))
        let playing = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "Pause"), object: transport)
        XCTAssertEqual(XCTWaiter.wait(for: [playing], timeout: 8), .completed)
    }

    @MainActor
    func testSongSearchKeepsWholeDownloadedAlbum() throws {
        let app = try studyApp(destination: "downloads")
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 15))
        search.tap()
        search.typeText("The shape of a quiet morning")
        let album = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Tidal geometry")).firstMatch
        XCTAssertTrue(album.waitForExistence(timeout: 10))
        album.tap()
        XCTAssertTrue(app.buttons["offline.collection.play"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["3 downloaded tracks"].exists,
                      "A matching song must open the whole available album, not a one-song search slice.")
        for title in ["First light", "The shape of a quiet morning", "Colour after midnight"] {
            let song = app.buttons["Play \(title), Study Ensemble 2"]
            reveal(song, in: app)
            XCTAssertTrue(song.isHittable, "The album is missing its available track: \(title)")
        }
        capture("20-search-keeps-whole-album", app: app)
    }

    @MainActor
    func testSongMixOpenedFromDownloadsCannotSwitchToStreaming() throws {
        let app = try studyApp(destination: "downloads")
        let tracks = app.buttons["Tracks"].firstMatch
        XCTAssertTrue(tracks.waitForExistence(timeout: 15))
        tracks.tap()
        let actions = app.buttons["Actions for First light"].firstMatch
        reveal(actions, in: app)
        XCTAssertTrue(actions.isHittable)
        actions.tap()
        let mix = app.buttons["track.songMix"].firstMatch
        XCTAssertTrue(mix.waitForExistence(timeout: 5))
        mix.tap()
        XCTAssertTrue(app.navigationBars["Song Mix"].waitForExistence(timeout: 5))
        let retained = app.descendants(matching: .any)["song.mix.downloadedOnly"].firstMatch
        XCTAssertTrue(retained.waitForExistence(timeout: 10))
        XCTAssertFalse(app.switches["listen.daily.downloads"].exists)
        XCTAssertTrue(app.buttons["listen.daily.song"].firstMatch.waitForExistence(timeout: 5))
        assertNoAccountControls(in: app)
        capture("song-mix-downloads", app: app)
        app.buttons["song.mix.done"].tap()
        XCTAssertTrue(app.navigationBars["Song Mix"].waitForNonExistence(timeout: 5))
    }

    @MainActor
    func testPlaylistCreationDuplicateChoicesAndCancel() throws {
        let app = try studyApp(destination: "downloads")
        let tracks = app.buttons["Tracks"].firstMatch
        XCTAssertTrue(tracks.waitForExistence(timeout: 15))
        tracks.tap()
        let title = "UI mix \(UUID().uuidString.prefix(8))"
        let cancelledTitle = "Cancelled \(UUID().uuidString.prefix(8))"

        openAddPlaylist(app)
        app.buttons["playlist.add.new"].tap()
        let name = app.textFields["playlist.add.name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText(cancelledTitle)
        app.buttons["Cancel"].tap()

        openAddPlaylist(app)
        app.buttons["playlist.add.new"].tap()
        let newName = app.textFields["playlist.add.name"]
        newName.tap()
        newName.typeText(title)
        let create = app.buttons["playlist.add.create"]
        reveal(create, in: app)
        XCTAssertTrue(create.isHittable)
        create.tap()
        let success = app.descendants(matching: .any)["playlist.add.success"].firstMatch
        XCTAssertTrue(success.waitForExistence(timeout: 10))
        XCTAssertTrue(success.label.contains("1 track added"))
        capture("21-playlist-created-from-song", app: app)
        app.buttons["Done"].tap()

        openAddPlaylist(app)
        let oneTrack = destination(named: title, in: app)
        XCTAssertTrue(oneTrack.waitForExistence(timeout: 10))
        XCTAssertFalse(destination(named: cancelledTitle, in: app).exists,
                       "After destinations have loaded, the cancelled draft must not exist.")
        XCTAssertTrue(oneTrack.label.contains("1 track"))
        oneTrack.tap()
        XCTAssertTrue(app.buttons["Skip existing"].waitForExistence(timeout: 5))
        app.buttons["Skip existing"].tap()
        XCTAssertTrue(success.waitForExistence(timeout: 10))
        XCTAssertTrue(success.label.contains("No tracks were added"))
        app.buttons["Done"].tap()

        openAddPlaylist(app)
        let unchanged = destination(named: title, in: app)
        XCTAssertTrue(unchanged.waitForExistence(timeout: 10))
        XCTAssertTrue(unchanged.label.contains("1 track"), "Skipping a duplicate must preserve the saved playlist count.")
        unchanged.tap()
        app.buttons["Add again"].tap()
        XCTAssertTrue(success.waitForExistence(timeout: 10))
        app.buttons["Done"].tap()

        openAddPlaylist(app)
        let duplicate = destination(named: title, in: app)
        XCTAssertTrue(duplicate.waitForExistence(timeout: 10))
        XCTAssertTrue(duplicate.label.contains("2 tracks"), "Adding again must retain a second occurrence.")
        capture("22-playlist-retains-duplicate", app: app)
        app.buttons["Cancel"].tap()
    }

    @MainActor
    func testInlineVisualizerCompletesBothBuffersAndReturnsToArtwork() throws {
        let app = try studyApp(destination: "listen")
        XCTAssertTrue(app.buttons["player.open"].waitForExistence(timeout: 15))
        app.buttons["player.open"].tap()
        let presentation = app.buttons["player.presentation"]
        XCTAssertTrue(presentation.waitForExistence(timeout: 5))
        presentation.tap()
        app.buttons["Visualizer"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["player.visualizer"].firstMatch.waitForExistence(timeout: 10))
        captureHierarchy("inline-before-quality-query", app: app)
        let quality = app.descendants(matching: .any)["player.visualizer.quality"].firstMatch
        guard quality.waitForExistence(timeout: 5) else {
            capture("inline-missing-quality-control", app: app)
            captureHierarchy("inline-missing-quality-hierarchy", app: app)
            XCTFail("The inline rendering-quality control is absent from the native accessibility hierarchy.")
            return
        }
        let resolution = app.descendants(matching: .any)["visualizer.renderResolution"].firstMatch
        for (option, pattern, name) in [
            ("Full HD · Lower power", ".*1.?920.*1.?080.*", "23-inline-full-hd"),
            ("4K · Higher power", ".*3.?840.*2.?160.*", "24-inline-4k")
        ] {
            reveal(quality, in: app)
            quality.tap()
            app.buttons[option].tap()
            let completed = XCTNSPredicateExpectation(
                predicate: NSPredicate(format: "exists == true AND label MATCHES %@", pattern), object: resolution)
            XCTAssertEqual(XCTWaiter.wait(for: [completed], timeout: 20), .completed,
                           "The inline player must report a completed buffer for \(option).")
            capture(name, app: app)
        }
        reveal(presentation, in: app, upwards: false)
        presentation.tap()
        app.buttons["Artwork"].tap()
        XCTAssertFalse(app.descendants(matching: .any)["player.visualizer"].firstMatch.exists)
        XCTAssertFalse(resolution.exists, "Old completed buffer status must leave with the visualizer.")
        capture("25-inline-return-to-artwork", app: app)
    }

    @MainActor
    func testEqualizerFaderDragAndSliderFallback() throws {
        let app = try studyApp(destination: "listen")
        XCTAssertTrue(app.buttons["player.open"].waitForExistence(timeout: 15))
        app.buttons["player.open"].tap()
        let equalizer = app.buttons["Equalizer"]
        reveal(equalizer, in: app)
        equalizer.tap()
        XCTAssertTrue(app.navigationBars["Equalizer"].waitForExistence(timeout: 5))
        let processing = app.staticTexts["equalizer.processingState"]
        XCTAssertTrue(processing.waitForExistence(timeout: 5))
        XCTAssertFalse(processing.label.isEmpty)
        let modes = app.segmentedControls["equalizer.mode"]
        let preset = app.buttons["equalizer.preset.choose"]
        func selectMode(_ name: String, upwards: Bool = false) {
            let option = modes.buttons[name]
            reveal(option, in: app, upwards: upwards)
            guard option.isHittable else { return XCTFail("Missing equalizer mode \(name)") }
            option.tap()
            XCTAssertTrue(option.isSelected)
        }
        func presetAction(_ name: String) {
            reveal(preset, in: app, upwards: false)
            guard preset.isHittable, preset.isEnabled else { return XCTFail("Preset menu unavailable") }
            preset.tap()
            let action = app.buttons[name].firstMatch
            guard action.waitForExistence(timeout: 5) else { return XCTFail("Missing preset action \(name)") }
            action.tap()
        }

        // The scene can reopen in Basic and a saved profile can have a locked group.
        reveal(preset, in: app)
        let savedPreset = try XCTUnwrap(preset.value as? String)
        presetAction("Flat")
        reveal(modes, in: app)
        XCTAssertTrue(modes.isHittable)
        let savedMode = modes.buttons["Basic"].isSelected ? "Basic" : "Full"
        defer {
            presetAction("Use saved output or default")
            XCTAssertEqual(preset.value as? String, savedPreset)
            selectMode(savedMode, upwards: true)
        }
        selectMode("Full", upwards: true)
        let reset = app.buttons["Reset 31 Hz gain"]
        reveal(reset, in: app)
        XCTAssertTrue(reset.isHittable)
        if reset.isEnabled { reset.tap() }
        let fader = app.sliders["equalizer.band.0"]
        reveal(fader, in: app, upwards: false)
        XCTAssertTrue(fader.isHittable)
        let baseline = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value MATCHES %@", "0[.,]0 decibels"), object: fader)
        XCTAssertEqual(XCTWaiter.wait(for: [baseline], timeout: 5), .completed,
                       "Start the touch check from zero gain, independent of persisted study settings.")
        XCTAssertGreaterThan(fader.frame.height, fader.frame.width,
                             "Vertical screen coordinates require a vertical slider accessibility frame.")
        guard fader.frame.height > fader.frame.width else { return }
        let before = try XCTUnwrap(fader.value as? String)
        fader.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 0.1, thenDragTo: fader.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)))
        let changed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value != %@", before), object: fader)
        XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 5), .completed,
                       "Dragging a vertical fader must change its real gain rather than scroll the page.")
        capture("26-equalizer-real-fader-touch", app: app)
        let alternate = app.buttons["Show sliders"]
        reveal(alternate, in: app, upwards: false)
        XCTAssertTrue(alternate.isHittable)
        alternate.tap()
        let slider = app.sliders["equalizer.band.0"]
        reveal(slider, in: app)
        XCTAssertTrue(slider.isHittable)
        let fallbackBefore = try XCTUnwrap(slider.value as? String)
        slider.adjust(toNormalizedSliderPosition: 0.1)
        let fallbackChanged = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value != %@", fallbackBefore), object: slider)
        XCTAssertEqual(XCTWaiter.wait(for: [fallbackChanged], timeout: 5), .completed,
                       "The accessible horizontal fallback must change the same real band gain.")
        capture("27-equalizer-horizontal-fallback", app: app)

        // Start from the same neutral bands. Bass and the adjacent 250 Hz band are
        // available at every supported rate, including an idle study with no rate yet.
        reveal(reset, in: app, upwards: false)
        reset.tap()
        XCTAssertEqual(slider.value as? String, before)
        selectMode("Basic")
        let bass = app.sliders["equalizer.zone.bass"]
        XCTAssertTrue(bass.waitForExistence(timeout: 5))
        reveal(bass, in: app)
        XCTAssertTrue(bass.isHittable)
        let neutral = try XCTUnwrap(bass.value as? String)
        bass.adjust(toNormalizedSliderPosition: 0.8)
        let shifted = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value != %@", neutral), object: bass)
        XCTAssertEqual(XCTWaiter.wait(for: [shifted], timeout: 5), .completed)
        let edited = try XCTUnwrap(bass.value as? String)

        selectMode("Full")
        XCTAssertTrue(slider.waitForExistence(timeout: 5))
        reveal(slider, in: app)
        let low = try XCTUnwrap(slider.value as? String)
        XCTAssertNotEqual(low, before)
        for index in 1...3 {
            let band = app.sliders["equalizer.band.\(index)"]
            reveal(band, in: app)
            XCTAssertTrue(band.isHittable)
            XCTAssertEqual(band.value as? String, index == 3 ? before : low,
                           "Bass must shift 31, 63 and 125 Hz together and leave 250 Hz unchanged.")
        }
        selectMode("Basic")
        XCTAssertTrue(bass.waitForExistence(timeout: 5))
        XCTAssertEqual(bass.value as? String, edited, "Switching modes must retain the edited average gain.")
    }

    @MainActor
    private func studyApp(destination: String) throws -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--design-study", "--destination", destination]
        app.launch()
        try requireDesignStudy(app)
        return app
    }

    @MainActor
    private func destination(named title: String, in app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Add to \(title),")).firstMatch
    }

    @MainActor
    private func openAddPlaylist(_ app: XCUIApplication) {
        let actions = app.buttons["Actions for First light"].firstMatch
        reveal(actions, in: app, upwards: false)
        XCTAssertTrue(actions.isHittable)
        actions.tap()
        XCTAssertTrue(app.buttons["Add to playlist"].waitForExistence(timeout: 5))
        app.buttons["Add to playlist"].tap()
        XCTAssertTrue(app.navigationBars["Add to playlist"].waitForExistence(timeout: 5))
    }

    @MainActor
    private func reveal(_ element: XCUIElement, in app: XCUIApplication, upwards: Bool = true) {
        for _ in 0..<8 {
            if element.isHittable { return }
            let scroller = (app.scrollViews.allElementsBoundByIndex
                + app.collectionViews.allElementsBoundByIndex
                + app.tables.allElementsBoundByIndex).first { $0.isHittable }
            guard let scroller else { return }
            if upwards { scroller.swipeUp() }
            else { scroller.swipeDown() }
        }
    }

    /// Record a fixed allowlist of synthetic interaction states, never field values or listening data.
    @MainActor
    private func recordControls(_ phase: String, app: XCUIApplication, identifiers: [String]) {
        let controls = identifiers.map { id -> [String: Any] in
            let control = app.descendants(matching: .any)[id].firstMatch
            let exists = control.exists
            return ["id": id, "exists": exists, "enabled": exists && control.isEnabled,
                    "hittable": exists && control.isHittable]
        }
        let report: [String: Any] = ["schema": 1, "phase": phase, "fixture": "synthetic", "controls": controls]
        guard let data = try? JSONSerialization.data(withJSONObject: report, options: [.sortedKeys]) else {
            return XCTFail("Could not serialize the study controls.")
        }
        let attachment = XCTAttachment(string: String(decoding: data, as: UTF8.self))
        attachment.name = "\(phase).json"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor
    private func captureHierarchy(_ name: String, app: XCUIApplication) {
        let attachment = XCTAttachment(string: app.debugDescription)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor
    private func capture(_ name: String, app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
