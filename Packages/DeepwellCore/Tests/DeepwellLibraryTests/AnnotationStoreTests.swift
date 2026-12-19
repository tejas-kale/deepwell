import XCTest
@testable import DeepwellLibrary
@testable import DeepwellModel

final class AnnotationStoreTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("dw-ann-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    func testMergePreservesIndependentEditsAcrossDevices() {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let t1 = Date(timeIntervalSince1970: 1_700_000_060)
        let t2 = Date(timeIntervalSince1970: 1_700_000_120)

        let base1 = Annotation(id: "n1", itemID: "item-1", anchor: nil, note: "Original 1", createdAt: t0, updatedAt: t0)
        let base2 = Annotation(id: "n2", itemID: "item-1", anchor: nil, note: "Original 2", createdAt: t0, updatedAt: t0)
        let base4 = Annotation(id: "h4", itemID: "item-1", anchor: AnnotationAnchor(blockIndex: 1, start: 0, end: 5, quote: "hello"), createdAt: t0, updatedAt: t0)

        // Device A edits n1 and adds h3
        var edited1 = base1; edited1.note = "Edited on iPad"; edited1.updatedAt = t1
        let added3 = Annotation(id: "h3", itemID: "item-1", anchor: AnnotationAnchor(blockIndex: 2, start: 0, end: 6, quote: "marked"), note: "New on iPad", createdAt: t1, updatedAt: t1)
        let deviceA = AnnotationDocument(itemID: "item-1", annotations: [edited1, base2, added3, base4])

        // Device B edits n2 and deletes h4
        var edited2 = base2; edited2.note = "Edited on Mac"; edited2.updatedAt = t2
        var deleted4 = base4; deleted4.updatedAt = t2; deleted4.deletedAt = t2
        let deviceB = AnnotationDocument(itemID: "item-1", annotations: [base1, edited2, deleted4])

        let merged = AnnotationMerge.merge(current: deviceA, others: [deviceB])
        let byID = Dictionary(uniqueKeysWithValues: merged.annotations.map { ($0.id, $0) })

        XCTAssertEqual(byID["n1"]?.note, "Edited on iPad")
        XCTAssertEqual(byID["n2"]?.note, "Edited on Mac")
        XCTAssertEqual(byID["h3"]?.note, "New on iPad")
        XCTAssertTrue(byID["h4"]?.isDeleted == true)
        XCTAssertEqual(Set(merged.activeAnnotations.map(\.id)), Set(["n1", "n2", "h3"]))
    }

    func testMergeStaleCopyCannotResurrectDeletedAnnotation() {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let t1 = Date(timeIntervalSince1970: 1_700_000_060)

        let staleLive = Annotation(id: "h1", itemID: "item-1", anchor: AnnotationAnchor(blockIndex: 0, start: 0, end: 4, quote: "test"), note: "Old note", createdAt: t0, updatedAt: t0)
        var deleted = staleLive; deleted.updatedAt = t1; deleted.deletedAt = t1

        let staleDoc = AnnotationDocument(itemID: "item-1", annotations: [staleLive])
        let deletedDoc = AnnotationDocument(itemID: "item-1", annotations: [deleted])

        let mergedFromDeleted = AnnotationMerge.merge(current: deletedDoc, others: [staleDoc])
        XCTAssertTrue(mergedFromDeleted.activeAnnotations.isEmpty)
        XCTAssertEqual(mergedFromDeleted.annotations.first?.deletedAt, t1)

        let mergedFromStale = AnnotationMerge.merge(current: staleDoc, others: [deletedDoc])
        XCTAssertTrue(mergedFromStale.activeAnnotations.isEmpty)
        XCTAssertEqual(mergedFromStale.annotations.first?.deletedAt, t1)
    }

    func testMergeTieBreakerPrefersDeletionAtSameTimestamp() {
        let t1 = Date(timeIntervalSince1970: 1_700_000_060)
        let live = Annotation(id: "h1", itemID: "item-1", anchor: nil, note: "Still here", createdAt: t1, updatedAt: t1)
        let deleted = Annotation(id: "h1", itemID: "item-1", anchor: nil, note: "Still here", createdAt: t1, updatedAt: t1, deletedAt: t1)

        let merged = AnnotationMerge.merge(
            current: AnnotationDocument(itemID: "item-1", annotations: [live]),
            others: [AnnotationDocument(itemID: "item-1", annotations: [deleted])]
        )
        XCTAssertTrue(merged.activeAnnotations.isEmpty)
        XCTAssertEqual(merged.annotations.first?.deletedAt, t1)
    }

    func testStoreCreatesLoadsUpdatesAndDeletesWithCoordinatedWrites() throws {
        let store = AnnotationStore(library: tempDir)

        // Missing file for existing item without annotation data returns empty document cleanly.
        let initial = try store.load(itemID: "item-1")
        XCTAssertEqual(initial.itemID, "item-1")
        XCTAssertTrue(initial.annotations.isEmpty)

        let t1 = Date(timeIntervalSince1970: 1_700_000_000)
        let t2 = Date(timeIntervalSince1970: 1_700_000_060)
        let t3 = Date(timeIntervalSince1970: 1_700_000_120)

        let highlight = try store.addHighlight(
            itemID: "item-1",
            anchor: AnnotationAnchor(blockIndex: 1, start: 5, end: 15, quote: "key phrase"),
            note: nil,
            id: "h1",
            now: t1
        )
        let articleNote = try store.addArticleNote(itemID: "item-1", note: "Good read", id: "n1", now: t1)

        XCTAssertEqual(highlight.id, "h1")
        XCTAssertEqual(articleNote.id, "n1")

        let updated = try store.updateNote(itemID: "item-1", annotationID: "h1", note: "Added note later", now: t2)
        XCTAssertEqual(updated?.note, "Added note later")
        XCTAssertEqual(updated?.updatedAt, t2)

        let removed = try store.delete(itemID: "item-1", annotationID: "n1", now: t3)
        XCTAssertTrue(removed)

        let reloaded = try store.load(itemID: "item-1")
        XCTAssertEqual(reloaded.activeAnnotations.map(\.id), ["h1"])
        XCTAssertEqual(reloaded.activeAnnotations.first?.note, "Added note later")
        XCTAssertEqual(reloaded.annotations.count, 2) // includes tombstone for n1
    }

    func testConcurrentCoordinatedWritesFromTwoWritersKeepBothAnnotations() throws {
        let store = AnnotationStore(library: tempDir)
        let group = DispatchGroup()
        let q = DispatchQueue.global(qos: .userInitiated)
        let count = 12

        for i in 0..<count {
            group.enter()
            q.async {
                _ = try? store.addArticleNote(itemID: "shared-item", note: "Note \(i)", id: "n-\(i)")
                group.leave()
            }
        }
        group.wait()

        let doc = try store.load(itemID: "shared-item")
        XCTAssertEqual(doc.activeAnnotations.count, count)
    }

    func testIsAnnotationFileRecognisesOnlyAnnotationJSONUnderDeepwell() {
        let ann = tempDir.appendingPathComponent(".deepwell/annotations/item-1.json")
        let menu = tempDir.appendingPathComponent(".deepwell/menu.json")
        let item = tempDir.appendingPathComponent("2026-01-01-hello-abcd1234.md")
        let hidden = tempDir.appendingPathComponent(".deepwell/annotations/.item-1.json.icloud")

        XCTAssertTrue(AnnotationStore.isAnnotationFile(ann))
        XCTAssertFalse(AnnotationStore.isAnnotationFile(menu))
        XCTAssertFalse(AnnotationStore.isAnnotationFile(item))
        XCTAssertFalse(AnnotationStore.isAnnotationFile(hidden))
    }

    func testMergeDeletionWinsOverLaterOfflineEditOnStaleCopy() {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let t1 = Date(timeIntervalSince1970: 1_700_000_060)
        let t2 = Date(timeIntervalSince1970: 1_700_000_180)

        let deletedOnMac = Annotation(
            id: "h1",
            itemID: "item-1",
            anchor: AnnotationAnchor(blockIndex: 0, start: 0, end: 5, quote: "hello"),
            note: "Original",
            createdAt: t0,
            updatedAt: t1,
            deletedAt: t1
        )
        let editedOfflineOnIPad = Annotation(
            id: "h1",
            itemID: "item-1",
            anchor: AnnotationAnchor(blockIndex: 0, start: 0, end: 5, quote: "hello"),
            note: "Edited while offline later",
            createdAt: t0,
            updatedAt: t2,
            deletedAt: nil
        )

        let deletedDoc = AnnotationDocument(itemID: "item-1", annotations: [deletedOnMac])
        let offlineDoc = AnnotationDocument(itemID: "item-1", annotations: [editedOfflineOnIPad])

        let mergedA = AnnotationMerge.merge(current: deletedDoc, others: [offlineDoc])
        XCTAssertTrue(mergedA.activeAnnotations.isEmpty)
        XCTAssertEqual(mergedA.annotations.first?.deletedAt, t1)

        let mergedB = AnnotationMerge.merge(current: offlineDoc, others: [deletedDoc])
        XCTAssertTrue(mergedB.activeAnnotations.isEmpty)
        XCTAssertEqual(mergedB.annotations.first?.deletedAt, t1)
    }

    func testUpdatePreservesUnreadableSidecarInsteadOfOverwriting() throws {
        let store = AnnotationStore(library: tempDir)
        let dir = AnnotationStore.directory(inLibrary: tempDir)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = AnnotationStore.url(forItemID: "corrupt-item", inLibrary: tempDir)
        let raw = Data("not valid json".utf8)
        try raw.write(to: url)

        XCTAssertThrowsError(try store.addArticleNote(itemID: "corrupt-item", note: "New note"))
        XCTAssertEqual(try Data(contentsOf: url), raw)
    }

    func testUpdateRefusesToOverwriteEvictedICloudSidecarPlaceholder() throws {
        let store = AnnotationStore(library: tempDir)
        let dir = AnnotationStore.directory(inLibrary: tempDir)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let realURL = AnnotationStore.url(forItemID: "evicted-item", inLibrary: tempDir)
        let placeholder = AnnotationStore.placeholderURL(forReal: realURL)
        try Data("stub".utf8).write(to: placeholder)

        XCTAssertThrowsError(try store.addArticleNote(itemID: "evicted-item", note: "New note")) { error in
            XCTAssertEqual(error as? AnnotationStoreError, .evictedInICloud)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: realURL.path))
    }

    func testMergePreservesBookAnnotationsWithChaptersAcrossDevices() {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let t1 = Date(timeIntervalSince1970: 1_700_000_060)
        let t2 = Date(timeIntervalSince1970: 1_700_000_120)

        let baseCh2 = Annotation(
            id: "b-ch2",
            itemID: "book-1",
            anchor: AnnotationAnchor(blockIndex: 1, start: 0, end: 6, quote: "garden", chapter: 2),
            note: "Initial",
            createdAt: t0,
            updatedAt: t0
        )
        let baseCh3 = Annotation(
            id: "b-ch3",
            itemID: "book-1",
            anchor: AnnotationAnchor(blockIndex: 0, start: 0, end: 4, quote: "rain", chapter: 3),
            createdAt: t0,
            updatedAt: t0
        )

        // Device A edits chapter 2 note and adds a chapter 0 highlight
        var editedCh2 = baseCh2; editedCh2.note = "Updated on Mac"; editedCh2.updatedAt = t1
        let addedCh0 = Annotation(
            id: "b-ch0",
            itemID: "book-1",
            anchor: AnnotationAnchor(blockIndex: 2, start: 3, end: 9, quote: "spring", chapter: 0),
            note: "Opening motif",
            createdAt: t1,
            updatedAt: t1
        )
        let deviceA = AnnotationDocument(itemID: "book-1", annotations: [editedCh2, baseCh3, addedCh0])

        // Device B adds a chapter 1 highlight and deletes chapter 3 highlight
        let addedCh1 = Annotation(
            id: "b-ch1",
            itemID: "book-1",
            anchor: AnnotationAnchor(blockIndex: 5, start: 1, end: 8, quote: "orchard", chapter: 1),
            createdAt: t2,
            updatedAt: t2
        )
        var deletedCh3 = baseCh3; deletedCh3.updatedAt = t2; deletedCh3.deletedAt = t2
        let deviceB = AnnotationDocument(itemID: "book-1", annotations: [baseCh2, addedCh1, deletedCh3])

        let merged = AnnotationMerge.merge(current: deviceA, others: [deviceB])
        let byID = Dictionary(uniqueKeysWithValues: merged.annotations.map { ($0.id, $0) })

        XCTAssertEqual(byID["b-ch0"]?.anchor?.chapter, 0)
        XCTAssertEqual(byID["b-ch1"]?.anchor?.chapter, 1)
        XCTAssertEqual(byID["b-ch2"]?.anchor?.chapter, 2)
        XCTAssertEqual(byID["b-ch2"]?.note, "Updated on Mac")
        XCTAssertTrue(byID["b-ch3"]?.isDeleted == true)
        XCTAssertEqual(merged.activeAnnotations.map(\.id), ["b-ch0", "b-ch1", "b-ch2"])
    }
}
