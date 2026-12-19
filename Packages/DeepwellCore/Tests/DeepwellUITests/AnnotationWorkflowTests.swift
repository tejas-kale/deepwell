import XCTest
import DeepwellModel
import DeepwellLibrary
import DeepwellIndex
@testable import DeepwellUI

final class AnnotationWorkflowTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("dw-ui-ann-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    func testUTF16ToCharacterAnchorHandlesASCIIAndEmoji() throws {
        let text = "Hi 👋🏽 café world"
        let ns = text as NSString
        let utf16Range = ns.range(of: "café")
        let anchor = try XCTUnwrap(AnnotationTextRange.anchor(blockIndex: 3, utf16Range: utf16Range, in: text))

        XCTAssertEqual(anchor.blockIndex, 3)
        XCTAssertEqual(anchor.quote, "café")
        XCTAssertEqual(anchor.start, 5)
        XCTAssertEqual(anchor.end, 9)

        let resolved = try XCTUnwrap(AnnotationTextRange.characterRange(for: anchor, in: text))
        XCTAssertEqual(resolved, 5..<9)
    }

    func testCharacterRangeFallsBackToQuoteSearchWhenOffsetShifts() throws {
        let anchor = AnnotationAnchor(blockIndex: 0, start: 0, end: 6, quote: "marked")
        let shiftedText = "Prefix before marked phrase."
        let resolved = try XCTUnwrap(AnnotationTextRange.characterRange(for: anchor, in: shiftedText))
        let startIdx = shiftedText.index(shiftedText.startIndex, offsetBy: resolved.lowerBound)
        let endIdx = shiftedText.index(shiftedText.startIndex, offsetBy: resolved.upperBound)
        XCTAssertEqual(String(shiftedText[startIdx..<endIdx]), "marked")
    }

    func testAnnotationBlockMarkAppliesBackgroundAndOptionalLink() {
        let ann = Annotation(
            id: "ann-42",
            itemID: "item-1",
            anchor: AnnotationAnchor(blockIndex: 1, start: 4, end: 11, quote: "passage")
        )
        let overlay = AnnotationOverlay(annotations: [ann], focusedAnnotationID: "ann-42")
        let mark = AnnotationBlockMark(overlay, block: 1)
        XCTAssertNotNil(mark)

        var attr = AttributedString("The passage is here.")
        mark?.apply(to: &attr, attachLinks: true)
        let start = attr.characters.index(attr.startIndex, offsetBy: 4)
        let end = attr.characters.index(attr.startIndex, offsetBy: 11)
        XCTAssertNotNil(attr[start..<end].backgroundColor)
        XCTAssertEqual(attr[start..<end].link, URL(string: "deepwell-annotation://ann-42"))

        var narratingAttr = AttributedString("The passage is here.")
        mark?.apply(to: &narratingAttr, attachLinks: false)
        let nStart = narratingAttr.characters.index(narratingAttr.startIndex, offsetBy: 4)
        let nEnd = narratingAttr.characters.index(narratingAttr.startIndex, offsetBy: 11)
        XCTAssertNotNil(narratingAttr[nStart..<nEnd].backgroundColor)
        XCTAssertNil(narratingAttr[nStart..<nEnd].link)
    }

    @MainActor
    func testArticleAnnotationsWorkflowCreateReopenEditRemoveJumpAndScope() throws {
        let artA = Item(id: "article-a", type: .article, title: "First Article")
        let artB = Item(id: "magazine-b", type: .magazineArticle, title: "Magazine Feature")
        try ItemFileWriter.write(ItemDocument(item: artA, body: "First paragraph.\n\nSecond paragraph."), into: tempDir)
        try ItemFileWriter.write(ItemDocument(item: artB, body: "Magazine opening line."), into: tempDir)

        let index = try LibraryIndex()
        try LibrarySync(root: tempDir, index: index).sync()

        let modelA = ArticleAnnotationsModel(itemID: artA.id, library: tempDir, index: index)
        let modelB = ArticleAnnotationsModel(itemID: artB.id, library: tempDir, index: index)

        let hA = try XCTUnwrap(modelA.addHighlight(
            anchor: AnnotationAnchor(blockIndex: 1, start: 0, end: 6, quote: "Second"),
            note: "Initial thought"
        ))
        let nA = try XCTUnwrap(modelA.addArticleNote("Overall reflection on A"))
        _ = try XCTUnwrap(modelB.addHighlight(
            anchor: AnnotationAnchor(blockIndex: 0, start: 0, end: 8, quote: "Magazine"),
            note: "Magazine insight"
        ))

        // Scoped strictly to each article
        XCTAssertEqual(Set(modelA.annotations.map(\.id)), Set([hA.id, nA.id]))
        XCTAssertEqual(modelB.annotations.count, 1)

        // Jump to passage sets scrollTarget to exact block
        modelA.jumpTo(hA)
        XCTAssertEqual(modelA.scrollTarget?.blockIndex, 1)
        XCTAssertEqual(modelA.focusedAnnotationID, hA.id)

        // Edit note
        _ = modelA.updateNote(annotationID: hA.id, note: "Edited on Mac")
        XCTAssertEqual(modelA.annotations.first(where: { $0.id == hA.id })?.note, "Edited on Mac")

        // Reopen in a fresh model instance
        let reopenedA = ArticleAnnotationsModel(itemID: artA.id, library: tempDir, index: index)
        XCTAssertEqual(reopenedA.annotations.first(where: { $0.id == hA.id })?.note, "Edited on Mac")
        XCTAssertEqual(reopenedA.annotations.count, 2)

        // Library-wide search finds magazine B's annotation even from outside B
        let librarySearch = LibraryAnnotationsModel(index: index, library: tempDir)
        librarySearch.searchText = "Magazine insight"
        XCTAssertEqual(librarySearch.results.count, 1)
        XCTAssertEqual(librarySearch.results[0].annotation.itemID, artB.id)
        XCTAssertEqual(librarySearch.results[0].itemTitle, "Magazine Feature")
        XCTAssertEqual(librarySearch.results[0].annotation.anchor?.blockIndex, 0)

        // Remove annotation
        reopenedA.delete(annotationID: nA.id)
        XCTAssertEqual(reopenedA.annotations.map(\.id), [hA.id])
    }

    func testSelectableTextBlockPreservesNativeHighlightAndNarrationBackgrounds() throws {
        let text = "The quick brown fox jumps over the lazy dog."
        let ann = Annotation(
            id: "ann-1",
            itemID: "item-1",
            anchor: AnnotationAnchor(blockIndex: 0, start: 4, end: 15, quote: "quick brown")
        )
        let overlay = AnnotationOverlay(annotations: [ann], focusedAnnotationID: "ann-1")
        let annMark = try XCTUnwrap(AnnotationBlockMark(overlay, block: 0))

        var attr = AttributedString(text)
        annMark.apply(to: &attr, attachLinks: false)

        // Also apply a narration active-word tint on "jumps" (20..<25)
        let narrationStart = attr.characters.index(attr.startIndex, offsetBy: 20)
        let narrationEnd = attr.characters.index(attr.startIndex, offsetBy: 25)
        attr[narrationStart..<narrationEnd].backgroundColor = Ayu.accent.opacity(0.32)

        let rendered = SelectableTextBlock.makeNSAttributedString(attr, style: .body)
        let highlightBg = rendered.attribute(.backgroundColor, at: 6, effectiveRange: nil)
        let narrationBg = rendered.attribute(.backgroundColor, at: 21, effectiveRange: nil)
        let plainBg = rendered.attribute(.backgroundColor, at: 0, effectiveRange: nil)

        XCTAssertNotNil(highlightBg, "Saved highlight tint must survive the NSAttributedString bridge")
        XCTAssertNotNil(narrationBg, "Narration tint must survive the NSAttributedString bridge")
        XCTAssertNil(plainBg)
    }

    func testAnnotationScrollPositionKeepsEdgePassagesInViewInsideLongParagraph() throws {
        let blockMinY: CGFloat = 200
        let blockHeight: CGFloat = 2400
        let viewport: CGFloat = 600
        let contentHeight: CGFloat = 3200

        // Passage near the start of a tall paragraph
        let startFraction: CGFloat = 0.02
        let startPassageY = blockMinY + blockHeight * startFraction
        let startOffset = try XCTUnwrap(AnnotationScrollPosition.targetOffset(
            blockMinY: blockMinY,
            blockHeight: blockHeight,
            passageFraction: startFraction,
            viewport: viewport,
            contentHeight: contentHeight
        ))
        XCTAssertGreaterThanOrEqual(startPassageY, startOffset)
        XCTAssertLessThanOrEqual(startPassageY, startOffset + viewport)

        // Passage near the end of the same tall paragraph (centring the block would leave this off screen)
        let endFraction: CGFloat = 0.95
        let endPassageY = blockMinY + blockHeight * endFraction
        let endOffset = try XCTUnwrap(AnnotationScrollPosition.targetOffset(
            blockMinY: blockMinY,
            blockHeight: blockHeight,
            passageFraction: endFraction,
            viewport: viewport,
            contentHeight: contentHeight
        ))
        XCTAssertGreaterThanOrEqual(endPassageY, endOffset)
        XCTAssertLessThanOrEqual(endPassageY, endOffset + viewport)
        XCTAssertGreaterThan(endOffset, startOffset + viewport)
    }

    @MainActor
    func testBookAnnotationsOverlayScopesToChapterAndJumpCarriesChapter() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dw-ui-book-ann-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let model = ArticleAnnotationsModel(itemID: "book-1", library: dir)
        let h0 = try XCTUnwrap(model.addHighlight(anchor: AnnotationAnchor(blockIndex: 0, start: 0, end: 5, quote: "First", chapter: 0)))
        let h2 = try XCTUnwrap(model.addHighlight(anchor: AnnotationAnchor(blockIndex: 0, start: 0, end: 5, quote: "Third", chapter: 2)))

        let ch0Overlay = model.overlay(forChapter: 0)
        XCTAssertEqual(ch0Overlay.spansByBlock[0]?.map(\.annotationID), [h0.id])
        let ch1Overlay = model.overlay(forChapter: 1)
        XCTAssertTrue(ch1Overlay.spansByBlock.isEmpty)
        let ch2Overlay = model.overlay(forChapter: 2)
        XCTAssertEqual(ch2Overlay.spansByBlock[0]?.map(\.annotationID), [h2.id])

        model.jumpTo(h2)
        let targetID = try XCTUnwrap(model.scrollTarget?.id)
        XCTAssertEqual(model.scrollTarget?.chapter, 2)
        XCTAssertEqual(model.scrollTarget?.blockIndex, 0)
        XCTAssertEqual(model.scrollTarget?.annotationID, h2.id)

        // Consuming a different id does not clear the current target; consuming the matching id clears it.
        model.consumeScrollTarget(UUID())
        XCTAssertEqual(model.scrollTarget?.id, targetID)
        model.consumeScrollTarget(targetID)
        XCTAssertNil(model.scrollTarget)
    }
}
