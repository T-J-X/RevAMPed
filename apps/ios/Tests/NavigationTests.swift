import XCTest

final class NavigationTests: XCTestCase {
    @MainActor
    func testUnauthenticatedDestinationsRemainReachable() throws {
        let app = XCUIApplication()
        app.launch()
        XCTAssertTrue(app.buttons["plex.connect"].waitForExistence(timeout: 15))
        for title in ["Library", "Playlists", "Downloads", "Listen"] {
            let tab = app.tabBars.buttons[title]
            XCTAssertTrue(tab.waitForExistence(timeout: 5), "Missing native destination: \(title)")
            tab.tap()
            XCTAssertTrue(tab.isSelected, "Destination did not stay selected: \(title)")
        }
        XCTAssertTrue(app.buttons["plex.connect"].exists)
        XCTAssertFalse(app.staticTexts["Secure account storage is unavailable."].exists)
        capture("01-onboarding", app: app)
    }

    @MainActor
    func testDesignStudyLibraryPlayerAndOfflineNavigation() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--design-study"]
        app.launch()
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
            ("Full HD · Lower power", ".*1.?920.*1.?080.*", "12-visualizer-full-hd"),
            ("4K · Higher power", ".*3.?840.*2.?160.*", "13-visualizer-4k")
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
    func testSongSearchKeepsWholeDownloadedAlbum() throws {
        let app = studyApp(destination: "downloads")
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
    func testPlaylistCreationDuplicateChoicesAndCancel() throws {
        let app = studyApp(destination: "downloads")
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
        let app = studyApp(destination: "listen")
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
        let app = studyApp(destination: "listen")
        XCTAssertTrue(app.buttons["player.open"].waitForExistence(timeout: 15))
        app.buttons["player.open"].tap()
        let equalizer = app.buttons["Equalizer"]
        reveal(equalizer, in: app)
        equalizer.tap()
        XCTAssertTrue(app.navigationBars["Equalizer"].waitForExistence(timeout: 5))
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
    }

    @MainActor
    private func studyApp(destination: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--design-study", "--destination", destination]
        app.launch()
        XCTAssertTrue(app.staticTexts["design.study.banner"].waitForExistence(timeout: 20))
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
