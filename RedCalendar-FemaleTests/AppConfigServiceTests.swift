//
//  AppConfigServiceTests.swift
//  RedCalendar-FemaleTests
//

import XCTest
@testable import RedCalendar_Female

final class AppConfigServiceTests: XCTestCase {

    private var suiteName: String!
    private var defaults: UserDefaults!
    private var service: AppConfigService!

    override func setUp() {
        super.setUp()
        suiteName = "AppConfigServiceTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
        service = AppConfigService(defaults: defaults)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        service = nil
        defaults = nil
        suiteName = nil
        super.tearDown()
    }

    // MARK: - normalizeTipsUrl

    func testNormalizeKeepsHTTPSAndTrimsWhitespace() {
        XCTAssertEqual(
            AppConfigService.normalizeTipsUrl("  https://calendar.red/ru/tips  "),
            "https://calendar.red/ru/tips"
        )
        XCTAssertEqual(
            AppConfigService.normalizeTipsUrl("https://calendar.red/ru/tips"),
            "https://calendar.red/ru/tips"
        )
    }

    func testNormalizeHidesEmptyHttpAndNonURLs() {
        XCTAssertEqual(AppConfigService.normalizeTipsUrl(""), "")
        XCTAssertEqual(AppConfigService.normalizeTipsUrl("   "), "")
        XCTAssertEqual(AppConfigService.normalizeTipsUrl("http://calendar.red/ru/tips"), "")
        XCTAssertEqual(AppConfigService.normalizeTipsUrl("javascript:alert(1)"), "")
        XCTAssertEqual(AppConfigService.normalizeTipsUrl("not a url"), "")
    }

    func testNormalizeAcceptsHTTPSCaseInsensitively() {
        XCTAssertEqual(
            AppConfigService.normalizeTipsUrl("HTTPS://calendar.red/ru/tips"),
            "HTTPS://calendar.red/ru/tips"
        )
    }

    // MARK: - tipsUrl read path

    func testTipsUrlGetterNormalisesStoredNonHTTPS() {
        defaults.set("http://calendar.red/ru/tips", forKey: "appConfig.tipsUrl")
        XCTAssertEqual(service.tipsUrl, "")
    }

    func testTipsUrlGetterReturnsStoredHTTPS() {
        defaults.set("https://calendar.red/ru/tips", forKey: "appConfig.tipsUrl")
        XCTAssertEqual(service.tipsUrl, "https://calendar.red/ru/tips")
    }

    // MARK: - needsRefresh

    func testNeedsRefreshWhenNeverFetched() {
        XCTAssertTrue(service.needsRefresh(interval: 3600, now: Date()))
    }

    func testNeedsRefreshWhenOlderThanInterval() {
        let fetchedAt = Date(timeIntervalSince1970: 1_000_000)
        service.setTipsUrl("https://calendar.red/ru/tips", fetchedAt: fetchedAt)
        let now = fetchedAt.addingTimeInterval(3600)
        XCTAssertTrue(service.needsRefresh(interval: 3600, now: now))
    }

    func testNeedsRefreshFalseInsideInterval() {
        let fetchedAt = Date(timeIntervalSince1970: 1_000_000)
        service.setTipsUrl("https://calendar.red/ru/tips", fetchedAt: fetchedAt)
        let now = fetchedAt.addingTimeInterval(3599)
        XCTAssertFalse(service.needsRefresh(interval: 3600, now: now))
    }
}
