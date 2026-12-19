import XCTest
@testable import DeepwellModel

final class AnnotationTests: XCTestCase {
    func testOnlyArticlesAndMagazineArticlesSupportAnnotations() {
        XCTAssertTrue(ItemType.article.supportsAnnotations)
        XCTAssertTrue(ItemType.magazineArticle.supportsAnnotations)
        XCTAssertFalse(ItemType.youtube.supportsAnnotations)
        XCTAssertFalse(ItemType.podcast.supportsAnnotations)
    }

    func testAnnotationDocumentRoundTripsHighlightsNotesAndTombstones() throws {
        let t1 = Date(timeIntervalSince1970: 1_700_000_000)
        let t2 = Date(timeIntervalSince1970: 1_700_000_120)
        let t3 = Date(timeIntervalSince1970: 1_700_000_240)

        let highlight = Annotation(
            id: "ann-1",
            itemID: "item-1",
            anchor: AnnotationAnchor(blockIndex: 2, start: 4, end: 19, quote: "marked passage"),
            note: "Why this matters",
            createdAt: t1,
            updatedAt: t2
        )
        let articleNote = Annotation(
            id: "ann-2",
            itemID: "item-1",
            anchor: nil,
            note: "Overall thought",
            createdAt: t1,
            updatedAt: t1
        )
        let deleted = Annotation(
            id: "ann-3",
            itemID: "item-1",
            anchor: AnnotationAnchor(blockIndex: 5, start: 0, end: 8, quote: "removed"),
            note: nil,
            createdAt: t1,
            updatedAt: t3,
            deletedAt: t3
        )

        let doc = AnnotationDocument(itemID: "item-1", annotations: [highlight, articleNote, deleted])
        let data = try AnnotationDocument.encoder.encode(doc)
        let decoded = try AnnotationDocument.decoder.decode(AnnotationDocument.self, from: data)

        XCTAssertEqual(decoded, doc)
        XCTAssertEqual(decoded.activeAnnotations.map(\.id), ["ann-2", "ann-1"])
        XCTAssertTrue(highlight.isHighlight)
        XCTAssertFalse(highlight.isArticleNote)
        XCTAssertTrue(highlight.hasNote)
        XCTAssertTrue(articleNote.isArticleNote)
        XCTAssertTrue(deleted.isDeleted)
        XCTAssertEqual(highlight.anchor?.range, 4..<19)
    }

    func testActiveAnnotationsSortArticleNotesFirstThenByBlockAndOffset() {
        let t1 = Date(timeIntervalSince1970: 1_700_000_000)
        let t2 = Date(timeIntervalSince1970: 1_700_000_060)

        let laterBlock = Annotation(
            id: "b4",
            itemID: "item-1",
            anchor: AnnotationAnchor(blockIndex: 4, start: 0, end: 5, quote: "later"),
            createdAt: t1,
            updatedAt: t1
        )
        let earlierBlockSecond = Annotation(
            id: "b1-second",
            itemID: "item-1",
            anchor: AnnotationAnchor(blockIndex: 1, start: 20, end: 30, quote: "second"),
            createdAt: t1,
            updatedAt: t1
        )
        let earlierBlockFirst = Annotation(
            id: "b1-first",
            itemID: "item-1",
            anchor: AnnotationAnchor(blockIndex: 1, start: 2, end: 10, quote: "first"),
            createdAt: t2,
            updatedAt: t2
        )
        let articleNote = Annotation(
            id: "note-1",
            itemID: "item-1",
            anchor: nil,
            note: "Summary thought",
            createdAt: t2,
            updatedAt: t2
        )

        let doc = AnnotationDocument(itemID: "item-1", annotations: [laterBlock, earlierBlockSecond, articleNote, earlierBlockFirst])
        XCTAssertEqual(doc.activeAnnotations.map(\.id), ["note-1", "b1-first", "b1-second", "b4"])
    }

    func testBooksSupportAnnotations() {
        XCTAssertTrue(ItemType.book.supportsAnnotations)
    }

    func testBookAnnotationWithChapterRoundTripsAndLegacyJSONWithoutChapterDecodes() throws {
        let t1 = Date(timeIntervalSince1970: 1_700_000_000)
        let ch2 = Annotation(
            id: "ch2-h1",
            itemID: "book-1",
            anchor: AnnotationAnchor(blockIndex: 1, start: 0, end: 7, quote: "chapter", chapter: 2),
            note: "Later chapter note",
            createdAt: t1,
            updatedAt: t1
        )
        let ch0 = Annotation(
            id: "ch0-h1",
            itemID: "book-1",
            anchor: AnnotationAnchor(blockIndex: 4, start: 2, end: 10, quote: "opening", chapter: 0),
            note: nil,
            createdAt: t1,
            updatedAt: t1
        )
        let bookNote = Annotation(
            id: "book-note",
            itemID: "book-1",
            anchor: nil,
            note: "Overall thoughts",
            createdAt: t1,
            updatedAt: t1
        )

        let doc = AnnotationDocument(itemID: "book-1", annotations: [ch2, ch0, bookNote])
        let data = try AnnotationDocument.encoder.encode(doc)
        let decoded = try AnnotationDocument.decoder.decode(AnnotationDocument.self, from: data)

        XCTAssertEqual(decoded, doc)
        XCTAssertEqual(decoded.activeAnnotations.map(\.id), ["book-note", "ch0-h1", "ch2-h1"])
        XCTAssertEqual(decoded.activeAnnotations[1].anchor?.chapter, 0)
        XCTAssertEqual(decoded.activeAnnotations[2].anchor?.chapter, 2)

        // Existing annotation JSON written before chapter support still decodes with chapter == nil.
        let legacyJSON = """
        {
          "version": 1,
          "itemID": "art-1",
          "annotations": [
            {
              "id": "legacy-1",
              "itemID": "art-1",
              "anchor": {
                "blockIndex": 3,
                "start": 5,
                "end": 12,
                "quote": "classic"
              },
              "note": "Old note",
              "createdAt": "2023-11-14T22:13:20Z",
              "updatedAt": "2023-11-14T22:13:20Z"
            }
          ]
        }
        """
        let legacyDoc = try AnnotationDocument.decoder.decode(AnnotationDocument.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(legacyDoc.annotations.count, 1)
        XCTAssertNil(legacyDoc.annotations[0].anchor?.chapter)
        XCTAssertEqual(legacyDoc.annotations[0].anchor?.blockIndex, 3)
        XCTAssertEqual(legacyDoc.annotations[0].anchor?.quote, "classic")
    }
}
