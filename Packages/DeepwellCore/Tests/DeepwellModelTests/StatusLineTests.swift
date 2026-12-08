import XCTest
import DeepwellModel

/// The Tagging footer in iOS Settings: the newest of several statuses, cut to one sentence.
final class StatusLineTests: XCTestCase {
    let early = Date(timeIntervalSince1970: 100), late = Date(timeIntervalSince1970: 200)

    func testNoStatusesGiveNil() {
        XCTAssertNil(StatusLine.latest([]))
        XCTAssertNil(StatusLine.latest([(nil, early), (nil, nil)]))
    }

    func testStatusWithoutDateIsIgnored() {
        XCTAssertNil(StatusLine.latest([("Tagged 3 items.", nil)]))
        XCTAssertEqual(StatusLine.latest([("Tagged 3 items.", nil), ("Saved 1 shared item.", early)]),
                       "Saved 1 shared item.")
    }

    func testNewerStatusWinsWhicheverOrder() {
        XCTAssertEqual(StatusLine.latest([("Capture.", early), ("Tagging.", late)]), "Tagging.")
        XCTAssertEqual(StatusLine.latest([("Capture.", late), ("Tagging.", early)]), "Capture.")
    }

    func testKeepsOnlyFirstSentence() {
        XCTAssertEqual(StatusLine.latest([("Saved 1 shared item. 1 unreadable share(s) set aside.", early)]),
                       "Saved 1 shared item.")
    }

    func testSemicolonClauseIsOneSentence() {
        let s = "Saved 2 magazine issues; your Mac splits them into articles."
        XCTAssertEqual(StatusLine.firstSentence(s), s)
    }

    func testDecimalPointDoesNotEndSentence() {
        XCTAssertEqual(StatusLine.firstSentence("Gemini 3.8 refused the request. Try later."),
                       "Gemini 3.8 refused the request.")
    }

    func testOtherTerminatorsAndNoTerminator() {
        XCTAssertEqual(StatusLine.firstSentence("Offline! Will retry."), "Offline!")
        XCTAssertEqual(StatusLine.firstSentence("  Tagging paused  "), "Tagging paused")
    }
}
