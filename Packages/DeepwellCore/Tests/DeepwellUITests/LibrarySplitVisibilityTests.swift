import SwiftUI
import XCTest
@testable import DeepwellUI

final class LibrarySplitVisibilityTests: XCTestCase {
    func testSelectingAnItemCollapsesToDetailOnly() {
        XCTAssertEqual(
            LibrarySplitVisibility.afterSelectionChange(hasSelection: true, current: .all),
            .detailOnly
        )
        XCTAssertEqual(
            LibrarySplitVisibility.afterSelectionChange(hasSelection: true, current: .doubleColumn),
            .detailOnly
        )
    }

    func testClearingSelectionPreservesCurrentVisibility() {
        XCTAssertEqual(
            LibrarySplitVisibility.afterSelectionChange(hasSelection: false, current: .all),
            .all
        )
        XCTAssertEqual(
            LibrarySplitVisibility.afterSelectionChange(hasSelection: false, current: .doubleColumn),
            .doubleColumn
        )
    }

    func testOpeningAReadableNudgeCollapsesToDetailOnly() {
        XCTAssertEqual(
            LibrarySplitVisibility.afterOpenNudge(hasReadableItem: true),
            .detailOnly
        )
    }

    func testOpeningAnUnreadableNudgeShowsAllColumns() {
        XCTAssertEqual(
            LibrarySplitVisibility.afterOpenNudge(hasReadableItem: false),
            .all
        )
    }

    func testFocusingSidebarAlwaysShowsAllColumns() {
        XCTAssertEqual(
            LibrarySplitVisibility.afterFocusPane(.sidebar, current: .detailOnly),
            .all
        )
        XCTAssertEqual(
            LibrarySplitVisibility.afterFocusPane(.sidebar, current: .doubleColumn),
            .all
        )
        XCTAssertEqual(
            LibrarySplitVisibility.afterFocusPane(.sidebar, current: .all),
            .all
        )
    }

    func testFocusingListRevealsColumnsWhenCollapsedAndPreservesOpenLayouts() {
        XCTAssertEqual(
            LibrarySplitVisibility.afterFocusPane(.list, current: .detailOnly),
            .all
        )
        XCTAssertEqual(
            LibrarySplitVisibility.afterFocusPane(.list, current: .doubleColumn),
            .doubleColumn
        )
        XCTAssertEqual(
            LibrarySplitVisibility.afterFocusPane(.list, current: .all),
            .all
        )
    }

    func testFocusingReaderLeavesVisibilityUnchanged() {
        XCTAssertEqual(
            LibrarySplitVisibility.afterFocusPane(.reader, current: .detailOnly),
            .detailOnly
        )
        XCTAssertEqual(
            LibrarySplitVisibility.afterFocusPane(.reader, current: .doubleColumn),
            .doubleColumn
        )
        XCTAssertEqual(
            LibrarySplitVisibility.afterFocusPane(.reader, current: .all),
            .all
        )
    }
}
