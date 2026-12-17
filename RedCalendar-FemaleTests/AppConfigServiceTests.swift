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

    // MARK: - normalizeTipsBaseUrl

    func testNormalizeKeepsHTTPSAndTrimsWhitespace() {
        XCTAssertEqual(
            AppConfigService.normalizeTipsBaseUrl("  https://redcalendar-tips.bolotov.dev  "),
            "https://redcalendar-tips.bolotov.dev"
        )
        XCTAssertEqual(
            AppConfigService.normalizeTipsBaseUrl("https://redcalendar-tips.bolotov.dev"),
            "https://redcalendar-tips.bolotov.dev"
        )
    }

    func testNormalizeHidesEmptyHttpAndNonURLs() {
        XCTAssertEqual(AppConfigService.normalizeTipsBaseUrl(""), "")
        XCTAssertEqual(AppConfigService.normalizeTipsBaseUrl("   "), "")
        XCTAssertEqual(AppConfigService.normalizeTipsBaseUrl("http://redcalendar-tips.bolotov.dev"), "")
        XCTAssertEqual(AppConfigService.normalizeTipsBaseUrl("javascript:alert(1)"), "")
        XCTAssertEqual(AppConfigService.normalizeTipsBaseUrl("not a url"), "")
    }

    func testNormalizeAcceptsHTTPSCaseInsensitively() {
        XCTAssertEqual(
            AppConfigService.normalizeTipsBaseUrl("HTTPS://redcalendar-tips.bolotov.dev"),
            "HTTPS://redcalendar-tips.bolotov.dev"
        )
    }

    // MARK: - tipsBaseUrl read path

    func testTipsBaseUrlGetterNormalisesStoredNonHTTPS() {
        defaults.set("http://redcalendar-tips.bolotov.dev", forKey: "appConfig.tipsUrl")
        XCTAssertEqual(service.tipsBaseUrl, "")
    }

    func testTipsBaseUrlGetterReturnsStoredHTTPS() {
        defaults.set("https://redcalendar-tips.bolotov.dev", forKey: "appConfig.tipsUrl")
        XCTAssertEqual(service.tipsBaseUrl, "https://redcalendar-tips.bolotov.dev")
    }

    // MARK: - needsRefresh

    func testNeedsRefreshWhenNeverFetched() {
        XCTAssertTrue(service.needsRefresh(interval: 3600, now: Date()))
    }

    func testNeedsRefreshWhenOlderThanInterval() {
        let fetchedAt = Date(timeIntervalSince1970: 1_000_000)
        service.setTipsBaseUrl("https://redcalendar-tips.bolotov.dev", fetchedAt: fetchedAt)
        let now = fetchedAt.addingTimeInterval(3600)
        XCTAssertTrue(service.needsRefresh(interval: 3600, now: now))
    }

    func testNeedsRefreshFalseInsideInterval() {
        let fetchedAt = Date(timeIntervalSince1970: 1_000_000)
        service.setTipsBaseUrl("https://redcalendar-tips.bolotov.dev", fetchedAt: fetchedAt)
        let now = fetchedAt.addingTimeInterval(3599)
        XCTAssertFalse(service.needsRefresh(interval: 3600, now: now))
    }

    // MARK: - tipsPage assembly

    func testTipsPageBuildsGirlsAndAdultUnderBase() {
        let base = "https://redcalendar-tips.bolotov.dev/"
        let girls = Constants.URLs.tipsPage(base: base, age: .under18)
        let adult = Constants.URLs.tipsPage(base: base, age: .adult18Plus)
        XCTAssertNotNil(girls)
        XCTAssertNotNil(adult)
        XCTAssertTrue(girls!.absoluteString.hasSuffix("/girls/"))
        XCTAssertTrue(adult!.absoluteString.hasSuffix("/adult/"))
        XCTAssertTrue(girls!.absoluteString.hasPrefix("https://redcalendar-tips.bolotov.dev/"))
        XCTAssertNil(Constants.URLs.tipsPage(base: base, age: .unknown))
        XCTAssertNil(Constants.URLs.tipsPage(base: "", age: .under18))
        XCTAssertNil(Constants.URLs.tipsPage(base: "http://example.com", age: .adult18Plus))
    }

    func testTipsPageIncludesPreferredContentLocale() {
        let base = "https://redcalendar-tips.bolotov.dev"
        let girls = Constants.URLs.tipsPage(base: base, age: .under18)
        XCTAssertNotNil(girls)
        let locale = Bundle.main.preferredLocalizations.first == "ru" ? "ru" : "en"
        XCTAssertEqual(
            girls!.absoluteString,
            "https://redcalendar-tips.bolotov.dev/\(locale)/girls/"
        )
        let adult = Constants.URLs.tipsPage(base: base, age: .adult18Plus)
        XCTAssertEqual(
            adult!.absoluteString,
            "https://redcalendar-tips.bolotov.dev/\(locale)/adult/"
        )
    }

    func testTipsPageNilForUnknownAgeEvenWithValidBase() {
        let base = "https://redcalendar-tips.bolotov.dev"
        XCTAssertNil(Constants.URLs.tipsPage(base: base, age: .unknown))
        XCTAssertNotNil(Constants.URLs.tipsPage(base: base, age: .under18))
        XCTAssertNotNil(Constants.URLs.tipsPage(base: base, age: .adult18Plus))
    }

    func testTipsAudiencePath() {
        XCTAssertNil(AgeAccessLevel.unknown.tipsAudiencePath)
        XCTAssertEqual(AgeAccessLevel.under18.tipsAudiencePath, "girls")
        XCTAssertEqual(AgeAccessLevel.adult18Plus.tipsAudiencePath, "adult")
    }

    // MARK: - tipsLaunch (Home Tips row)

    func testTipsLaunchRequiresDateOfBirthWhenUnknown() {
        let base = "https://redcalendar-tips.bolotov.dev"
        XCTAssertEqual(
            Constants.URLs.tipsLaunch(base: base, dateOfBirth: nil),
            .requireDateOfBirth
        )
        XCTAssertEqual(
            Constants.URLs.tipsLaunch(base: base, dateOfBirth: "not-a-date"),
            .requireDateOfBirth
        )
    }

    func testTipsLaunchOpensAgeSpecificURLWhenDOBKnown() {
        let base = "https://redcalendar-tips.bolotov.dev"
        let locale = Bundle.main.preferredLocalizations.first == "ru" ? "ru" : "en"

        switch Constants.URLs.tipsLaunch(base: base, dateOfBirth: "2015-01-01") {
        case .open(let url, let titleKey):
            XCTAssertEqual(url.absoluteString, "\(base)/\(locale)/girls/")
            XCTAssertEqual(titleKey, "WebContent.Tips.Girls.Title")
        case .requireDateOfBirth:
            XCTFail("under-18 DOB should open girls Tips")
        }

        switch Constants.URLs.tipsLaunch(base: base, dateOfBirth: "1990-01-01") {
        case .open(let url, let titleKey):
            XCTAssertEqual(url.absoluteString, "\(base)/\(locale)/adult/")
            XCTAssertEqual(titleKey, "WebContent.Tips.Adult.Title")
        case .requireDateOfBirth:
            XCTFail("adult DOB should open adult Tips")
        }
    }

    func testTipsLaunchRequiresDateOfBirthWhenBaseUnusable() {
        XCTAssertEqual(
            Constants.URLs.tipsLaunch(base: "", dateOfBirth: "1990-01-01"),
            .requireDateOfBirth
        )
        XCTAssertEqual(
            Constants.URLs.tipsLaunch(base: "http://example.com", dateOfBirth: "1990-01-01"),
            .requireDateOfBirth
        )
    }
}
