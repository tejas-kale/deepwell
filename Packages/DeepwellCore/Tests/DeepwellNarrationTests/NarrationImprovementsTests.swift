import XCTest
import DeepwellModel
import DeepwellTagging
@testable import DeepwellNarration

final class NarrationImprovementsTests: XCTestCase {
    private let item = Item(type: .article, title: "Test Article", author: nil)

    func testUnorderedAndOrderedListsAreNumberedSequentiallyWithoutDoubleNumbering() {
        let body = """
        Intro paragraph.

        - First bullet
        - Second bullet
        - 3. Already numbered bullet

        Between lists.

        1. First ordered
        2. 2) Double numbered ordered
        """

        let script = NarrationScript.build(
            item: item,
            body: body,
            pronunciations: [:],
            model: NarrationSettings.defaultModel,
            voice: NarrationSettings.defaultVoice(for: NarrationSettings.defaultModel)!
        )

        let spoken = script.plainText
        XCTAssertTrue(
            spoken.contains("1. First bullet.\n2. Second bullet.\n3. Already numbered bullet."),
            "Expected sequential numbering with single-newline inter-item pause, got:\n\(spoken)"
        )
        XCTAssertTrue(
            spoken.contains("Between lists.\n\n1. First ordered.\n2. Double numbered ordered."),
            "Expected numbering reset after prose and no double numbering, got:\n\(spoken)"
        )
        XCTAssertFalse(spoken.contains("3. 3."), spoken)
        XCTAssertFalse(spoken.contains("2. 2)"), spoken)

        // Word locations must still match displayed text verbatim for reader highlighting.
        let blocks = ArticleBlocks.blocks(for: body, title: item.title)
        for word in script.words {
            guard let loc = word.location else { continue }
            let plain = Array(ArticleBlocks.plainText(blocks[loc.block].inlineMarkdown!))
            XCTAssertEqual(String(plain[loc.range]), word.written)
        }
    }

    func testContiguousQuotesAreIsolatedWithEntryAndExitBoundaries() {
        let body = """
        Katelyn explained how the platform works:

        > We are on the token hot path.
        > Safeguards and billing happen within our layer.

        The team also built an abstraction around vaults.
        """

        let script = NarrationScript.build(
            item: item,
            body: body,
            pronunciations: [:],
            model: NarrationSettings.defaultModel,
            voice: NarrationSettings.defaultVoice(for: NarrationSettings.defaultModel)!
        )

        let quoteChunks = script.chunks.filter(\.isQuote)
        XCTAssertEqual(quoteChunks.count, 1, "Contiguous quote lines should be isolated into a quote chunk")
        let quoteChunk = quoteChunks[0]
        XCTAssertTrue(quoteChunk.entersQuote)
        XCTAssertTrue(quoteChunk.exitsQuote)
        XCTAssertEqual(
            quoteChunk.text,
            "We are on the token hot path.\nSafeguards and billing happen within our layer."
        )

        // Surrounding prose chunks must not be marked as quotes and must not contain quote text.
        let proseChunks = script.chunks.filter { !$0.isQuote }
        XCTAssertGreaterThanOrEqual(proseChunks.count, 2)
        for prose in proseChunks {
            XCTAssertFalse(prose.entersQuote)
            XCTAssertFalse(prose.exitsQuote)
            XCTAssertFalse(prose.text.contains("token hot path"))
        }
    }

    func testQuoteCueAudioGeneratesValidChimeWAVsAndAppliesFishDeliveryCue() {
        let entry = QuoteCueAudio.entryChimeWAV
        let exit = QuoteCueAudio.exitChimeWAV
        XCTAssertEqual(entry.prefix(4), Data("RIFF".utf8))
        XCTAssertEqual(exit.prefix(4), Data("RIFF".utf8))
        XCTAssertGreaterThan(entry.count, 44)
        XCTAssertNotEqual(entry, exit, "Entry and exit chimes should have distinct pitches")
        XCTAssertEqual(QuoteCueAudio.quoteTempoMultiplier, 0.94, accuracy: 0.001)

        // Fish Drama 3 delivery cue is added to un-cued quote chunks and preserved when already cued.
        XCTAssertEqual(
            QuoteCueAudio.fishSynthesisText(for: "Water finds its level.", isQuote: true),
            "[softly, reflective] Water finds its level."
        )
        XCTAssertEqual(
            QuoteCueAudio.fishSynthesisText(for: "[warm] Water finds its level.", isQuote: true),
            "[warm] Water finds its level."
        )
        XCTAssertEqual(
            QuoteCueAudio.fishSynthesisText(for: "Normal prose.", isQuote: false),
            "Normal prose."
        )
    }

    func testDefaultFishVoiceIsJohnVanStan() {
        XCTAssertEqual(LocalFishNarration.defaultVoice, "john_van_stan")
        XCTAssertEqual(LocalFishNarration.defaultVoiceDisplayName, "John Van Stan")
        XCTAssertEqual(LocalFishNarration.defaultVoiceSpeakerID, "9017")
        XCTAssertEqual(LocalFishNarration.defaultReferenceAudioFilename, "john_van_stan.wav")
        XCTAssertEqual(
            LocalFishNarration.defaultReferenceText,
            "Whilst, however, the horses were climbing the steep acclivity which leads from the river to the castle, several shop-boys approached the last horse, from whose saddle-bow a number of birds were suspended by the beak."
        )
    }

    @MainActor
    func testNarrationSessionReusesSidecarImageNarrationsWithoutRunningVisionModel() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sidecar-reuse-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let body = """
        Intro paragraph.

        ![](https://example.test/chart.png)

        *Chart caption*
        """
        let chartSpoken = "A chart here shows throughput doubled after the rewrite."
        let sidecar = ImageNarrationSidecar(entries: [
            "https://example.test/chart.png": ImageNarrationEntry(
                url: "https://example.test/chart.png",
                category: .chart,
                hasProminentHumanOrAnimal: false,
                shouldNarrate: true,
                reason: "Line chart",
                narration: chartSpoken,
                createdAt: Date()
            )
        ])
        try sidecar.save(to: dir)

        let script = NarrationScript.build(
            item: item,
            body: body,
            pronunciations: [:],
            model: LocalFishNarration.defaultModel,
            voice: LocalFishNarration.defaultVoice,
            imageNarrations: sidecar.spokenNarrations
        )
        let bundle = LocalNarrationAnnotationBundle(
            sourceText: script.plainText,
            annotatedText: script.plainText,
            annotatorModel: LocalFishNarration.defaultAnnotatorModel,
            promptVersion: LocalFishNarration.annotatorPromptVersion
        )
        try LocalNarrationStore.writeCompleted(
            script: script,
            audioData: Data("ID3fake".utf8),
            fileExtension: "mp3",
            duration: 5.0,
            estimatedDuration: false,
            annotation: bundle,
            to: dir
        )

        // Open a fresh NarrationSession (as on iPhone/iPad with no vision model).
        let session = NarrationSession(
            item: item,
            body: body,
            folder: dir,
            settings: NarrationSettings(),
            pronunciations: [:],
            keys: InMemoryAPIKeyStore(key: nil),
            transcriber: nil
        )
        await session.open()
        XCTAssertTrue(session.isUsingLocalNarration)
        XCTAssertTrue(session.script.plainText.contains(chartSpoken))
        XCTAssertTrue(session.statuses.allSatisfy { $0 == .ready })
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent(LocalNarrationArtefacts.imageNarrationsJSON).path))
    }

    func testImageURLValidationRejectsFileURLEscapesPathTraversalAndSymlinks() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("img-sec-\(UUID().uuidString)")
        let articleDir = root.appendingPathComponent("article")
        let assetsDir = articleDir.appendingPathComponent("assets")
        let outsideFile = root.appendingPathComponent("secret.png")
        let insideFile = assetsDir.appendingPathComponent("chart.png")
        let symlinkEscape = assetsDir.appendingPathComponent("escape.png")
        try fm.createDirectory(at: assetsDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        try Data("secret".utf8).write(to: outsideFile)
        try Data("chart".utf8).write(to: insideFile)
        try fm.createSymbolicLink(at: symlinkEscape, withDestinationURL: outsideFile)

        // Arbitrary file:// URL outside articleDir must be rejected.
        XCTAssertNil(ImageNarrationPipeline.validatedImageURL(outsideFile, imageBase: articleDir))
        XCTAssertNil(ImageNarrationPipeline.validatedImageURL(URL(string: "file:///etc/hosts")!, imageBase: articleDir))

        // Path traversal (../secret.png) must be rejected.
        XCTAssertNil(ImageNarrationPipeline.validatedImageURL(URL(string: "../secret.png")!, imageBase: articleDir))

        // Symlink inside articleDir pointing outside must be rejected.
        XCTAssertNil(ImageNarrationPipeline.validatedImageURL(URL(string: "assets/escape.png")!, imageBase: articleDir))

        // Local path with no imageBase must be rejected.
        XCTAssertNil(ImageNarrationPipeline.validatedImageURL(URL(string: "assets/chart.png")!, imageBase: nil))

        // Legitimate asset inside articleDir and https URLs are allowed.
        let allowedLocal = ImageNarrationPipeline.validatedImageURL(URL(string: "assets/chart.png")!, imageBase: articleDir)
        XCTAssertEqual(allowedLocal?.resolvingSymlinksInPath().standardizedFileURL, insideFile.resolvingSymlinksInPath().standardizedFileURL)
        let allowedRemote = URL(string: "https://example.test/chart.png")!
        XCTAssertEqual(ImageNarrationPipeline.validatedImageURL(allowedRemote, imageBase: articleDir), allowedRemote)
    }
}
