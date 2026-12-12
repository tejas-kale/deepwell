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
}
