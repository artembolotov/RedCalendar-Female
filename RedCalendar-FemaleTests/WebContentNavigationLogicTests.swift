//
//  WebContentNavigationLogicTests.swift
//  RedCalendar-FemaleTests
//

import XCTest
@testable import RedCalendar_Female

final class WebContentNavigationLogicTests: XCTestCase {

    func testClearanceDropsTheHomeIndicatorAlreadyInsideTheBar() {
        XCTAssertEqual(
            WebContentBottomInset.clearance(homeIndicator: 34, reserved: 100),
            66
        )
        XCTAssertEqual(
            WebContentBottomInset.clearance(homeIndicator: 34, reserved: 34),
            34
        )
        XCTAssertEqual(
            WebContentBottomInset.clearance(homeIndicator: 34, reserved: 0),
            34
        )
    }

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

    // MARK: - Nil target frame (target=_blank vs JS location)

    func testNilFrameLinkActivationHTTPSOpensExternally() {
        XCTAssertEqual(
            WebContentNavigationLogic.nilTargetFrameAction(
                for: URL(string: "https://example.com/article")!,
                isLinkActivation: true
            ),
            .openExternally
        )
    }

    func testNilFrameJavaScriptLocationLoadsInPlace() {
        // Language <select onchange="window.location.href=…"> is not a link activation.
        XCTAssertEqual(
            WebContentNavigationLogic.nilTargetFrameAction(
                for: URL(string: "https://calendar.red/ru/privacy")!,
                isLinkActivation: false
            ),
            .loadInPlace
        )
    }

    func testNilFrameJavascriptSchemeStaysCancelled() {
        XCTAssertEqual(
            WebContentNavigationLogic.nilTargetFrameAction(
                for: URL(string: "javascript:void(0)")!,
                isLinkActivation: true
            ),
            .cancel
        )
        XCTAssertEqual(
            WebContentNavigationLogic.nilTargetFrameAction(
                for: URL(string: "javascript:void(0)")!,
                isLinkActivation: false
            ),
            .cancel
        )
    }

    func testNilFrameMailtoStillOpensExternally() {
        XCTAssertEqual(
            WebContentNavigationLogic.nilTargetFrameAction(
                for: URL(string: "mailto:support@calendar.red")!,
                isLinkActivation: true
            ),
            .openExternally
        )
        XCTAssertEqual(
            WebContentNavigationLogic.nilTargetFrameAction(
                for: URL(string: "mailto:support@calendar.red")!,
                isLinkActivation: false
            ),
            .openExternally
        )
    }
}
