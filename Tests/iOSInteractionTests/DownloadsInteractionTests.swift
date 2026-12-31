import XCTest

@MainActor
final class DownloadsInteractionTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() async throws {
        try await super.setUp()
        continueAfterFailure = false
        app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.PresentationHost")
        app.launchArguments = ["--downloads-interaction-fixture"]
        app.launch()
    }

    override func tearDown() async throws {
        if app.state == .runningForeground {
            let attachment = XCTAttachment(screenshot: app.screenshot())
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        app.terminate()
        app = nil
        try await super.tearDown()
    }

    func testHorizontalPageHeadersMatchHomeGeometry() throws {
        app.terminate()
        app.launchArguments = ["--home-hero-fixture", "--hero-native-chrome", "--hero-header-audio"]
        app.launch()
        let homeProfile = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Settings for ")).firstMatch
        XCTAssertTrue(homeProfile.waitForExistence(timeout: 10))
        let reference = homeProfile.frame
        guard reference.midX > app.frame.width / 2 else {
            throw XCTSkip("This comparison requires a horizontal iPhone toolbar.")
        }
        XCTAssertEqual(reference.width, 44, accuracy: 1)
        XCTAssertEqual(app.frame.maxX - reference.maxX, 20, accuracy: 2)
        let mute = app.buttons["trailer-mute"]
        XCTAssertTrue(mute.exists)
        XCTAssertEqual(mute.frame.width, reference.width, accuracy: 1)
        XCTAssertEqual(mute.frame.height, reference.height, accuracy: 1)
        XCTAssertEqual(mute.frame.midY, reference.midY, accuracy: 1)
        XCTAssertEqual(reference.minX - mute.frame.maxX, 12, accuracy: 1)
        let homeImage = XCTAttachment(screenshot: app.screenshot())
        homeImage.name = "page-header-Home"
        homeImage.lifetime = .keepAlways
        add(homeImage)
        for (name, arguments, identifier) in [
            ("Music", ["--music-landing-fixture"], "music-settings-avatar"),
            ("Search", ["--search-keyboard-fixture"], "search-settings-avatar"),
            ("Downloads", ["--downloads-interaction-fixture"], "downloads-settings-avatar"),
            ("Downloads-empty", ["--downloads-interaction-fixture", "--download-empty"], "downloads-settings-avatar")
        ] {
            app.terminate()
            app.launchArguments = arguments
            app.launch()
            let profile = app.buttons[identifier]
            XCTAssertTrue(profile.waitForExistence(timeout: 10), name)
            XCTAssertEqual(profile.frame.width, reference.width, accuracy: 1, name)
            XCTAssertEqual(profile.frame.height, reference.height, accuracy: 1, name)
            XCTAssertEqual(profile.frame.midX, reference.midX, accuracy: 1, name)
            XCTAssertEqual(profile.frame.midY, reference.midY, accuracy: 1, name)
            let image = XCTAttachment(screenshot: app.screenshot())
            image.name = "page-header-\(name)"
            image.lifetime = .keepAlways
            add(image)
        }
    }

    func testDownloadsHeadingAndActionsScrollTogether() {
        app.terminate()
        app.launchArguments = ["--downloads-interaction-fixture", "--download-scroll"]
        app.launch()
        let heading = app.staticTexts["Downloads"].firstMatch
        XCTAssertTrue(heading.waitForExistence(timeout: 10))
        XCTAssertGreaterThan(heading.frame.height, 30)
        XCTAssertEqual(heading.label, "Downloads")
        XCTAssertTrue(app.buttons["Download Settings"].isHittable)
        let settings = app.buttons["downloads-settings-avatar"]
        XCTAssertEqual(heading.frame.midY, settings.frame.midY, accuracy: 3)
        XCTAssertEqual(heading.frame.midY, app.buttons["Download Settings"].frame.midY, accuracy: 3)
        XCTAssertEqual(app.buttons["Download Settings"].frame.width, app.buttons["Download Settings"].frame.height, accuracy: 2)
        XCTAssertEqual(app.buttons["Download Settings"].frame.height, 44, accuracy: 1)
        XCTAssertEqual(settings.frame.height, 44, accuracy: 1)
        XCTAssertEqual(settings.frame.minX - app.buttons["Download Settings"].frame.maxX, 12, accuracy: 1)
        let header = XCTAttachment(screenshot: app.screenshot())
        header.name = "downloads-standard-header"
        header.lifetime = .keepAlways
        add(header)
        app.buttons["Download Settings"].tap()
        XCTAssertTrue(app.switches["Use Cellular"].waitForExistence(timeout: 5))
        let back = app.buttons["BackButton"].exists
            ? app.buttons["BackButton"] : app.navigationBars.buttons.firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 5))
        back.tap()
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "downloads-page-heading"
        attachment.lifetime = .keepAlways
        add(attachment)
        let initialY = heading.frame.minY
        app.collectionViews.firstMatch.swipeUp()
        XCTAssertTrue(!heading.isHittable || heading.frame.minY < initialY - 30)
        XCTAssertFalse(app.buttons["Download Settings"].isHittable)
        XCTAssertFalse(settings.isHittable)
    }

    func testShowRequestsAndOfflineDownloadsStaySeparateThroughEpisodeDrillDown() {
        app.terminate()
        app.launchArguments += ["--season-actions"]
        app.launch()
        let requests = app.navigationBars.buttons["detail-season-requests"]
        let downloads = app.navigationBars.buttons["Downloads"]
        XCTAssertTrue(downloads.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(requests.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(requests.value as? String, "Server download: 60%")
        XCTAssertTrue(app.buttons["detail-hero-play"].exists)
        XCTAssertFalse(app.buttons["Request Seasons"].exists)
        XCTAssertEqual(app.buttons.matching(identifier: "detail-season-requests").count, 1)
        XCTAssertFalse(downloads.frame.intersects(requests.frame))
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "show-toolbar-requests-and-offline-downloads"
        attachment.lifetime = .keepAlways
        add(attachment)

        func button(_ prefix: String) -> XCUIElement {
            app.collectionViews.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", prefix)).firstMatch
        }
        downloads.tap()
        XCTAssertTrue(app.navigationBars["Downloads"].waitForExistence(timeout: 5))
        let season = button("Season 2")
        XCTAssertTrue(season.waitForExistence(timeout: 5))
        XCTAssertTrue(button("Download All Available Episodes").exists)
        XCTAssertFalse(button("Request All Missing").exists)
        XCTAssertFalse(button("Request Season 1").exists)
        let downloadsPage = XCTAttachment(screenshot: app.screenshot())
        downloadsPage.name = "series-downloads-page"
        downloadsPage.lifetime = .keepAlways
        add(downloadsPage)
        season.tap()
        XCTAssertTrue(button("Download One Year Later").waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(button("Request Season").exists)
        app.navigationBars["Season 2"].buttons.firstMatch.tap()
        app.buttons["Close"].tap()

        requests.tap()
        XCTAssertTrue(app.navigationBars["Requests"].waitForExistence(timeout: 5))
        XCTAssertTrue(button("Request All Missing").waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(button("Request Season 1").exists)
        XCTAssertFalse(button("Download All Available Episodes").exists)
        let requestsPage = XCTAttachment(screenshot: app.screenshot())
        requestsPage.name = "series-requests-page"
        requestsPage.lifetime = .keepAlways
        add(requestsPage)
        season.tap()
        XCTAssertTrue(button("Request Season").waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Sagrona Teema"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(button("Download One Year Later").exists)
        XCTAssertFalse(button("Download All Available Episodes").exists)
    }

    func testSeasonRequestsExplainRosterFailureWithoutHidingLibraryEpisodes() {
        app.terminate()
        app.launchArguments += ["--season-actions", "--roster-denied"]
        app.launch()
        let requests = app.buttons["detail-season-requests"]
        XCTAssertTrue(requests.waitForExistence(timeout: 10))
        requests.tap()
        let season = app.collectionViews.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Season 2")).firstMatch
        XCTAssertTrue(season.waitForExistence(timeout: 5))
        season.tap()
        let details = app.buttons["content-failure-details"]
        XCTAssertTrue(details.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertLessThanOrEqual(details.frame.height, app.buttons["content-failure-retry"].frame.height + 2)
        XCTAssertTrue(app.staticTexts["One Year Later"].firstMatch.exists)
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "requests-season-error"
        attachment.lifetime = .keepAlways
        add(attachment)
        details.tap()
        let message = app.staticTexts["diagnostic-error-message"]
        XCTAssertTrue(message.waitForExistence(timeout: 5))
        XCTAssertEqual(message.label, "Seerr denied access to the episode list. Check the Seerr connection in Settings.")
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'http_status='")).firstMatch.exists)
    }

    private func assertNoSeasonRequestControl(file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(app.buttons["detail-season-requests"].exists, file: file, line: line)
        XCTAssertFalse(app.buttons["Request Seasons"].exists, file: file, line: line)
        for label in ["All seasons available", "All released episodes in library"] {
            XCTAssertFalse(app.descendants(matching: .any)[label].firstMatch.exists, file: file, line: line)
        }
    }

    func testAvailableSeasonsKeepPlayAndOfflineDownloadsWithoutRequestStatus() {
        app.terminate()
        app.launchArguments += ["--season-actions", "--seasons-available"]
        app.launch()
        XCTAssertTrue(app.buttons["detail-hero-play"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.navigationBars.buttons["Downloads"].exists)
        assertNoSeasonRequestControl()
    }

    func testCaughtUpAiringSeasonHasNoRequestButtonOrCompletionRow() {
        app.terminate()
        app.launchArguments += ["--season-actions", "--season-airing", "--fail-first-season-lookup"]
        app.launch()
        XCTAssertTrue(app.buttons["detail-hero-play"].waitForExistence(timeout: 10))
        let retry = app.navigationBars.buttons["detail-season-requests"]
        XCTAssertTrue(retry.waitForExistence(timeout: 10))
        XCTAssertEqual(retry.label, "Retry Seasons")
        retry.tap()
        XCTAssertTrue(app.navigationBars["Requests"].waitForExistence(timeout: 5))
        let partialSeason = app.collectionViews.buttons.matching(NSPredicate(
            format: "label CONTAINS %@ AND label CONTAINS %@", "Season 2", "Partially in Library"
        )).firstMatch
        XCTAssertTrue(partialSeason.waitForExistence(timeout: 10), app.debugDescription)
        app.buttons["Close"].tap()
        XCTAssertTrue(app.buttons["More actions for One Year Later"].firstMatch.waitForExistence(timeout: 10))
        assertNoSeasonRequestControl()
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "caught-up-airing-series"
        shot.lifetime = .keepAlways
        add(shot)
    }

    func testActiveServerTransferWithoutPercentageStillAppearsInToolbar() {
        app.terminate()
        app.launchArguments += ["--season-actions", "--seasons-available", "--server-transfer"]
        app.launch()
        let requests = app.navigationBars.buttons["detail-season-requests"]
        XCTAssertTrue(requests.waitForExistence(timeout: 10))
        XCTAssertEqual(requests.value as? String, "Requested")
        XCTAssertFalse(app.buttons["Request Seasons"].exists)
    }

    func testCompletedEpisodeTransferLeavesOtherSeasonsRequestable() {
        app.terminate()
        app.launchArguments += ["--season-actions", "--completed-season-transfer", "--push-season-detail"]
        app.launch()
        let open = app.buttons["Open series"]
        XCTAssertTrue(open.waitForExistence(timeout: 5))
        open.tap()
        let requests = app.buttons["detail-season-requests"]
        XCTAssertTrue(requests.waitForExistence(timeout: 10))
        XCTAssertEqual(requests.value as? String, "Request Seasons")
        XCTAssertFalse(app.buttons["Downloads"].frame.intersects(requests.frame))
        XCTAssertTrue(app.buttons["detail-hero-play"].exists)
        requests.tap()
        let missingSeason = app.collectionViews.buttons.matching(NSPredicate(
            format: "label BEGINSWITH %@", "Request Season 1"
        )).firstMatch
        XCTAssertTrue(missingSeason.waitForExistence(timeout: 5), app.debugDescription)
    }

    func testDeletedSeasonCanBeRequestedAgainFromSeriesDetail() {
        app.terminate()
        app.launchArguments += ["--season-actions", "--deleted-season"]
        app.launch()
        let requests = app.buttons["detail-season-requests"]
        XCTAssertTrue(requests.waitForExistence(timeout: 10))
        requests.tap()
        let request = app.collectionViews.buttons["Request Season 12"]
        XCTAssertTrue(request.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(app.collectionViews.buttons["Request Season 2"].exists)
        request.tap()
        XCTAssertTrue(request.waitForNonExistence(timeout: 5))
        let requested = app.collectionViews.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@", "Requested")).firstMatch
        XCTAssertTrue(requested.waitForExistence(timeout: 10), app.debugDescription)
    }

    func testApprovedFutureSeasonShowsReleaseWaitAndPremiereInRequests() {
        app.terminate()
        app.launchArguments += ["--season-actions", "--requested-future-season"]
        app.launch()
        let requests = app.navigationBars.buttons["detail-season-requests"]
        XCTAssertTrue(requests.waitForExistence(timeout: 10))
        XCTAssertEqual(requests.value as? String, "S3 Requested · Unreleased")
        requests.tap()
        XCTAssertTrue(app.navigationBars["Requests"].waitForExistence(timeout: 5))
        let rows = app.collectionViews
        XCTAssertTrue(rows.descendants(matching: .any).matching(NSPredicate(
            format: "label CONTAINS %@", "Season 3 · Requested"
        )).firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(rows.descendants(matching: .any).matching(NSPredicate(
            format: "label CONTAINS %@", "Premieres Oct 20, 2099"
        )).firstMatch.exists)
    }

    func testFutureSeasonPendingApprovalShowsApprovalInsteadOfPremiere() {
        app.terminate()
        app.launchArguments += ["--season-actions", "--requested-future-season", "--pending-approval"]
        app.launch()
        let requests = app.navigationBars.buttons["detail-season-requests"]
        XCTAssertTrue(requests.waitForExistence(timeout: 10))
        XCTAssertEqual(requests.value as? String, "S3 Requested · Awaiting Approval")
        requests.tap()
        XCTAssertTrue(app.navigationBars["Requests"].waitForExistence(timeout: 5))
        let rows = app.collectionViews.descendants(matching: .any)
        XCTAssertTrue(rows.matching(NSPredicate(format: "label CONTAINS %@", "Season 3"))
            .firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(rows.matching(NSPredicate(format: "label CONTAINS %@", "Requested · Awaiting Approval"))
            .firstMatch.exists)
        XCTAssertFalse(rows.matching(NSPredicate(format: "label CONTAINS %@", "Premieres")).firstMatch.exists)
    }

    func testVirtualSeasonFoldersExposeTheirLibraryEpisodesButNotEmptyFolders() {
        app.terminate()
        app.launchArguments += ["--season-actions", "--virtual-seasons"]
        app.launch()
        let requests = app.navigationBars.buttons["detail-season-requests"]
        wait(for: [XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label == %@", "Season Requests"), object: requests
        )], timeout: 12)
        requests.tap()
        XCTAssertTrue(app.navigationBars["Requests"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Request Season'")).firstMatch.exists)
        app.buttons["Close"].tap()
        app.buttons["Downloads"].tap()
        let rows = app.collectionViews.buttons
        let first = rows.matching(NSPredicate(format: "label BEGINSWITH 'Season 1'")).firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(rows.matching(NSPredicate(format: "label BEGINSWITH 'Season 2'")).firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(rows.matching(NSPredicate(format: "label BEGINSWITH 'Season 3'")).firstMatch.exists)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "downloads-for-virtual-season-folders"
        shot.lifetime = .keepAlways
        add(shot)
        first.tap()
        XCTAssertTrue(rows.matching(NSPredicate(format: "label BEGINSWITH 'Download Opening Day'")).firstMatch.waitForExistence(timeout: 5))
    }

    func testLateSeasonRequestsKeepDownloadsInPlace() {
        app.terminate()
        app.launchArguments += ["--season-actions", "--virtual-seasons", "--step-season-lookups"]
        app.launch()
        let seasons = app.buttons["Show seasons"]
        XCTAssertTrue(seasons.waitForExistence(timeout: 10))
        seasons.tap()
        let episodes = app.buttons["Show episodes"]
        XCTAssertTrue(episodes.waitForExistence(timeout: 10))
        let axis = episodes.value as? String
        let downloads = app.buttons["Downloads"]
        let requests = app.buttons["detail-season-requests"]
        XCTAssertTrue(downloads.isHittable)
        XCTAssertFalse(requests.exists)
        let initial = downloads.frame
        episodes.tap()
        XCTAssertTrue(requests.wait(for: \.isHittable, toEqual: true, timeout: 12), app.debugDescription)
        XCTAssertTrue(downloads.isHittable)
        let final = downloads.frame
        let request = requests.frame
        XCTAssertEqual(final.midY, initial.midY, accuracy: 1)
        XCTAssertFalse(final.intersects(request))
        if axis == "vertical" {
            XCTAssertEqual(final.midX, initial.midX, accuracy: 1)
            XCTAssertEqual(request.midX, final.midX, accuracy: 1)
            XCTAssertGreaterThan(request.midY, final.midY)
        } else {
            XCTAssertEqual(axis, "horizontal")
            XCTAssertEqual(final.midX, initial.midX, accuracy: 2)
            XCTAssertEqual(request.midY, final.midY, accuracy: 1)
            XCTAssertLessThan(request.midX, final.midX)
        }
    }

    func testPartialServerSeasonHidesRequestsAfterVerifyingEpisodeCoverage() {
        app.terminate()
        app.launchArguments += ["--season-actions", "--virtual-seasons", "--caught-up", "--step-season-lookups"]
        app.launch()
        let downloads = app.navigationBars.buttons["Downloads"]
        let showSeasons = app.buttons["Show seasons"]
        XCTAssertTrue(showSeasons.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["All released episodes in library"].exists)
        showSeasons.tap()
        let showEpisodes = app.buttons["Show episodes"]
        XCTAssertTrue(showEpisodes.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["All released episodes in library"].exists)
        XCTAssertFalse(app.navigationBars.buttons["Season Requests"].exists)
        let pending = XCTAttachment(screenshot: app.screenshot())
        pending.name = "requests-awaiting-episode-coverage"
        pending.lifetime = .keepAlways
        add(pending)
        showEpisodes.tap()
        XCTAssertTrue(app.buttons["detail-hero-play"].waitForExistence(timeout: 12))
        assertNoSeasonRequestControl()
        XCTAssertTrue(downloads.isHittable)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "requests-caught-up-virtual-season"
        shot.lifetime = .keepAlways
        add(shot)
    }

    func testFailedSeriesListingOffersRetryInsteadOfEmptyDownloads() {
        app.terminate()
        app.launchArguments += ["--season-actions", "--library-list-fails"]
        app.launch()
        let downloads = app.buttons["Downloads"]
        XCTAssertTrue(downloads.waitForExistence(timeout: 10))
        downloads.tap()
        XCTAssertTrue(app.buttons["Retry"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Unable to load episodes"].exists)
        XCTAssertFalse(app.staticTexts["No Downloads Available"].exists)
    }

    func testSiloUsesTheMovieRequestActionAndSharesTheDestinationPicker() {
        for mixed in [false, true] {
            app.terminate()
            app.launchArguments = ["--downloads-interaction-fixture", "--season-actions", "--unowned-movie", "--silo-requests"]
            if !mixed { app.launchArguments.append("--without-seerr") }
            app.launch()
            let request = app.buttons["Request Movie"]
            XCTAssertTrue(request.waitForExistence(timeout: 10), app.debugDescription)
            request.tap()
            if mixed {
                let server = app.buttons["Silo · Viewer"]
                XCTAssertTrue(server.waitForExistence(timeout: 5), app.debugDescription)
                XCTAssertTrue(app.buttons["Seerr"].exists)
                XCTAssertTrue(app.buttons["Ask each time"].exists)
                let capture = XCTAttachment(screenshot: app.screenshot())
                capture.name = "Request destination"
                capture.lifetime = .keepAlways
                add(capture)
                server.tap()
            }
            XCTAssertTrue(app.buttons["Requested"].waitForExistence(timeout: 5), app.debugDescription)
        }
    }

    func testFirstMovieRequestDismissesOutsideAndCanChooseADefault() {
        app.terminate()
        app.launchArguments += ["--season-actions", "--unowned-movie", "--request-preferences"]
        app.launch()
        let request = app.buttons["Request Movie"]
        XCTAssertTrue(request.waitForExistence(timeout: 10))
        request.tap()
        let choose = app.buttons["Choose a default"]
        XCTAssertTrue(choose.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.staticTexts["How should the server and quality be selected for movies?"].exists)
        XCTAssertFalse(app.buttons["Cancel"].exists)
        let introduction = XCTAttachment(screenshot: app.screenshot())
        introduction.name = "First movie request"
        introduction.lifetime = .keepAlways
        add(introduction)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12)).tap()
        XCTAssertTrue(choose.waitForNonExistence(timeout: 5))
        XCTAssertTrue(request.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        request.tap()
        XCTAssertTrue(choose.waitForExistence(timeout: 5))
        choose.tap()
        XCTAssertTrue(app.staticTexts["Default server"].waitForExistence(timeout: 5))
        app.buttons["Main"].tap()
        XCTAssertTrue(app.staticTexts["Default quality"].waitForExistence(timeout: 5))
        app.buttons["1080p"].tap()
        XCTAssertTrue(app.buttons["Requested · Awaiting Approval"].waitForExistence(timeout: 5), app.debugDescription)
    }

    func testMovieHeroRequestsDirectlyAndKeepsDownloadsSeparate() {
        app.terminate()
        app.launchArguments += ["--season-actions", "--unowned-movie"]
        app.launch()
        let downloads = app.buttons["Downloads"]
        XCTAssertTrue(downloads.waitForExistence(timeout: 10))
        downloads.tap()
        XCTAssertTrue(app.staticTexts["No Downloads Available"].waitForExistence(timeout: 5))
        app.buttons["Close"].tap()
        let toolbar = app.navigationBars
        let before = XCTAttachment(screenshot: app.screenshot())
        before.name = "movie-ready-to-request"
        before.lifetime = .keepAlways
        add(before)
        XCTAssertFalse(toolbar.buttons["Request Movie"].exists)
        let request = app.buttons["Request Movie"]
        XCTAssertEqual(app.buttons.matching(identifier: "Request Movie").count, 1)
        let requestFrame = request.frame
        request.tap()
        let requested = app.buttons["Requested · Awaiting Approval"]
        XCTAssertTrue(requested.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["Close"].exists)
        XCTAssertFalse(request.exists)
        XCTAssertFalse(toolbar.buttons["Requested · Awaiting Approval"].exists)
        XCTAssertEqual(requestFrame.midY, requested.frame.midY, accuracy: 3)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "movie-requested-on-detail"
        shot.lifetime = .keepAlways
        add(shot)
        XCTAssertFalse(requested.isEnabled)
        XCTAssertFalse(app.alerts.firstMatch.exists)
        XCTAssertFalse(app.buttons["Close"].exists)
    }

    func testMovieHeroRequiresAdministratorConfirmationForMultipleProfiles() {
        app.terminate()
        app.launchArguments += ["--season-actions", "--unowned-movie", "--confirm-admin-request"]
        app.launch()
        let request = app.buttons["Request Movie"]
        XCTAssertTrue(request.waitForExistence(timeout: 10))
        request.tap()
        let alert = app.alerts["Request as Administrator?"]
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        alert.buttons["Cancel"].tap()
        XCTAssertTrue(request.isHittable)
        request.tap()
        alert.buttons["Request as Administrator"].tap()
        XCTAssertTrue(app.buttons["Requested · Awaiting Approval"].waitForExistence(timeout: 10))
    }

    func testServerAvailabilityBecomesPlayOnlyForAMatchingLibraryMovie() {
        for delayed in [false, true] {
            app.terminate()
            app.launchArguments = ["--downloads-interaction-fixture", "--season-actions", "--unowned-movie", "--movie-available"]
            if delayed { app.launchArguments.append("--delayed-library-copy") }
            app.launch()
            let play = app.buttons["Play"]
            let check = app.buttons["Check again"]
            if delayed {
                XCTAssertTrue(check.waitForExistence(timeout: 12), app.debugDescription)
                XCTAssertFalse(play.exists)
                XCTAssertFalse(app.buttons["Request Movie"].exists)
                check.tap()
            }
            XCTAssertTrue(play.wait(for: \.isHittable, toEqual: true, timeout: 12), app.debugDescription)
            XCTAssertFalse(check.exists)
            XCTAssertFalse(app.buttons["Available on Server"].exists)
            XCTAssertFalse(app.buttons["Request Movie"].exists)
        }
    }

    func testPlayableMovieKeepsDownloadWithoutARequestCheckmark() {
        app.terminate()
        app.launchArguments += ["--season-actions", "--owned-movie"]
        app.launch()
        XCTAssertTrue(app.navigationBars.buttons["Download"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["Request Movie"].exists)
        XCTAssertFalse(app.navigationBars.buttons["Available in your library"].exists)
        XCTAssertFalse(app.navigationBars.buttons["Available on Server"].exists)
    }

    func testRequestOnlyShowOpensSeasonsFromHeroWithoutToolbarDuplicate() {
        app.terminate()
        app.launchArguments += ["--season-actions", "--unowned-series"]
        app.launch()
        let request = app.buttons["Request Seasons"]
        XCTAssertTrue(request.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["detail-season-requests"].exists)
        XCTAssertFalse(app.navigationBars.buttons["Season Requests"].exists)
        request.tap()
        XCTAssertTrue(app.navigationBars["Requests"].waitForExistence(timeout: 5))
    }

    func testUpcomingEpisodeAloneDoesNotReplaceHeroRequestWithPlay() {
        app.terminate()
        app.launchArguments += ["--season-actions", "--upcoming-only"]
        app.launch()
        let request = app.buttons["Request Seasons"]
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(
            format: "label CONTAINS %@", "Future Episode"
        )).firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(request.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["detail-hero-play"].exists)
        XCTAssertFalse(app.buttons["detail-season-requests"].exists)
        request.tap()
        XCTAssertTrue(app.navigationBars["Requests"].waitForExistence(timeout: 5))
    }

    func testLibraryShowKeepsOnlyOfflineDownloadsWithoutSeerr() {
        app.terminate()
        app.launchArguments += ["--season-actions", "--without-seerr"]
        app.launch()
        XCTAssertTrue(app.buttons["Downloads"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["detail-season-requests"].exists)
        XCTAssertFalse(app.buttons["Season Requests"].exists)
        app.buttons["Downloads"].tap()
        XCTAssertTrue(app.collectionViews.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Season 2'"))
            .firstMatch.waitForExistence(timeout: 5))
    }

    func testBrowseScrollsUnderTheSingleSearchHeader() throws {
        app.terminate()
        app.launchArguments = ["--search-keyboard-fixture", "--search-with-discover"]
        app.launch()
        let heading = app.staticTexts["Search"].firstMatch
        XCTAssertTrue(heading.waitForExistence(timeout: 10))
        XCTAssertGreaterThan(heading.frame.height, 30)
        XCTAssertEqual(heading.frame.minX, 20, accuracy: 2)
        let settings = app.buttons["search-settings-avatar"]
        let field = app.textFields["Search your libraries"]
        let filter = app.buttons["discover-filter-menu"]
        XCTAssertTrue(filter.waitForExistence(timeout: 8))
        XCTAssertEqual(heading.frame.midY, settings.frame.midY, accuracy: 3)
        XCTAssertEqual(filter.frame.midY, settings.frame.midY, accuracy: 3)
        XCTAssertLessThan(filter.frame.maxX, settings.frame.minX)
        XCTAssertLessThan(filter.frame.maxY, field.frame.minY)
        XCTAssertFalse(app.buttons["discover-settings-avatar"].exists)
        XCTAssertFalse(app.staticTexts["Discover"].exists)
        let restingFieldY = field.frame.minY
        app.swipeUp()
        XCTAssertLessThan(field.frame.minY, restingFieldY - 30)
        XCTAssertFalse(heading.isHittable)
        XCTAssertFalse(settings.isHittable)
        XCTAssertFalse(filter.isHittable)
        let pinnedY = field.frame.minY
        app.swipeUp()
        XCTAssertEqual(field.frame.minY, pinnedY, accuracy: 2)
        XCTAssertTrue(field.isHittable)
        let retained = try XCTUnwrap(["Popular Movies", "Upcoming Movies", "Popular Series", "Upcoming Series"]
            .map { app.staticTexts[$0].firstMatch }.first { $0.isHittable })
        let retainedY = retained.frame.minY
        field.tap()
        field.typeText("war")
        XCTAssertTrue(app.buttons["search-scope-topResults"].waitForExistence(timeout: 8))
        app.buttons["Cancel search"].tap()
        XCTAssertTrue(retained.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertEqual(retained.frame.minY, retainedY, accuracy: 4)
        XCTAssertEqual(field.frame.minY, pinnedY, accuracy: 2)
        app.swipeDown()
        app.swipeDown()
        XCTAssertTrue(filter.isHittable)
        XCTAssertTrue(settings.isHittable)
        XCTAssertEqual(field.frame.minY, restingFieldY, accuracy: 2)
    }

    func testAvailableNowCanContinuePastEmptyPagesWithoutScrolling() {
        app.terminate()
        app.launchArguments = ["--discover-fixture", "--sparse-owned-discover"]
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any).matching(
            NSPredicate(format: "label CONTAINS %@", "Title 61")
        ).firstMatch.waitForExistence(timeout: 10))
    }

    func testVisibleEndOfVerifiedPreviewStillPaginatesAfterPageOneCommits() {
        app.terminate()
        app.launchArguments = ["--discover-fixture", "--partial-owned-discover"]
        app.launch()
        func card(_ number: Int) -> XCUIElement {
            app.staticTexts["trending \(number)"].firstMatch
        }
        XCTAssertTrue(card(1).wait(for: \.isHittable, toEqual: true, timeout: 10))
        XCTAssertFalse(card(21).exists)
        app.buttons["finish-first-page"].tap()
        XCTAssertTrue(card(21).wait(for: \.isHittable, toEqual: true, timeout: 10))
    }

    func testDownloadsHeadingRemainsVisibleWithoutLibraryContent() {
        for (argument, message) in [
            ("--download-empty", "No Downloads"), ("--download-unavailable", "Downloads Unavailable")
        ] {
            app.terminate()
            app.launchArguments = ["--downloads-interaction-fixture", argument]
            app.launch()
            let heading = app.staticTexts["Downloads"].firstMatch
            XCTAssertTrue(heading.waitForExistence(timeout: 10))
            XCTAssertTrue(app.staticTexts[message].exists)
            XCTAssertLessThan(heading.frame.maxY, app.staticTexts[message].frame.minY)
            XCTAssertTrue(app.buttons["Download Settings"].isHittable)
        }
    }

    func testMusicTitleAndProfileScrollTogether() {
        app.terminate()
        app.launchArguments = ["--music-landing-fixture"]
        app.launch()
        let title = app.staticTexts["Music"].firstMatch
        let profile = app.buttons["music-settings-avatar"]
        XCTAssertTrue(profile.waitForExistence(timeout: 10))
        XCTAssertEqual(title.frame.midY, profile.frame.midY, accuracy: 3)
        XCTAssertEqual(title.frame.minX, 20, accuracy: 2)
        profile.tap()
        XCTAssertTrue(app.staticTexts["Music settings opened"].waitForExistence(timeout: 3))
        app.buttons["Close fixture settings"].tap()
        XCTAssertTrue(app.staticTexts["Music settings opened"].wait(for: \.exists, toEqual: false, timeout: 3))
        XCTAssertTrue(profile.isHittable)
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "music-scrolling-header"
        attachment.lifetime = .keepAlways
        add(attachment)
        app.swipeUp()
        XCTAssertFalse(profile.isHittable)
        XCTAssertFalse(title.isHittable)
    }

    func testMusicProfileOnlyAppearsOnTheRealLandingPage() {
        app.terminate()
        app.launchArguments = ["--music-profile-fixture"]
        app.launch()
        let profile = app.buttons["music-settings-avatar"]
        XCTAssertTrue(profile.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Music"].exists)
        app.buttons["Open fixture artist"].tap()
        XCTAssertTrue(profile.wait(for: \.exists, toEqual: false, timeout: 5))
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(profile.waitForExistence(timeout: 5))
    }

    func testDownloadingShowLongPressOpensShowDetails() {
        app.terminate()
        app.launchArguments = ["--downloads-interaction-fixture", "--download-details"]
        app.launch()
        let show = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Andor")).firstMatch
        let list = app.collectionViews.firstMatch
        XCTAssertTrue(list.waitForExistence(timeout: 10))
        for _ in 0..<8 {
            if show.isHittable { break }
            list.swipeUp()
        }
        XCTAssertTrue(show.isHittable, app.debugDescription)
        show.press(forDuration: 1)
        let goToShow = app.buttons["Go to Show"]
        XCTAssertTrue(goToShow.waitForExistence(timeout: 3), app.debugDescription)
        goToShow.tap()
        XCTAssertTrue(app.staticTexts["Downloaded show fixture details."].waitForExistence(timeout: 5))
        backButton(to: "Downloads").tap()
        let menu = app.buttons["More actions for Andor"]
        XCTAssertTrue(menu.waitForExistence(timeout: 3))
        menu.tap()
        XCTAssertTrue(app.buttons["Pause Show"].waitForExistence(timeout: 3),
                      "Navigation must not pause the active download.")
    }

    func testMovieLongPressOpensDetailsDuringAndAfterDownload() {
        for active in [true, false] {
            app.terminate()
            app.launchArguments = ["--downloads-interaction-fixture", "--download-details", "--download-movie"]
            if active { app.launchArguments.append("--download-active") }
            app.launch()
            let movie = app.buttons.matching(NSPredicate(
                format: "label BEGINSWITH %@", "Downloaded Movie"
            )).firstMatch
            XCTAssertTrue(movie.waitForExistence(timeout: 10), app.debugDescription)
            movie.press(forDuration: 1)
            let goToMovie = app.buttons["Go to Movie"]
            XCTAssertTrue(goToMovie.waitForExistence(timeout: 3), app.debugDescription)
            goToMovie.tap()
            XCTAssertTrue(app.staticTexts["Downloaded movie fixture details."].waitForExistence(timeout: 5))
            backButton(to: "Downloads").tap()
            if active { XCTAssertTrue(app.buttons["Pause All"].exists) }
        }
    }

    func testDownloadedShowEpisodeMenusOpenShowDetailsInBothModes() {
        app.terminate()
        app.launchArguments = ["--downloads-interaction-fixture", "--download-details"]
        app.launch()
        let show = app.buttons.matching(NSPredicate(
            format: "label BEGINSWITH %@", "Downloaded Show 12"
        )).firstMatch
        XCTAssertTrue(show.waitForExistence(timeout: 10), app.debugDescription)
        show.tap()
        XCTAssertTrue(app.buttons["Edit"].waitForExistence(timeout: 3), app.debugDescription)
        let title = showPage("Downloaded Show 12")
        XCTAssertTrue(title.exists)
        XCTAssertFalse(title.frame.intersects(backButton(to: "Downloads").frame))
        let navigationBar = app.navigationBars.firstMatch
        if navigationBar.frame.width > navigationBar.frame.height {
            XCTAssertGreaterThanOrEqual(title.frame.minY, navigationBar.frame.maxY)
        }
        app.buttons["Edit"].tap()
        title.tap()
        XCTAssertFalse(app.buttons["download-remove-selected"].isEnabled,
                       "The page title must not be selectable.")
        app.buttons["Done"].tap()
        XCTAssertTrue(app.buttons["Edit"].waitForExistence(timeout: 3))
        XCTAssertGreaterThanOrEqual(app.staticTexts["Season 2"].frame.minY, title.frame.maxY)
        XCTAssertTrue(app.buttons["More actions for Episode 12"].isHittable)
        let hierarchy = XCTAttachment(string: app.debugDescription)
        hierarchy.name = "download-show-normal-hierarchy"
        hierarchy.lifetime = .keepAlways
        add(hierarchy)
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "download-show-scrolling-title"
        attachment.lifetime = .keepAlways
        add(attachment)
        for editing in [false, true] {
            if editing { app.buttons["Edit"].tap() }
            app.buttons["More actions for Episode 12"].tap()
            let goToShow = app.buttons["Go to Show"]
            XCTAssertTrue(goToShow.waitForExistence(timeout: 3), app.debugDescription)
            XCTAssertTrue(app.buttons["Play"].exists)
            XCTAssertTrue(app.buttons["Remove Download"].exists)
            goToShow.tap()
            XCTAssertTrue(app.staticTexts["Downloaded show fixture details."].waitForExistence(timeout: 5))
            backButton(to: "Downloaded Show 12").tap()
            XCTAssertTrue(app.staticTexts["E12 · Episode 12"].waitForExistence(timeout: 3))
        }
    }

    func testEditSelectsAcrossSeasonsAndConfirmsOnlySelectedDownloads() {
        openEditableShow()
        app.buttons["Edit"].tap()
        let remove = app.buttons["download-remove-selected"]
        XCTAssertTrue(remove.waitForExistence(timeout: 3))
        XCTAssertFalse(remove.isEnabled)
        app.staticTexts["E1 · One Year Later"].tap()
        app.staticTexts["E3 · Episode 3"].tap()
        XCTAssertTrue(remove.isEnabled)
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "download-edit-multiselect"
        attachment.lifetime = .keepAlways
        add(attachment)
        remove.tap()
        XCTAssertTrue(app.buttons["Remove 2 Downloads"].waitForExistence(timeout: 3))
        dismissRemovalConfirmation()
        XCTAssertTrue(app.buttons["Remove 2 Downloads"].waitForNonExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["E1 · One Year Later"].exists)
        remove.tap()
        app.buttons["Remove 2 Downloads"].tap()
        XCTAssertTrue(app.staticTexts["E1 · One Year Later"].waitForNonExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["E3 · Episode 3"].exists)
        XCTAssertTrue(app.staticTexts["E2 · Episode 2"].exists)
        XCTAssertFalse(remove.isEnabled)
        app.buttons["Select All"].tap()
        remove.tap()
        XCTAssertTrue(app.buttons["Remove 1 Download"].waitForExistence(timeout: 3))
        app.buttons["Remove 1 Download"].tap()
        XCTAssertTrue(app.staticTexts["No Downloads"].waitForExistence(timeout: 5))
    }

    func testDownloadedShowEditDoneKeepsSelectionActionsTogether() {
        openEditableShow()
        let back = backButton(to: "Downloads")
        XCTAssertTrue(back.isHittable, app.debugDescription)
        let edit = app.buttons["Edit"]
        let editFrame = edit.frame
        let titleFrame = showPage("Andor").frame
        let normal = XCTAttachment(screenshot: app.screenshot())
        normal.name = "download-native-edit"
        normal.lifetime = .keepAlways
        add(normal)
        edit.tap()
        let done = app.buttons["Done"]
        XCTAssertTrue(done.waitForExistence(timeout: 3))
        XCTAssertTrue(done.isHittable)
        XCTAssertEqual(done.frame.midY, editFrame.midY, accuracy: 3)
        XCTAssertEqual(done.frame.maxX, editFrame.maxX, accuracy: 3)
        let selectAll = app.buttons["Select All"]
        let remove = app.buttons["download-remove-selected"]
        XCTAssertTrue(selectAll.isHittable)
        XCTAssertTrue(remove.exists)
        XCTAssertEqual(selectAll.frame.midY, done.frame.midY, accuracy: 3)
        XCTAssertEqual(remove.frame.midY, done.frame.midY, accuracy: 3)
        XCTAssertFalse(selectAll.frame.intersects(remove.frame))
        XCTAssertFalse(remove.frame.intersects(done.frame))
        XCTAssertTrue(back.isHittable)
        XCTAssertFalse(back.frame.intersects(done.frame))
        XCTAssertEqual(showPage("Andor").frame.minY, titleFrame.minY, accuracy: 3)
        XCTAssertGreaterThanOrEqual(titleFrame.minY, done.frame.maxY)
        let editing = XCTAttachment(screenshot: app.screenshot())
        editing.name = "download-native-done"
        editing.lifetime = .keepAlways
        add(editing)
        done.tap()
        XCTAssertTrue(edit.waitForExistence(timeout: 3))
        XCTAssertTrue(back.waitForExistence(timeout: 3))
        back.tap()
        XCTAssertTrue(app.buttons["More actions for Andor"].waitForExistence(timeout: 3))
        XCTAssertFalse(showPage("Andor").exists)
    }

    func testEditDoneClearsSelectionAndItemRemovalKeepsOtherDownloads() {
        openEditableShow()
        app.buttons["Edit"].tap()
        app.buttons["Select All"].tap()
        app.buttons["Done"].tap()
        XCTAssertTrue(app.buttons["Edit"].waitForExistence(timeout: 3))
        app.buttons["Edit"].tap()
        XCTAssertFalse(app.buttons["download-remove-selected"].isEnabled)
        app.staticTexts["E2 · Episode 2"].tap()
        app.buttons["More actions for Episode 2"].tap()
        XCTAssertTrue(app.buttons["Play"].waitForExistence(timeout: 3))
        app.buttons["Remove Download"].tap()
        XCTAssertTrue(app.staticTexts["E2 · Episode 2"].waitForNonExistence(timeout: 5))
        XCTAssertFalse(app.buttons["download-remove-selected"].isEnabled)
        XCTAssertTrue(app.staticTexts["E1 · One Year Later"].exists)
        XCTAssertTrue(app.staticTexts["E3 · Episode 3"].exists)
        app.buttons["Select All"].tap()
        app.buttons["download-remove-selected"].tap()
        XCTAssertTrue(app.buttons["Remove 2 Downloads"].waitForExistence(timeout: 3))
    }

    func testEpisodePlayMenuPresentsPlayerInBothModes() {
        openEditableShow()
        for editing in [false, true] {
            if editing { app.buttons["Edit"].tap() }
            app.buttons["More actions for Episode 2"].tap()
            let play = app.buttons["Play"]
            XCTAssertTrue(play.waitForExistence(timeout: 3))
            XCTAssertTrue(play.isEnabled)
            play.tap()
            let close = app.buttons["Close player"]
            XCTAssertTrue(close.waitForExistence(timeout: 10), app.debugDescription)
            close.tap()
            XCTAssertTrue(showPage("Andor").waitForExistence(timeout: 5))
        }
    }

    func testLibraryMenuAndShowNavigationHaveSeparateTapTargets() {
        XCTAssertTrue(app.buttons["Pause All"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertLessThanOrEqual(app.buttons["Pause All"].frame.height, 60)
        let list = app.collectionViews.firstMatch
        let show = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Andor")).firstMatch
        for _ in 0..<8 {
            if show.isHittable { break }
            list.swipeUp()
        }
        XCTAssertTrue(show.isHittable, app.debugDescription)
        let menu = app.buttons["More actions for Andor"]
        XCTAssertGreaterThanOrEqual(menu.frame.width, 44)
        XCTAssertGreaterThanOrEqual(menu.frame.height, 44)
        menu.tap()
        XCTAssertTrue(app.buttons["Pause Show"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["download-open-in"].exists, "Show menus must not export multiple files.")
        XCTAssertFalse(showPage("Andor").exists, "Opening the menu must not navigate.")
        app.buttons["Pause Show"].tap()
        XCTAssertTrue(app.navigationBars["Downloads"].exists)
        for _ in 0..<8 {
            if show.isHittable { break }
            list.swipeDown()
        }
        show.tap()
        XCTAssertTrue(showPage("Andor").waitForExistence(timeout: 3), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Season 2"].exists)
        XCTAssertTrue(app.staticTexts["E1 · One Year Later"].exists)
        backButton(to: "Downloads").tap()
        XCTAssertTrue(app.navigationBars["Downloads"].waitForExistence(timeout: 3))
        XCTAssertFalse(backButton(to: "Downloads").exists, "One tap must push only one page.")
    }

    func testCompletedRowsUseDownloadSymbolsWithoutCompletionCopyOrChevrons() {
        let list = app.collectionViews.firstMatch
        XCTAssertTrue(list.waitForExistence(timeout: 10))
        let row = app.buttons.matching(NSPredicate(
            format: "label BEGINSWITH %@", "Downloaded Show 12"
        )).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(row.label.contains("Downloaded"), row.label)
        XCTAssertFalse(row.label.contains("Available offline"), row.label)
        XCTAssertTrue(row.label.contains("100 MB"), row.label)
        XCTAssertFalse(list.images["chevron.right"].exists)
        XCTAssertFalse(list.images["chevron.forward"].exists)
        row.tap()
        XCTAssertTrue(showPage("Downloaded Show 12").waitForExistence(timeout: 3))
        let episode = app.buttons.matching(NSPredicate(
            format: "label BEGINSWITH %@", "E12 · Episode 12"
        )).firstMatch
        XCTAssertTrue(episode.waitForExistence(timeout: 3), app.debugDescription)
        XCTAssertTrue(episode.label.contains("Downloaded"), episode.label)
        XCTAssertFalse(episode.label.contains("Available offline"), episode.label)
        XCTAssertTrue(episode.label.contains("100 MB"), episode.label)
        XCTAssertFalse(list.images["chevron.right"].exists)
    }

    func testCompletedEpisodeMenuKeepsDownloadsInPlozzWithoutOpeningDetails() {
        let show = app.buttons.matching(NSPredicate(
            format: "label BEGINSWITH %@", "Downloaded Show 12"
        )).firstMatch
        XCTAssertTrue(show.waitForExistence(timeout: 10), app.debugDescription)
        show.tap()
        let menu = app.buttons["More actions for Episode 12"]
        XCTAssertTrue(menu.waitForExistence(timeout: 3), app.debugDescription)
        menu.tap()
        XCTAssertTrue(app.buttons["Remove Download"].waitForExistence(timeout: 3), app.debugDescription)
        XCTAssertFalse(app.buttons["download-open-in"].exists, "Downloaded episodes must not offer file export.")
        XCTAssertFalse(app.buttons["Open in…"].exists)
        XCTAssertTrue(showPage("Downloaded Show 12").exists)
    }

    func testCompletedMovieMenuKeepsDownloadsInPlozzWithoutOpeningDetails() {
        app.terminate()
        app.launchArguments = ["--downloads-interaction-fixture", "--download-movie"]
        app.launch()
        let menu = app.buttons["More actions for Downloaded Movie"]
        XCTAssertTrue(menu.waitForExistence(timeout: 10), app.debugDescription)
        menu.tap()
        XCTAssertTrue(app.buttons["Remove"].waitForExistence(timeout: 3), app.debugDescription)
        XCTAssertFalse(app.buttons["download-open-in"].exists, "Downloaded movies must not offer file export.")
        XCTAssertFalse(app.buttons["Open in…"].exists)
        XCTAssertTrue(app.navigationBars["Downloads"].exists)
    }

    func testEpisodeArtworkAlignsWithSeasonHeadingsInBothCardStyles() {
        for framed in [false, true] {
            app.terminate()
            app.launchArguments = ["--downloads-interaction-fixture"]
            if framed { app.launchArguments.append("--framed-downloads") }
            app.launch()
            let show = app.buttons.matching(NSPredicate(
                format: "label BEGINSWITH %@", "Downloaded Show 12"
            )).firstMatch
            XCTAssertTrue(show.waitForExistence(timeout: 10), app.debugDescription)
            show.tap()
            let heading = app.staticTexts["Season 2"]
            XCTAssertTrue(heading.waitForExistence(timeout: 3))
            let episode = app.buttons.matching(NSPredicate(
                format: "label BEGINSWITH %@", "E12 · Episode 12"
            )).firstMatch
            let artwork = episode.images["tv"]
            XCTAssertTrue(artwork.exists, app.debugDescription)
            XCTAssertEqual(
                artwork.frame.minX, heading.frame.minX, accuracy: 2,
                "The artwork edge must align with the heading, allowing its thin media-edge stroke."
            )
            let attachment = XCTAttachment(screenshot: app.screenshot())
            attachment.name = framed ? "aligned-framed-downloads" : "aligned-borderless-downloads"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }

    func testEpisodeActionsDoNotNavigateAndSeasonRemovalRequiresConfirmation() throws {
        let list = app.collectionViews.firstMatch
        XCTAssertTrue(list.waitForExistence(timeout: 10))
        let show = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Andor")).firstMatch
        for _ in 0..<8 {
            if show.isHittable { break }
            list.swipeUp()
        }
        show.tap()
        let episodeMenu = app.buttons["More actions for One Year Later"]
        XCTAssertTrue(episodeMenu.waitForExistence(timeout: 3), app.debugDescription)
        episodeMenu.tap()
        XCTAssertTrue(app.buttons["Pause"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["download-open-in"].exists, "Incomplete downloads cannot be exported.")
        let pause = try XCTUnwrap(app.buttons.matching(
            NSPredicate(format: "label == %@", "Pause")
        ).allElementsBoundByIndex.last(where: \.isHittable))
        pause.tap()
        XCTAssertTrue(showPage("Andor").exists)
        XCTAssertTrue(app.staticTexts["E2 · Episode 2"].exists)
        app.collectionViews.buttons["More actions"].tap()
        app.buttons["Remove"].tap()
        XCTAssertTrue(app.buttons["Remove 3 Episodes"].waitForExistence(timeout: 3), app.debugDescription)
        if app.buttons["Cancel"].exists {
            app.buttons["Cancel"].tap()
        } else {
            app.otherElements["PopoverDismissRegion"].tap()
        }
        XCTAssertTrue(app.staticTexts["E2 · Episode 2"].exists)
        app.collectionViews.buttons["More actions"].tap()
        app.buttons["Remove"].tap()
        let confirmation = app.buttons["Remove 3 Episodes"]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 3))
        confirmation.tap()
        XCTAssertTrue(app.navigationBars["Downloads"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(app.buttons["More actions for Andor"].exists)
    }

    func testCompletedEpisodeDetailsRemainNavigableAcrossRepeatedPushes() {
        app.terminate()
        app.launchArguments = ["--downloads-interaction-fixture", "--download-details"]
        app.launch()
        for _ in 0..<4 {
            let show = app.buttons.matching(NSPredicate(
                format: "label BEGINSWITH %@", "Downloaded Show 12"
            )).firstMatch
            XCTAssertTrue(show.waitForExistence(timeout: 10), app.debugDescription)
            show.tap()
            XCTAssertTrue(showPage("Downloaded Show 12").waitForExistence(timeout: 3))
            let episode = app.buttons.matching(NSPredicate(
                format: "label BEGINSWITH %@", "E12 · Episode 12"
            )).firstMatch
            XCTAssertTrue(episode.waitForExistence(timeout: 3), app.debugDescription)
            episode.tap()
            XCTAssertTrue(
                app.staticTexts["Downloaded episode fixture details."].waitForExistence(timeout: 5),
                app.debugDescription
            )
            backButton(to: "Downloaded Show 12").tap()
            XCTAssertTrue(showPage("Downloaded Show 12").waitForExistence(timeout: 3))
            backButton(to: "Downloads").tap()
            XCTAssertTrue(app.navigationBars["Downloads"].waitForExistence(timeout: 3))
        }
    }

    private func openEditableShow() {
        app.terminate()
        app.launchArguments = ["--downloads-interaction-fixture", "--download-details", "--download-edit"]
        app.launch()
        let show = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Andor")).firstMatch
        XCTAssertTrue(show.waitForExistence(timeout: 10))
        show.tap()
        XCTAssertTrue(showPage("Andor").waitForExistence(timeout: 5), app.debugDescription)
    }

    private func showPage(_ title: String) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(
            format: "identifier == %@ AND label == %@", "download-show-title", title
        )).firstMatch
    }

    private func dismissRemovalConfirmation() {
        if app.buttons["Cancel"].exists {
            app.buttons["Cancel"].tap()
        } else {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.9)).tap()
        }
    }

    private func backButton(to title: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(
            format: "identifier == %@ OR label == %@ OR label == %@",
            "BackButton", title, "Back"
        )).firstMatch
    }
}
