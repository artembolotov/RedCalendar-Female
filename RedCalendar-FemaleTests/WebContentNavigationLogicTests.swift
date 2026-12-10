//
//  WebContentNavigationLogicTests.swift
//  RedCalendar-FemaleTests
//

import XCTest
@testable import RedCalendar_Female

final class WebContentNavigationLogicTests: XCTestCase {

    // MARK: - Failure classification

    func testCancelledErrorClearsLoadingOnlyWhenWebViewIdle() {
        let cancelled = NSError(
            domain: NSURLErrorDomain,
            code: NSURLErrorCancelled,
            userInfo: nil
        )

        XCTAssertEqual(
            WebContentNavigationLogic.failureOutcome(
                error: cancelled,
                webViewStillLoading: false
            ),
            .ignoreCancelled(clearLoading: true)
        )
        XCTAssertEqual(
            WebContentNavigationLogic.failureOutcome(
                error: cancelled,
                webViewStillLoading: true
            ),
            .ignoreCancelled(clearLoading: false)
        )
    }

    func testRealLoadErrorIsFailed() {
        let offline = NSError(
            domain: NSURLErrorDomain,
            code: NSURLErrorNotConnectedToInternet,
            userInfo: nil
        )
        XCTAssertEqual(
            WebContentNavigationLogic.failureOutcome(
                error: offline,
                webViewStillLoading: false
            ),
            .failed
        )

        let other = NSError(domain: "WebKitErrorDomain", code: 102, userInfo: nil)
        XCTAssertEqual(
            WebContentNavigationLogic.failureOutcome(
                error: other,
                webViewStillLoading: true
            ),
            .failed
        )
    }

    // MARK: - Reload after failed first load

    func testPrefersLoadWhenWebViewHasNoURL() {
        XCTAssertTrue(WebContentNavigationLogic.prefersLoadOverReload(currentURL: nil))
    }

    func testPrefersReloadWhenWebViewHasCommittedURL() {
        let url = URL(string: "https://redcalendar-tips.bolotov.dev/en/adult/")!
        XCTAssertFalse(WebContentNavigationLogic.prefersLoadOverReload(currentURL: url))
    }

    // MARK: - Link disposition

    func testHTTPAndHTTPSStayInWebView() {
        XCTAssertEqual(
            WebContentNavigationLogic.disposition(for: URL(string: "https://example.com/tips")!),
            .allow
        )
        XCTAssertEqual(
            WebContentNavigationLogic.disposition(for: URL(string: "http://example.com/tips")!),
            .allow
        )
        XCTAssertEqual(
            WebContentNavigationLogic.disposition(for: URL(string: "about:blank")!),
            .allow
        )
    }

    func testMailtoAndTelOpenExternally() {
        XCTAssertEqual(
            WebContentNavigationLogic.disposition(for: URL(string: "mailto:support@calendar.red")!),
            .openExternally
        )
        XCTAssertEqual(
            WebContentNavigationLogic.disposition(for: URL(string: "tel:+10001112233")!),
            .openExternally
        )
        XCTAssertEqual(
            WebContentNavigationLogic.disposition(
                for: URL(string: "itms-apps://apps.apple.com/app/id1535523842")!
            ),
            .openExternally
        )
    }

    func testJavascriptAndFileAreCancelled() {
        XCTAssertEqual(
            WebContentNavigationLogic.disposition(for: URL(string: "javascript:void(0)")!),
            .cancel
        )
        XCTAssertEqual(
            WebContentNavigationLogic.disposition(for: URL(string: "file:///tmp/x.html")!),
            .cancel
        )
    }

    // MARK: - New window (target=_blank)

    func testNewWindowHTTPSOpensExternally() {
        XCTAssertEqual(
            WebContentNavigationLogic.disposition(
                for: URL(string: "https://example.com/article")!,
                opensNewWindow: true
            ),
            .openExternally
        )
    }

    func testSameFrameHTTPSStaysInWebView() {
        XCTAssertEqual(
            WebContentNavigationLogic.disposition(
                for: URL(string: "https://example.com/article")!,
                opensNewWindow: false
            ),
            .allow
        )
    }

    func testNewWindowJavascriptStaysCancelled() {
        XCTAssertEqual(
            WebContentNavigationLogic.disposition(
                for: URL(string: "javascript:void(0)")!,
                opensNewWindow: true
            ),
            .cancel
        )
    }

    func testNewWindowMailtoStillOpensExternally() {
        XCTAssertEqual(
            WebContentNavigationLogic.disposition(
                for: URL(string: "mailto:support@calendar.red")!,
                opensNewWindow: true
            ),
            .openExternally
        )
    }
}
