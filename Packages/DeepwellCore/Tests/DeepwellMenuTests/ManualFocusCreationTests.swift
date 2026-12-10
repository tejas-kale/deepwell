import XCTest
import DeepwellModel
@testable import DeepwellMenu

/// Manual focus creation, issue 49. The sheet reads these results while captures are selected:
/// how far the draft sits from the inclusive limits, and whether creation is allowed.
final class ManualFocusCreationTests: XCTestCase {
    private let sizing = FocusSizing(minimum: 30, maximum: 45, wordsPerMinute: 100)

    func testBudgetStatesHowManyMinutesAreShortOrOver() {
        let items = [
            Item(id: "short", type: .article, title: "Short", durationMinutes: 20),
            Item(id: "minimum", type: .article, title: "Minimum", durationMinutes: 30),
            Item(id: "maximum", type: .article, title: "Maximum", durationMinutes: 45),
            Item(id: "over", type: .article, title: "Over", durationMinutes: 46),
        ]

        let under = ManualFocusPreview.evaluate(draft("Rail", ["short"]), items: items, sizing: sizing)
        XCTAssertEqual(under.remainingMinutes, 20)
        XCTAssertEqual(under.budget, .short(minutes: 10))
        XCTAssertEqual(under.budget.note, "10 more min needed")

        let atMinimum = ManualFocusPreview.evaluate(draft("Rail", ["minimum"]), items: items, sizing: sizing)
        XCTAssertEqual(atMinimum.budget, .withinRange)
        XCTAssertNil(atMinimum.budget.note)
        XCTAssertTrue(atMinimum.problems.isEmpty)

        let atMaximum = ManualFocusPreview.evaluate(draft("Rail", ["maximum"]), items: items, sizing: sizing)
        XCTAssertEqual(atMaximum.budget, .withinRange)
        XCTAssertNil(atMaximum.budget.note)
        XCTAssertTrue(atMaximum.problems.isEmpty)

        let above = ManualFocusPreview.evaluate(draft("Rail", ["over"]), items: items, sizing: sizing)
        XCTAssertEqual(above.remainingMinutes, 46)
        XCTAssertEqual(above.budget, .over(minutes: 1))
        XCTAssertEqual(above.budget.note, "1 min over the limit")

        let added = ManualFocusPreview.evaluate(draft("Rail", ["minimum", "short"]), items: items, sizing: sizing)
        XCTAssertEqual(added.remainingMinutes, 50)
        XCTAssertEqual(added.budget, .over(minutes: 5))
        XCTAssertEqual(added.budget.note, "5 min over the limit")
    }

    func testSearchFindsEligibleCapturesByTitleOrTag() {
        let captures = [
            MenuCandidate(id: "1", title: "Rust ownership", type: .article, tags: ["systems"], minutes: 20),
            MenuCandidate(id: "2", title: "City parks", type: .article, tags: ["Rust", "travel"], minutes: 15),
            MenuCandidate(id: "3", title: "Baking", type: .article, tags: ["food"], minutes: 10, summary: "rustic bread"),
        ]
        XCTAssertEqual(ManualFocusSearch.matching(captures, query: "  rust ").map(\.id), ["1", "2"])
        XCTAssertEqual(ManualFocusSearch.matching(captures, query: "").map(\.id), ["1", "2", "3"])
        XCTAssertEqual(ManualFocusSearch.matching(captures, query: "   ").map(\.id), ["1", "2", "3"])
        XCTAssertEqual(ManualFocusSearch.matching(captures, query: "bread").map(\.id), [])
        XCTAssertEqual(ManualFocusSearch.addLabel(for: captures[0]), "Add Rust ownership, 20 min left")
    }

    func testCreationSheetExplainsWhenItReplacesTheActiveFocus() {
        XCTAssertEqual(
            ManualFocusCopy.replacementNotice(hasActiveFocus: true, isEditing: false),
            "This replaces the active focus as Current Focus."
        )
        XCTAssertNil(ManualFocusCopy.replacementNotice(hasActiveFocus: false, isEditing: false))
        XCTAssertNil(ManualFocusCopy.replacementNotice(hasActiveFocus: true, isEditing: true))
    }

    func testTimeIndicatorUsesConfiguredLimits() {
        let configured = FocusSizing(minimum: 300, maximum: 360, wordsPerMinute: 230)
        XCTAssertEqual(ManualFocusCopy.timeIndicator(remainingMinutes: 0, limits: configured), "0 / 300–360 min")
        XCTAssertEqual(ManualFocusCopy.timeIndicator(remainingMinutes: 315, limits: configured), "315 / 300–360 min")
    }

    func testCapturePickerSelectsInOrderAndCancelsOnlyPendingPicks() {
        let captures = [
            MenuCandidate(id: "1", title: "Rust ownership", type: .article, tags: ["systems"], minutes: 20),
            MenuCandidate(id: "2", title: "City parks", type: .article, tags: ["travel"], minutes: 15),
            MenuCandidate(id: "3", title: "Urban trains", type: .article, tags: ["travel"], minutes: 25),
        ]
        var focusDraft = draft("Rail", ["1"])
        var picker = ManualFocusCapturePicker()

        XCTAssertEqual(picker.available(from: captures, excluding: focusDraft.itemIDs).map(\.id), ["2", "3"])

        picker.query = "travel"
        XCTAssertEqual(picker.available(from: captures, excluding: focusDraft.itemIDs).map(\.id), ["2", "3"])
        picker.toggle("3")
        picker.toggle("2")
        XCTAssertTrue(picker.isSelected("3"))
        XCTAssertTrue(picker.isSelected("2"))
        XCTAssertEqual(picker.pendingIDs, ["3", "2"])

        picker.cancel()
        XCTAssertEqual(picker.pendingIDs, [])
        XCTAssertEqual(picker.query, "")
        XCTAssertEqual(focusDraft.itemIDs, ["1"])

        picker.toggle("3")
        picker.toggle("2")
        picker.toggle("3")
        picker.toggle("3")
        XCTAssertEqual(picker.pendingIDs, ["2", "3"])

        picker.finish(into: &focusDraft)
        XCTAssertEqual(focusDraft.itemIDs, ["1", "2", "3"])
        XCTAssertEqual(picker.pendingIDs, [])
        XCTAssertEqual(picker.query, "")
    }

    func testConfirmedSelectionsCanBeReorderedAndRemoved() {
        var focusDraft = draft("Rail", ["1", "2", "3"])
        focusDraft.moveItem("1", by: -1)
        XCTAssertEqual(focusDraft.itemIDs, ["1", "2", "3"])

        focusDraft.moveItem("3", by: -1)
        XCTAssertEqual(focusDraft.itemIDs, ["1", "3", "2"])

        focusDraft.moveItem("1", by: 1)
        XCTAssertEqual(focusDraft.itemIDs, ["3", "1", "2"])

        focusDraft.removeItem("1")
        XCTAssertEqual(focusDraft.itemIDs, ["3", "2"])
    }

    func testMacLibraryMenuAutomaticOpensWeeklyMenuAndManualOpensNewFocus() {
        var flow = MacBuildFocusState()
        XCTAssertFalse(ManualFocusSheetActions.showsNewFocusInCurrentFocus(device: .mac))
        XCTAssertTrue(ManualFocusSheetActions.showsNewFocusInCurrentFocus(device: .iPhone))
        XCTAssertTrue(ManualFocusSheetActions.showsNewFocusInCurrentFocus(device: .iPad))

        // Automatic before menu is ready defers rebuild and opens Weekly Menu once ready.
        XCTAssertFalse(flow.triggerAutomatic(isReady: false))
        XCTAssertTrue(flow.browsingMenu)
        XCTAssertTrue(flow.pendingAutomatic)
        XCTAssertTrue(flow.flushPendingAutomatic(isReady: true))
        XCTAssertFalse(flow.pendingAutomatic)
        XCTAssertTrue(flow.browsingMenu)

        // Manual before the first focus snapshot arrives defers until snapshot is available.
        let clear = FocusSnapshot(queue: nil, revision: nil, choices: [], hasUnavailableVersions: false)
        XCTAssertFalse(flow.triggerManual(snapshot: nil, isSaving: false))
        XCTAssertNil(flow.manualDraft)
        XCTAssertTrue(flow.pendingManual)

        XCTAssertFalse(flow.flushPendingManual(snapshot: clear, isSaving: false))
        XCTAssertFalse(flow.pendingManual)
        XCTAssertEqual(flow.manualDraft?.isEditing, false)

        // Saving returns to Current Focus (exits Weekly Menu).
        flow.didSaveFocus()
        XCTAssertFalse(flow.browsingMenu)

        // Manual during a conflict reveals Current Focus so conflict resolution is visible.
        let when = Date(timeIntervalSince1970: 1_700_000_000)
        let manual = WeekQueue(weekStart: when, pickedAt: when, topic: "Manual", entries: [], manualID: UUID())
        let generated = WeekQueue(weekStart: when, pickedAt: when, topic: "Generated", entries: [], manualID: nil)
        let local = FocusVersion(id: UUID(), queue: manual, savedOnThisDevice: true)
        let other = FocusVersion(id: UUID(), queue: generated, savedOnThisDevice: false)
        let conflict = FocusSnapshot(queue: manual, revision: local.id, choices: [local, other], hasUnavailableVersions: false)

        flow.manualDraft = nil
        flow.browsingMenu = true
        XCTAssertTrue(flow.triggerManual(snapshot: conflict, isSaving: false))
        XCTAssertNil(flow.manualDraft)
        XCTAssertFalse(flow.browsingMenu)
    }

    func testCreationSheetActionsMatchEachPlatform() {
        let phone = ManualFocusSheetActions(device: .iPhone, purpose: .create, problems: ["Enter a title."])
        XCTAssertEqual(phone.title, "New Focus")
        XCTAssertEqual(phone.leading.title, "Cancel")
        XCTAssertEqual(phone.leading.symbolName, "xmark")
        XCTAssertTrue(phone.leading.isEnabled)
        XCTAssertEqual(phone.trailing.title, "Create Focus")
        XCTAssertEqual(phone.trailing.symbolName, "checkmark")
        XCTAssertFalse(phone.trailing.isEnabled)
        XCTAssertFalse(phone.usesBottomActionRow)
        XCTAssertEqual(ManualFocusSheetActions.newFocusTitle, "New Focus")
        XCTAssertEqual(ManualFocusSheetActions.newFocusSymbol, "plus")
        XCTAssertEqual(ManualFocusSheetActions.editFocusTitle, "Edit Focus")

        XCTAssertTrue(ManualFocusSheetActions(device: .iPhone, purpose: .create, problems: []).trailing.isEnabled)

        let pad = ManualFocusSheetActions(device: .iPad, purpose: .create, problems: [])
        XCTAssertNil(pad.leading.symbolName)
        XCTAssertEqual(pad.leading.title, "Cancel")
        XCTAssertNil(pad.trailing.symbolName)
        XCTAssertEqual(pad.trailing.title, "Create Focus")
        XCTAssertTrue(pad.trailing.isEnabled)
        XCTAssertFalse(pad.usesBottomActionRow)

        let mac = ManualFocusSheetActions(device: .mac, purpose: .create, problems: ["Enter a title."])
        XCTAssertEqual(mac.leading.title, "Cancel")
        XCTAssertNil(mac.leading.symbolName)
        XCTAssertEqual(mac.trailing.title, "Create Focus")
        XCTAssertFalse(mac.trailing.isEnabled)
        XCTAssertTrue(mac.usesBottomActionRow)

        let editing = ManualFocusSheetActions(device: .iPhone, purpose: .edit, problems: ["Enter a title."])
        XCTAssertEqual(editing.title, "Edit Current Focus")
        XCTAssertNil(editing.leading.symbolName)
        XCTAssertNil(editing.trailing.symbolName)
        XCTAssertEqual(editing.trailing.title, "Save")
        XCTAssertFalse(editing.trailing.isEnabled)
        XCTAssertFalse(editing.usesBottomActionRow)
        XCTAssertFalse(ManualFocusSheetActions(device: .mac, purpose: .edit, problems: []).usesBottomActionRow)
    }

    func testInvalidDraftDisablesTheiPhoneCreateTick() {
        let piece = Item(id: "piece", type: .article, title: "Piece", durationMinutes: 30)
        let invalid = ManualFocusPreview.evaluate(draft("  \n", []), items: [piece], sizing: sizing)
        let blocked = ManualFocusSheetActions(device: .iPhone, purpose: .create, problems: invalid.problems)
        XCTAssertEqual(blocked.leading.symbolName, "xmark")
        XCTAssertEqual(blocked.leading.title, "Cancel")
        XCTAssertTrue(blocked.leading.isEnabled)
        XCTAssertEqual(blocked.trailing.symbolName, "checkmark")
        XCTAssertEqual(blocked.trailing.title, "Create Focus")
        XCTAssertFalse(blocked.trailing.isEnabled)

        let ready = ManualFocusPreview.evaluate(draft("Rail", ["piece"]), items: [piece], sizing: sizing)
        XCTAssertTrue(ready.problems.isEmpty)
        XCTAssertTrue(ManualFocusSheetActions(device: .iPhone, purpose: .create, problems: ready.problems).trailing.isEnabled)
        XCTAssertFalse(ManualFocusSheetActions(device: .iPhone, purpose: .create, problems: ready.problems, saving: true).trailing.isEnabled)
        XCTAssertFalse(ManualFocusSheetActions(device: .iPhone, purpose: .create, problems: ready.problems, saving: true).leading.isEnabled)
    }

    func testCancelDiscardsAndASaveErrorKeepsTheDraft() {
        var discarded = ManualFocusSaveState()
        discarded.cancel()
        XCTAssertTrue(discarded.dismissed)
        XCTAssertNil(discarded.error)

        var failed = ManualFocusSaveState()
        failed.beginSave()
        failed.cancel()
        XCTAssertFalse(failed.dismissed)
        failed.endSave(error: "Current Focus changed again. Review the latest versions.")
        XCTAssertFalse(failed.dismissed)
        XCTAssertFalse(failed.saving)
        XCTAssertEqual(failed.error, "Current Focus changed again. Review the latest versions.")

        var saved = ManualFocusSaveState()
        saved.beginSave()
        saved.endSave(error: nil)
        XCTAssertTrue(saved.dismissed)
        XCTAssertNil(saved.error)
    }

    func testCreationStaysDisabledUntilTitleSelectionAndLimitsAreValid() {
        let piece = Item(id: "piece", type: .article, title: "Piece", durationMinutes: 30)
        let untitled = ManualFocusPreview.evaluate(draft("  \n", ["piece"]), items: [piece], sizing: sizing)
        XCTAssertEqual(untitled.guidance, ["Enter a title."])
        XCTAssertFalse(untitled.problems.isEmpty)

        let unselected = ManualFocusPreview.evaluate(draft("Rail", []), items: [piece], sizing: sizing)
        XCTAssertEqual(unselected.guidance, ["Add a capture."])
        XCTAssertFalse(unselected.problems.isEmpty)

        let short = Item(id: "piece", type: .article, title: "Piece", durationMinutes: 29)
        let under = ManualFocusPreview.evaluate(draft("Rail", ["piece"]), items: [short], sizing: sizing)
        XCTAssertEqual(under.guidance, [])
        XCTAssertEqual(under.problems, ["1 more min needed"])
        XCTAssertEqual(under.budget.note, "1 more min needed")
        XCTAssertEqual(under.budget, .short(minutes: 1))

        let long = Item(id: "piece", type: .article, title: "Piece", durationMinutes: 46)
        XCTAssertFalse(ManualFocusPreview.evaluate(draft("Rail", ["piece"]), items: [long], sizing: sizing).problems.isEmpty)
        XCTAssertTrue(ManualFocusPreview.evaluate(draft(" Rail ", ["piece"]), items: [piece], sizing: sizing).problems.isEmpty)
    }

    func testEditStaysWithTheManualListAndResolveStaysForConflicts() {
        let when = Date(timeIntervalSince1970: 1_700_000_000)
        let manual = WeekQueue(weekStart: when, pickedAt: when, topic: "Manual", entries: [], manualID: UUID())
        let generated = WeekQueue(weekStart: when, pickedAt: when, topic: "Generated", entries: [], manualID: nil)
        let clear = FocusSnapshot(queue: manual, revision: UUID(), choices: [], hasUnavailableVersions: false)
        XCTAssertTrue(clear.offersNewFocus)
        XCTAssertTrue(clear.offersEditFocus)
        XCTAssertFalse(clear.offersResolveFocusChanges)
        XCTAssertFalse(clear.needsFocusAttention)
        XCTAssertEqual(clear.newFocusDraft()?.isEditing, false)
        XCTAssertEqual(clear.editFocusDraft()?.isEditing, true)

        let picked = FocusSnapshot(queue: generated, revision: UUID(), choices: [], hasUnavailableVersions: false)
        XCTAssertTrue(picked.offersNewFocus)
        XCTAssertFalse(picked.offersEditFocus)
        XCTAssertNil(picked.editFocusDraft())
        XCTAssertNotNil(picked.newFocusDraft())

        let empty = FocusSnapshot(queue: nil, revision: nil, choices: [], hasUnavailableVersions: false)
        XCTAssertTrue(empty.offersNewFocus)
        XCTAssertFalse(empty.offersEditFocus)
        XCTAssertNotNil(empty.newFocusDraft())
        XCTAssertNil(empty.editFocusDraft())

        let local = FocusVersion(id: UUID(), queue: manual, savedOnThisDevice: true)
        let other = FocusVersion(id: UUID(), queue: generated, savedOnThisDevice: false)
        let conflict = FocusSnapshot(queue: manual, revision: local.id, choices: [local, other], hasUnavailableVersions: false)
        XCTAssertFalse(conflict.offersNewFocus)
        XCTAssertFalse(conflict.offersEditFocus)
        XCTAssertTrue(conflict.offersResolveFocusChanges)
        XCTAssertTrue(conflict.needsFocusAttention)
        XCTAssertNil(conflict.newFocusDraft())
        XCTAssertNil(conflict.editFocusDraft())

        let unavailable = FocusSnapshot(queue: manual, revision: UUID(), choices: [], hasUnavailableVersions: true)
        XCTAssertTrue(unavailable.needsFocusAttention)
    }

    private func draft(_ title: String, _ itemIDs: [String]) -> ManualFocusDraft {
        ManualFocusDraft(title: title, itemIDs: itemIDs, base: nil, original: nil)
    }
}
