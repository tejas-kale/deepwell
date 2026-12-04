import XCTest
import DeepwellModel
import DeepwellMenu
import DeepwellTranscription
import DeepwellTagging
import MediaPlayer
@testable import DeepwellUI
@testable import DeepwellNarration

/// Ticket 17: the phone and the Mac share `<item>.narration/` through iCloud. Two sessions on one folder stand in for
/// the two devices.
@MainActor
final class ListenOnPhoneTests: XCTestCase {
    var library: URL!
    var itemFile: URL!
    let keys = InMemoryAPIKeyStore(key: "sk-or-secret")
    let item = Item(type: .article, title: "On Wells", author: "Ada Lovelace")
    let body = (1...4).map { n in (1...32).map { "Paragraph \(n) sentence \($0)." }.joined(separator: " ") }
        .joined(separator: "\n\n")

    override func setUp() async throws {
        library = FileManager.default.temporaryDirectory.appendingPathComponent("listen-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        itemFile = library.appendingPathComponent("2026-11-11-wells-abcd1234.md")
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: library) }

    private var folder: URL { NarrationSession.folder(forItemFile: itemFile) }
    private var manifestURL: URL { folder.appendingPathComponent("manifest.json") }

    func device(_ stub: SpeechStub = SpeechStub(), settings: NarrationSettings = NarrationSettings()) -> NarrationSession {
        NarrationSession(item: item, body: body, folder: folder, settings: settings, pronunciations: [:], keys: keys,
                         transport: stub, transcriber: nil, durationOf: { _ in 10 }, retryDelays: [0, 0, 0])
    }

    // MARK: Position sync

    func testStoppingOnOneDeviceAndResumingOnTheOther() async throws {
        let mac = device(); await mac.open()
        let phone = device(); await phone.open()
        mac.setPosition(word: 40)   // stop on the Mac
        let r1 = await phone.refreshPosition()
        XCTAssertTrue(r1)
        XCTAssertEqual(phone.position, 40)
        phone.setPosition(word: 75)  // listen on, stop on the phone
        let r2 = await mac.refreshPosition()
        XCTAssertTrue(r2)
        XCTAssertEqual(mac.position, 75)
        let r3 = await mac.refreshPosition()
        XCTAssertFalse(r3, "nothing newer the second time")
    }

    func testAnOlderSessionSavingChunksKeepsTheNewerPosition() async throws {
        let phone = device(); await phone.open()
        let mac = device(); await mac.open()
        mac.setPosition(word: 50)
        _ = try await phone.prepare(chunk: 1)   // the phone saves its manifest after the Mac's stop
        let saved = try JSONDecoder.narration.decode(NarrationManifest.self, from: Data(contentsOf: manifestURL))
        XCTAssertEqual(saved.position?.word, 50)
        XCTAssertNotNil(saved.chunks[phone.script.chunks[1].key])
    }

    func testAManifestFromABuildBeforeTicket17StillGivesItsPosition() async throws {
        let s = device(); await s.open()
        let old = """
        {"chunks":{},"model":"\(NarrationSettings.defaultModel)","position":{"chunk":0,"word":12},\
        "updatedAt":"2030-01-01T00:00:00Z","version":1,"voice":"\(NarrationSettings().voice)"}
        """
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(old.utf8).write(to: manifestURL)
        let r4 = await s.refreshPosition()
        XCTAssertTrue(r4)
        XCTAssertEqual(s.position, 12)
        let next = device(); await next.open()
        XCTAssertEqual(next.position, 12)
    }

    func testAnotherVoicesPositionIsNotAdopted() async throws {
        let mac = device(); await mac.open()
        let phone = device(settings: NarrationSettings(model: "microsoft/mai-voice-2", voice: "en-US-Other:MAI-Voice-2"))
        await phone.open()
        mac.setPosition(word: 30)
        let r5 = await phone.refreshPosition()
        XCTAssertFalse(r5)
    }

    // MARK: Chunk reuse

    func testChunkKeysDependOnlyOnModelVoiceAndText() {
        let a = NarrationScript.build(item: item, body: body, pronunciations: [:], model: "m", voice: "v")
        let b = NarrationScript.build(item: item, body: body, pronunciations: [:], model: "m", voice: "v")
        XCTAssertEqual(a.chunks.map(\.key), b.chunks.map(\.key))
        // Golden value: the Mac and the phone must agree byte for byte (sha256, length-prefixed fields).
        let c = NarrationScript.build(item: Item(type: .article, title: "T"), body: "Hello there.", pronunciations: [:],
                                      model: "m", voice: "v")
        XCTAssertEqual(c.chunks.first?.key.count, 64)
        XCTAssertEqual(c.chunks.first?.key, Self.goldenKey)
    }
    static let goldenKey = "c45be76da6f357710e3d11cec6454587e1b0cb1cb450c9ec28cd37f7dbe04d88"

    func testChunksTheOtherDeviceMadeAreReusedWithoutARequest() async throws {
        let macStub = SpeechStub(), phoneStub = SpeechStub()
        let mac = device(macStub); await mac.open()
        let phone = device(phoneStub); await phone.open()   // opened before the Mac generated anything
        _ = try await mac.prepare(chunk: 0)
        _ = try await mac.prepare(chunk: 1)
        let p = try await phone.prepare(chunk: 1)
        XCTAssertEqual(phoneStub.requests.count, 0)
        XCTAssertEqual(p.file.lastPathComponent, "\(phone.script.chunks[1].key.prefix(20)).mp3")
        // Both devices' chunks survive each other's saves.
        _ = try await phone.prepare(chunk: 2)
        mac.setPosition(word: 3)
        let saved = try JSONDecoder.narration.decode(NarrationManifest.self, from: Data(contentsOf: manifestURL))
        XCTAssertEqual(Set(saved.chunks.keys), Set(mac.script.chunks[0...2].map(\.key)))
    }

    // MARK: Timeline

    func testWordTimesRunThroughTheArticle() async throws {
        let s = device(); await s.open()
        _ = try await s.prepare(chunk: 0)
        let times = s.wordTimes()
        XCTAssertEqual(times.count, s.script.words.count)
        XCTAssertEqual(times, times.sorted())
        XCTAssertEqual(s.elapsed(chunk: 1, offset: 2), 12, accuracy: 0.001)
        XCTAssertGreaterThan(s.totalDuration, 10)
    }

    // MARK: Remote commands

    /// Ten sentences of four words, 1 s per word.
    let sentences = (0..<10).map { ($0 * 4)..<($0 * 4 + 4) }
    func sentenceOf(_ w: Int) -> Int { w / 4 }
    var times: [TimeInterval] { (0..<40).map(Double.init) }

    func testSkipForwardFifteenSecondsLandsOnTheNextSentenceStart() {
        // From word 5 (t = 5) to t = 20 = word 20, a sentence start.
        XCTAssertEqual(NarrationControls.skip(from: 5, by: 15, times: times, sentences: sentences, sentenceOf: sentenceOf), 20)
        // From word 6 to t = 21 (mid-sentence 5): the start of sentence 6.
        XCTAssertEqual(NarrationControls.skip(from: 6, by: 15, times: times, sentences: sentences, sentenceOf: sentenceOf), 24)
        // Near the end: the last sentence.
        XCTAssertEqual(NarrationControls.skip(from: 37, by: 15, times: times, sentences: sentences, sentenceOf: sentenceOf), 36)
    }

    func testSkipBackFifteenSecondsLandsOnASentenceStartAndAlwaysMovesBack() {
        // From word 22 (t = 22) to t = 7: sentence 1 starts at word 4.
        XCTAssertEqual(NarrationControls.skip(from: 22, by: -15, times: times, sentences: sentences, sentenceOf: sentenceOf), 4)
        // Early in the article: the start.
        XCTAssertEqual(NarrationControls.skip(from: 3, by: -15, times: times, sentences: sentences, sentenceOf: sentenceOf), 0)
        // A tiny skip still goes back a sentence.
        XCTAssertEqual(NarrationControls.skip(from: 9, by: -0.5, times: times, sentences: sentences, sentenceOf: sentenceOf), 4)
    }

    /// One word per sentence and 15 s apart, so two skips back land exactly 30 s earlier.
    private var spacedSentences: [Range<Int>] { (0..<6).map { $0..<($0 + 1) } }
    private var spacedTimes: [TimeInterval] { (0..<6).map { Double($0) * 15 } }
    private func spacedSentence(_ w: Int) -> Int { w }

    /// Issue #24: the lock screen's skip back, pressed twice while paused, moved the playhead and then resumed.
    func testSkipWhilePausedMovesThePlayheadAndStaysPaused() {
        XCTAssertFalse(NarrationControls.resumesAfterSkip(.paused))
        let once = NarrationControls.skipResult(from: 4, by: -15, times: spacedTimes, sentences: spacedSentences,
                                                sentenceOf: spacedSentence, playing: NarrationControls.resumesAfterSkip(.paused), rate: 1.25)
        XCTAssertEqual(once.word, 3)
        XCTAssertEqual(once.elapsed, 45, accuracy: 0.001)
        XCTAssertFalse(once.playing)
        XCTAssertEqual(once.playbackRate, 0)

        let twice = NarrationControls.skipResult(from: once.word, by: -15, times: spacedTimes, sentences: spacedSentences,
                                                 sentenceOf: spacedSentence, playing: once.playing, rate: 1.25)
        XCTAssertEqual(twice.word, 2)
        XCTAssertEqual(twice.elapsed, 30, accuracy: 0.001)
        XCTAssertFalse(twice.playing, "a second skip back stays paused")
        XCTAssertEqual(twice.playbackRate, 0, "Now Playing keeps rate 0")

        let forward = NarrationControls.skipResult(from: twice.word, by: 15, times: spacedTimes, sentences: spacedSentences,
                                                   sentenceOf: spacedSentence, playing: twice.playing, rate: 1.25)
        XCTAssertEqual(forward.word, 3)
        XCTAssertEqual(forward.elapsed, 45, accuracy: 0.001)
        XCTAssertFalse(forward.playing, "skip forward while paused stays paused")
        XCTAssertEqual(forward.playbackRate, 0)
    }

    func testSkipWhilePlayingKeepsPlaying() {
        XCTAssertTrue(NarrationControls.resumesAfterSkip(.playing))
        // A seek while playing passes through loading; a second skip there must still keep playing. Waiting on the
        // next chunk is the same.
        XCTAssertTrue(NarrationControls.resumesAfterSkip(.loading))
        XCTAssertTrue(NarrationControls.resumesAfterSkip(.waiting))
        let back = NarrationControls.skipResult(from: 4, by: -15, times: spacedTimes, sentences: spacedSentences,
                                                sentenceOf: spacedSentence, playing: NarrationControls.resumesAfterSkip(.playing), rate: 1.5)
        XCTAssertEqual(back.word, 3)
        XCTAssertEqual(back.elapsed, 45, accuracy: 0.001)
        XCTAssertTrue(back.playing)
        XCTAssertEqual(back.playbackRate, 1.5)

        let forward = NarrationControls.skipResult(from: 2, by: 15, times: spacedTimes, sentences: spacedSentences,
                                                   sentenceOf: spacedSentence, playing: NarrationControls.resumesAfterSkip(.playing), rate: 1)
        XCTAssertEqual(forward.word, 3)
        XCTAssertEqual(forward.elapsed, 45, accuracy: 0.001)
        XCTAssertTrue(forward.playing)
        XCTAssertEqual(forward.playbackRate, 1)
    }

    /// The decision above has to be what `NarrationPlayer.skip` does. State is set before the chunk file opens, so
    /// this does not need a decodable MP3: the old path set `.loading` (it had called `play`) even while paused.
    func testThePlayerSkipsWhilePausedWithoutResuming() async throws {
        let session = device()
        await session.open()
        let player = NarrationPlayer(session: session, title: item.title)
        defer { player.stop() }
        let start = session.script.words.count / 2
        player.play(fromWord: start)
        player.pause()
        XCTAssertEqual(player.state, .paused)
        XCTAssertEqual(player.currentWord, start)

        player.skip(by: -NarrationControls.skipInterval)
        XCTAssertEqual(player.state, .paused)
        let once = try XCTUnwrap(player.currentWord)
        XCTAssertLessThan(once, start)

        player.skip(by: -NarrationControls.skipInterval)
        XCTAssertEqual(player.state, .paused)
        let twice = try XCTUnwrap(player.currentWord)
        XCTAssertLessThan(twice, once)

        player.skip(by: NarrationControls.skipInterval)
        XCTAssertEqual(player.state, .paused, "skip forward while paused stays paused")
        let forward = try XCTUnwrap(player.currentWord)
        XCTAssertGreaterThan(forward, twice)

        player.previousSentence()
        XCTAssertEqual(player.state, .paused, "a previous-track rewind also stays paused")
        XCTAssertLessThan(try XCTUnwrap(player.currentWord), forward)
    }

    func testThePlayerKeepsGoingWhenSkippingDuringPlayback() async throws {
        let session = device()
        await session.open()
        let player = NarrationPlayer(session: session, title: item.title)
        defer { player.stop() }
        let start = session.script.words.count / 2
        player.play(fromWord: start)
        XCTAssertEqual(player.state, .loading)
        player.skip(by: NarrationControls.skipInterval)
        XCTAssertEqual(player.state, .loading, "a skip while playback is starting keeps going")
        XCTAssertGreaterThan(try XCTUnwrap(player.currentWord), start)
    }

    func testSentenceStepsAndRates() {
        XCTAssertEqual(NarrationControls.previousSentence(word: 9, sentences: sentences, sentenceOf: sentenceOf, sinceSentenceStart: 3), 8)
        XCTAssertEqual(NarrationControls.previousSentence(word: 9, sentences: sentences, sentenceOf: sentenceOf, sinceSentenceStart: 0.5), 4)
        XCTAssertEqual(NarrationControls.previousSentence(word: 1, sentences: sentences, sentenceOf: sentenceOf, sinceSentenceStart: 0.5), 0)
        XCTAssertEqual(NarrationControls.nextSentence(word: 9, sentences: sentences, sentenceOf: sentenceOf), 12)
        XCTAssertNil(NarrationControls.nextSentence(word: 38, sentences: sentences, sentenceOf: sentenceOf))
        XCTAssertEqual(NarrationControls.nearestSpeed(1.17), 1.15)
        XCTAssertEqual(NarrationControls.nearestSpeed(3), 2)
        XCTAssertEqual(NarrationControls.nearestSpeed(0.5), 0.8)
        XCTAssertTrue(NarrationControls.resumeAfterInterruption(wasPlaying: true, shouldResume: true))
        XCTAssertFalse(NarrationControls.resumeAfterInterruption(wasPlaying: false, shouldResume: true))
        XCTAssertFalse(NarrationControls.resumeAfterInterruption(wasPlaying: true, shouldResume: false))
    }

    // MARK: Interruptions

    /// One second per word, so five seconds is five words.
    private var interruptionTimes: [TimeInterval] { (0..<40).map(Double.init) }

    func testAnInterruptionPausesWhereItIsAndShowsRateZero() {
        let playing = NarrationControls.ListeningTransport(playback: .playing, elapsed: 20, word: 20, rate: 1.25)
        let paused = NarrationControls.afterInterruption(.began, playing, times: interruptionTimes)
        XCTAssertEqual(paused, .init(playback: .paused, elapsed: 20, word: 20, rate: 1.25, interruptedAt: 20))
        XCTAssertEqual(paused.playbackRate, 0, "lock screen and Now Playing stay paused")
        // Already paused by the listener: a call must not arm a rewind.
        let chosen = NarrationControls.ListeningTransport(playback: .paused, elapsed: 20, word: 20, rate: 1)
        XCTAssertEqual(NarrationControls.afterInterruption(.began, chosen, times: interruptionTimes), chosen)
    }

    func testResumingAfterAnInterruptionRewindsFiveSecondsAndFollowsTheWord() {
        let paused = NarrationControls.ListeningTransport(playback: .paused, elapsed: 20, word: 20, rate: 1.25, interruptedAt: 20)
        let resumed = NarrationControls.afterInterruption(.ended(shouldResume: true), paused, times: interruptionTimes)
        XCTAssertEqual(resumed, .init(playback: .playing, elapsed: 15, word: 15, rate: 1.25))
        XCTAssertEqual(resumed.playbackRate, 1.25)
        // Mid-word: 20.5 s rewinds to 15.5 s, and the highlight is the word that has already started.
        let mid = NarrationControls.ListeningTransport(playback: .paused, elapsed: 20.5, word: 20, rate: 1, interruptedAt: 20.5)
        let fromMid = NarrationControls.afterInterruption(.ended(shouldResume: true), mid, times: interruptionTimes)
        XCTAssertEqual(fromMid.elapsed, 15.5, accuracy: 0.001)
        XCTAssertEqual(fromMid.word, 15)
        XCTAssertEqual(fromMid.playback, .playing)
    }

    func testPlayAfterAnInterruptionRewindsWhenTheSystemWillNotResume() {
        var paused = NarrationControls.ListeningTransport(playback: .playing, elapsed: 20, word: 20, rate: 1.5)
        paused = NarrationControls.afterInterruption(.began, paused, times: interruptionTimes)
        paused = NarrationControls.afterInterruption(.ended(shouldResume: false), paused, times: interruptionTimes)
        XCTAssertEqual(paused.playback, .paused)
        XCTAssertEqual(paused.playbackRate, 0)
        XCTAssertEqual(paused.elapsed, 20, "the playhead stays put until the listener presses play")
        XCTAssertEqual(paused.interruptedAt, 20)
        let played = NarrationControls.afterListenerPlay(paused, times: interruptionTimes)
        XCTAssertEqual(played, .init(playback: .playing, elapsed: 15, word: 15, rate: 1.5))
        XCTAssertEqual(played.playbackRate, 1.5)
    }

    func testRewindOnResumeClampsToTheStartOfTheArticle() {
        let early = NarrationControls.ListeningTransport(playback: .paused, elapsed: 3, word: 3, rate: 1, interruptedAt: 3)
        let resumed = NarrationControls.afterInterruption(.ended(shouldResume: true), early, times: interruptionTimes)
        XCTAssertEqual(resumed, .init(playback: .playing, elapsed: 0, word: 0, rate: 1))
        let atStart = NarrationControls.ListeningTransport(playback: .paused, elapsed: 0, word: 0, rate: 1, interruptedAt: 0)
        XCTAssertEqual(NarrationControls.afterListenerPlay(atStart, times: interruptionTimes).elapsed, 0)
        XCTAssertEqual(NarrationControls.afterListenerPlay(atStart, times: interruptionTimes).word, 0)
    }

    func testAPauseTheListenerChoseDoesNotRewind() {
        let paused = NarrationControls.ListeningTransport(playback: .paused, elapsed: 20, word: 20, rate: 1.15)
        let played = NarrationControls.afterListenerPlay(paused, times: interruptionTimes)
        XCTAssertEqual(played, .init(playback: .playing, elapsed: 20, word: 20, rate: 1.15))
        // 1.15 is not exact as a Float, so the Double Now Playing publishes is compared with a tolerance.
        XCTAssertEqual(played.playbackRate, 1.15, accuracy: 0.001)
    }

    func testAnInterruptionWhileLoadingPausesWithoutArmingARewind() {
        let loading = NarrationControls.ListeningTransport(playback: .loading, elapsed: 20, word: 20, rate: 1)
        let paused = NarrationControls.afterInterruption(.began, loading, times: interruptionTimes)
        XCTAssertEqual(paused.playback, .paused)
        XCTAssertEqual(paused.playbackRate, 0)
        XCTAssertNil(paused.interruptedAt)
        let ended = NarrationControls.afterInterruption(.ended(shouldResume: true), paused, times: interruptionTimes)
        XCTAssertEqual(ended.playback, .paused, "buffering had not started audio, so the system does not resume it")
        XCTAssertEqual(NarrationControls.afterListenerPlay(ended, times: interruptionTimes).elapsed, 20)
    }

    func testMixingOrDuckingLetsANotificationSoundKeepPlaying() {
        XCTAssertTrue(NarrationControls.articleAudioSession.pausesForNotificationSounds)
        XCTAssertFalse(NarrationControls.articleAudioSession.mixesWithOthers)
        XCTAssertFalse(NarrationControls.articleAudioSession.ducksOthers)
        XCTAssertFalse(NarrationControls.ArticleAudioSession(mixesWithOthers: true, ducksOthers: false).pausesForNotificationSounds)
        XCTAssertFalse(NarrationControls.ArticleAudioSession(mixesWithOthers: false, ducksOthers: true).pausesForNotificationSounds)
    }

    /// The word a five-second rewind from `anchor` highlights. A straight scan, so it is not the player's search.
    private func wordFiveSecondsBefore(_ anchor: TimeInterval, times: [TimeInterval]) -> Int {
        let target = anchor - 5
        guard target > 0 else { return 0 }
        var word = 0
        for (i, time) in times.enumerated() where time <= target { word = i }
        return word
    }

    /// Playing at a word whose estimated time is at least eight seconds in, so a five-second rewind has somewhere to go.
    /// No chunk file: `beginPlayingForTests` is the transport, which is all the interruption handler reads.
    private func playerPastTheOpening() async throws -> (NarrationPlayer, NarrationSession, [TimeInterval], Int) {
        let session = device()
        await session.open()
        let times = session.wordTimes()
        let word = try XCTUnwrap(times.lastIndex { $0 >= 8 })
        let player = NarrationPlayer(session: session, title: item.title)
        player.beginPlayingForTests(at: word)
        return (player, session, times, word)
    }

    func testThePlayerPausesOnACallAndRewindsTheHighlightWhenItResumes() async throws {
        let (player, _, times, word) = try await playerPastTheOpening()
        defer { player.stop() }
        XCTAssertEqual(player.state, .playing)

        player.handleAudioInterruption(began: true, shouldResume: false)
        XCTAssertEqual(player.state, .paused)
        XCTAssertEqual(player.currentWord, word, "pausing does not move the highlight")
        let anchor = try XCTUnwrap(player.interruptionElapsed)
        XCTAssertEqual(anchor, times[word], accuracy: 0.001)
        XCTAssertEqual(MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPNowPlayingInfoPropertyPlaybackRate] as? Double, 0)
        #if os(macOS)
        XCTAssertEqual(MPNowPlayingInfoCenter.default().playbackState, .paused)
        #endif

        player.handleAudioInterruption(began: false, shouldResume: true)
        XCTAssertEqual(player.currentWord, wordFiveSecondsBefore(anchor, times: times), "the highlight follows the rewind")
        XCTAssertEqual(player.state, .loading, "resume goes on to open the chunk at the new position")
        XCTAssertEqual(player.interruptionElapsed, anchor, "the anchor remains until audio starts")
        player.handleAudioInterruption(began: false, shouldResume: true)
        XCTAssertEqual(player.interruptionElapsed, anchor, "a duplicate end callback leaves the pending seek intact")
    }

    func testPressingPlayAfterAnInterruptionRewindsWhenTheSystemWillNotResume() async throws {
        let (player, _, times, word) = try await playerPastTheOpening()
        defer { player.stop() }

        player.handleAudioInterruption(began: true, shouldResume: false)
        player.handleAudioInterruption(began: false, shouldResume: false)
        XCTAssertEqual(player.state, .paused)
        XCTAssertEqual(player.currentWord, word)
        let anchor = try XCTUnwrap(player.interruptionElapsed)
        #if os(macOS)
        XCTAssertEqual(MPNowPlayingInfoCenter.default().playbackState, .paused)
        #endif
        XCTAssertEqual(MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPNowPlayingInfoPropertyPlaybackRate] as? Double, 0)

        player.resume()
        XCTAssertEqual(player.currentWord, wordFiveSecondsBefore(anchor, times: times))
        XCTAssertNotEqual(player.currentWord, word)
        XCTAssertEqual(player.state, .loading)
        XCTAssertEqual(player.interruptionElapsed, anchor)
        player.handleAudioInterruption(began: true, shouldResume: false)
        XCTAssertEqual(player.state, .paused)
        XCTAssertEqual(player.interruptionElapsed, anchor, "another interruption during the seek keeps the original rewind")
    }

    func testALockScreenSkipWhilePausedAfterAnInterruptionStaysPaused() async throws {
        // One long sentence after a one-word title, so a ±15 s skip snaps to the title while five seconds stays in the sentence.
        let article = Item(type: .article, title: "A")
        let text = "one two three four five six seven eight nine ten."
        let settings = NarrationSettings()
        let session = NarrationSession(item: article, body: text, folder: folder, settings: settings, pronunciations: [:],
                                       keys: keys, transport: SpeechStub(), transcriber: nil, durationOf: { _ in 30 },
                                       retryDelays: [0, 0, 0])
        await session.open()
        _ = try await session.prepare(chunk: 0)   // durationOf is 30 s, so the words are spread out, not the short estimate
        let times = session.wordTimes()
        let word = session.script.words.count - 1
        let player = NarrationPlayer(session: session, title: article.title)
        defer { player.stop() }
        player.beginPlayingForTests(at: word)
        player.handleAudioInterruption(began: true, shouldResume: false)
        let anchor = try XCTUnwrap(player.interruptionElapsed)
        let rewound = wordFiveSecondsBefore(anchor, times: times)

        player.skip(by: -NarrationControls.skipInterval)
        XCTAssertEqual(player.state, .paused)
        let skipped = try XCTUnwrap(player.currentWord)
        XCTAssertNotEqual(skipped, rewound, "the skip and the five-second rewind land in different places")
        XCTAssertNil(player.interruptionElapsed, "the skip is the position Play will use")
        XCTAssertEqual(MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPNowPlayingInfoPropertyPlaybackRate] as? Double, 0)
        #if os(macOS)
        XCTAssertEqual(MPNowPlayingInfoCenter.default().playbackState, .paused)
        #endif

        player.resume()
        XCTAssertEqual(player.currentWord, skipped, "play continues from the skip, not from five seconds before the call")
    }

    func testChoosingAWordAfterAnInterruptionPlaysThatWord() async throws {
        let (player, _, _, word) = try await playerPastTheOpening()
        defer { player.stop() }
        player.handleAudioInterruption(began: true, shouldResume: false)
        let tapped = word > 0 ? word - 1 : word
        player.play(fromWord: tapped)
        XCTAssertEqual(player.currentWord, tapped)
        XCTAssertNil(player.interruptionElapsed, "a chosen word replaces the interruption")
        player.pause()
        player.resume()
        XCTAssertEqual(player.currentWord, tapped, "the later play does not jump back to the call")
    }

    func testThePlayerDoesNotRewindAPauseTheListenerChose() async throws {
        let (player, _, _, word) = try await playerPastTheOpening()
        defer { player.stop() }
        player.pause()
        XCTAssertEqual(player.state, .paused)
        XCTAssertNil(player.interruptionElapsed)
        XCTAssertEqual(player.currentWord, word)
        XCTAssertEqual(MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPNowPlayingInfoPropertyPlaybackRate] as? Double, 0)
        #if os(macOS)
        XCTAssertEqual(MPNowPlayingInfoCenter.default().playbackState, .paused)
        #endif

        player.resume()
        XCTAssertEqual(player.currentWord, word, "a listener pause does not jump back five seconds")
    }

    // MARK: Offline pinning

    func testPinsFollowTheQueueAndSkipItemsNotInTheIndex() throws {
        let json = """
        {"weekStart":0,"pickedAt":0,"topic":"Wells","entries":[
          {"itemID":"a","title":"A","minutes":5,"reason":""},
          {"itemID":"gone","title":"Gone","minutes":5,"reason":""},
          {"itemID":"b","title":"B","minutes":5,"reason":""},
          {"itemID":"a","title":"A again","minutes":5,"reason":""}]}
        """
        let queue = try JSONDecoder().decode(WeekQueue.self, from: Data(json.utf8))
        let root = URL(fileURLWithPath: "/lib")
        let pins = OfflinePins.pins(queue: queue, relativePaths: ["a": "2026-a.md", "b": "sub/2026-b.md"], library: root)
        XCTAssertEqual(pins.map(\.itemID), ["a", "b"])
        XCTAssertEqual(pins[1].item.path, "/lib/sub/2026-b.md")
        XCTAssertEqual(pins[1].narration.path, "/lib/sub/2026-b.narration")
        XCTAssertEqual(OfflinePins.pins(queue: nil, relativePaths: ["a": "x.md"], library: root), [])
    }

    func testBadgeState() throws {
        XCTAssertEqual(OfflinePins.state(item: .local, narration: []), .downloaded)
        XCTAssertEqual(OfflinePins.state(item: .local, narration: [.local, .downloading]), .downloading)
        XCTAssertEqual(OfflinePins.state(item: .remote, narration: [.local]), .notDownloaded)
        XCTAssertEqual(OfflinePins.state(item: .remote, narration: [.downloading]), .downloading)

        // Outside iCloud (this temp folder): files on disk are local, a placeholder is not.
        try Data("x".utf8).write(to: itemFile)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data().write(to: folder.appendingPathComponent(".abc.mp3.icloud"))
        let pin = try XCTUnwrap(OfflinePins.pins(queue: try JSONDecoder().decode(WeekQueue.self, from: Data("""
            {"weekStart":0,"pickedAt":0,"topic":"T","entries":[{"itemID":"a","title":"A","minutes":1,"reason":""}]}
            """.utf8)), relativePaths: ["a": itemFile.lastPathComponent], library: library).first)
        XCTAssertEqual(OfflinePins.state(of: pin), .notDownloaded)
        try FileManager.default.removeItem(at: folder.appendingPathComponent(".abc.mp3.icloud"))
        try Data("mp3".utf8).write(to: folder.appendingPathComponent("abc.mp3"))
        XCTAssertEqual(OfflinePins.state(of: pin), .downloaded)
    }

    // MARK: SpeechAnalyzer runs

    func testRecogniserRunsBecomeWords() {
        let runs = [TimedRun(text: "The", start: 0), TimedRun(text: " well", start: 0.3), TimedRun(text: " was", start: 0.7),
                    TimedRun(text: "n't", start: 0.9), TimedRun(text: " deep at all.", start: 1.2)]
        XCTAssertEqual(TimedRuns.words(from: runs), [
            TimedWord(start: 0, text: "The"), TimedWord(start: 0.3, text: "well"), TimedWord(start: 0.7, text: "wasn't"),
            TimedWord(start: 1.2, text: "deep"), TimedWord(start: 1.2, text: "at"), TimedWord(start: 1.2, text: "all."),
        ])
    }

    func testFallbackTranscriberUsesTheFallbackWhenThePrimaryFails() async throws {
        struct Failing: Transcriber {
            func transcribe(audioFile: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> [TimedWord] {
                throw TranscriptionError.recognizerUnavailable("no model")
            }
        }
        struct Fixed: Transcriber {
            func transcribe(audioFile: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> [TimedWord] {
                [TimedWord(start: 0, text: "ok")]
            }
        }
        let t = FallbackTranscriber(primary: Failing(), fallback: Fixed())
        let words = try await t.transcribe(audioFile: itemFile, progress: { _ in })
        XCTAssertEqual(words.map(\.text), ["ok"])
    }
}
