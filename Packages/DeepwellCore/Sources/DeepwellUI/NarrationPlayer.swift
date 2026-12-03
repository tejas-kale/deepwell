import AVFoundation
import Foundation
import MediaPlayer
import Observation
import DeepwellModel
import DeepwellNarration
import DeepwellTranscription
#if os(iOS)
import UIKit
#endif

/// Plays one article's narration: chunk MP3s from `NarrationSession` back to back, chunks generated ahead, the spoken
/// word tracked for the highlight, the position saved, and Now Playing / remote commands wired up. One per open
/// article; the reader stops it when it goes away. Shared by the Mac and the phone since ticket 17.
///
/// Platform seams (`#if os(iOS)`): the audio session (`.playback`, spoken audio, long-form, no mix and no duck),
/// interruptions and route changes, the lock screen's ±15 s skip and rate commands, elapsed/duration and a "Buffering"
/// line on the lock screen, and a background task while a chunk is still being generated. The Mac's commands and Now
/// Playing are as in ticket 11. An interruption pauses (Now Playing rate 0). Resuming, on `.shouldResume` or when the
/// listener presses play, starts five seconds earlier and the highlight follows. A pause the listener chose does not.
@Observable
@MainActor
public final class NarrationPlayer {
    public enum State: Equatable { case idle, loading, playing, paused, waiting, finished }

    public static let speeds: [Float] = NarrationControls.speeds
    private static let rateKey = "narration.rate"
    #if os(iOS)
    /// One more chunk ahead on the phone: playback in the background stops if it runs out.
    private static let lookahead = 3
    #else
    private static let lookahead = 2
    #endif
    private static let highlightLead: TimeInterval = 0.08

    public let session: NarrationSession
    public let title: String
    public private(set) var state: State = .idle
    /// Global script word being spoken (or where playback is parked).
    public private(set) var currentWord: Int?
    public private(set) var error: String?
    public var rate: Float = UserDefaults.standard.object(forKey: rateKey) as? Float ?? 1 {
        didSet {
            if state == .playing, let player, player.isPlaying { player.rate = rate }
            UserDefaults.standard.set(rate, forKey: Self.rateKey)
            updateNowPlaying()
        }
    }

    /// 0...1 through the article, reported as words go by.
    public var onProgress: (Double) -> Void = { _ in }
    /// The last chunk finished.
    public var onFinished: () -> Void = {}

    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var delegate: Delegate?
    @ObservationIgnored private var chunk = 0
    @ObservationIgnored private var lastPlayingOffset: TimeInterval = 0
    @ObservationIgnored private var ticker: Timer?
    @ObservationIgnored private var lastSaved = Date.distantPast
    @ObservationIgnored private var playTask: Task<Void, Never>?
    @ObservationIgnored private var remoteTargets: [(MPRemoteCommand, Any)] = []
    /// Elapsed time captured when an interruption paused audio that was playing. Nil after a listener pause, a skip,
    /// or once the rewind has started playing. Until then, a retry uses the same anchor.
    @ObservationIgnored private var interruptedAt: TimeInterval?
    /// The same instant, for tests. Nil when the next play should not rewind.
    var interruptionElapsed: TimeInterval? { interruptedAt }

    /// Elapsed time to publish while the player is between files (the rewound position, before the chunk opens).
    @ObservationIgnored private var parkedElapsed: TimeInterval?
    #if os(iOS)
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    #endif

    public init(session: NarrationSession, title: String) {
        self.session = session
        self.title = title
    }

    public var isActive: Bool { state != .idle }

    /// Fraction of the article heard.
    public var progress: Double { session.progress(atWord: currentWord ?? session.position) }

    /// Is audio ahead still being made?
    public var isGenerating: Bool { session.statuses.contains(.generating) }

    // MARK: Controls

    /// Listen: resume where the article was left (on this device or, through the manifest, another one), or start
    /// over if it was finished.
    public func start() {
        playTask?.cancel()
        state = .loading
        playTask = Task {
            await session.refreshPosition()
            guard !Task.isCancelled else { return }
            let saved = session.position
            play(fromWord: saved >= session.script.words.count - 1 ? 0 : saved)
        }
    }

    public func toggle() {
        switch state {
        case .idle, .finished: start()
        case .playing: pause()
        case .paused: resume()
        case .loading, .waiting: pause()
        }
    }

    public func pause() {
        interruptedAt = nil
        playTask?.cancel()
        player?.pause()
        state = .paused
        savePosition(force: true)
        updateNowPlaying()
        endBackgroundTask()
    }

    public func resume() {
        if let anchor = interruptedAt {
            let times = session.wordTimes()
            let word = currentWord ?? session.position
            let after = NarrationControls.afterListenerPlay(
                .init(playback: playback, elapsed: anchor, word: word, rate: rate, interruptedAt: anchor), times: times)
            let spoken = highlightWord(after.word)
            let wordStart = NarrationControls.elapsed(atWord: spoken, times: times)
            beginSeek(toWord: spoken, resuming: true, extraOffset: max(0, after.elapsed - wordStart),
                      displayElapsed: after.elapsed, interruptionAnchor: anchor)
            return
        }
        playTask?.cancel()
        playTask = Task {
            // Stopped here, listened on another device meanwhile: pick up where that one stopped.
            let hasNewPosition = await session.refreshPosition()
            guard !Task.isCancelled, state == .paused else { return }
            if hasNewPosition, session.position != currentWord {
                play(fromWord: session.position)
                return
            }
            if let player, error == nil, chunk < session.script.chunks.count, player.currentTime < player.duration {
                do {
                    try playAudio(player)
                    startTicker()
                    updateNowPlaying()
                } catch {
                    fail(error)
                }
            } else {
                play(fromWord: currentWord ?? session.position)
            }
        }
    }

    public func stop() {
        playTask?.cancel()
        ticker?.invalidate(); ticker = nil
        interruptedAt = nil
        parkedElapsed = nil
        if state != .idle { savePosition(force: true) }
        player?.stop(); player = nil
        state = .idle
        clearNowPlaying()
        endBackgroundTask()
        #if os(iOS)
        for o in observers { NotificationCenter.default.removeObserver(o) }
        observers = []
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        #endif
    }

    public func retry() {
        if interruptedAt != nil { resume() } else { play(fromWord: currentWord ?? session.position) }
    }

    /// Back to the start of this sentence, or the previous one when within the first second and a half of it.
    public func previousSentence() {
        guard let w = currentWord else { return }
        let previous = NarrationControls.previousSentence(word: w, sentences: session.script.sentences,
                                                          sentenceOf: sentenceOf, sinceSentenceStart: sinceSentenceStart(w))
        beginSeek(toWord: previous, resuming: state != .paused)
    }

    public func nextSentence() {
        guard let w = currentWord,
              let next = NarrationControls.nextSentence(word: w, sentences: session.script.sentences, sentenceOf: sentenceOf)
        else { return }
        beginSeek(toWord: next, resuming: state != .paused)
    }

    /// The lock screen's ±15 s: about that far, landing on a sentence start. A skip while paused stays paused.
    /// It also drops a pending interruption rewind, so Play continues from the skip rather than from five seconds
    /// before the interruption.
    public func skip(by seconds: TimeInterval) {
        guard let w = currentWord else { return }
        let result = NarrationControls.skipResult(
            from: w, by: seconds, times: session.wordTimes(),
            sentences: session.script.sentences, sentenceOf: sentenceOf,
            playing: NarrationControls.resumesAfterSkip(playback), rate: rate)
        beginSeek(toWord: result.word, resuming: result.playing, displayElapsed: result.elapsed)
    }

    /// `State` as the transport `resumesAfterSkip` decides from.
    private var playback: NarrationControls.Playback {
        switch state {
        case .idle: .idle
        case .loading: .loading
        case .playing: .playing
        case .paused: .paused
        case .waiting: .waiting
        case .finished: .finished
        }
    }

    private func sentenceOf(_ w: Int) -> Int { session.script.words[w].sentence }

    /// How long the current sentence has been playing, if its start is in the playing chunk.
    private func sinceSentenceStart(_ w: Int) -> TimeInterval? {
        let start = session.script.sentences[sentenceOf(w)].lowerBound
        guard let player, let starts = session.starts(chunk: chunk), session.script.chunk(containing: start) == chunk
        else { return nil }
        return player.currentTime - starts[start - session.script.chunks[chunk].words.lowerBound]
    }

    /// Tap or click on a word: play from it.
    public func play(fromWord word: Int) {
        beginSeek(toWord: word, resuming: true)
    }

    /// Moves to `word`. `resuming` is false for a skip while paused: the playhead moves, the player stays paused, and
    /// Now Playing is published (rate 0, the new elapsed time) before this returns.
    ///
    /// `extraOffset` is how far past the word's start the playhead should sit, so a five-second rewind lands on that
    /// instant rather than the start of the word. `displayElapsed` is what Now Playing shows until the file is open.
    /// Keep the interruption anchor until audio actually starts, so a failed restart can be retried.
    private func beginSeek(toWord word: Int, resuming: Bool, extraOffset: TimeInterval = 0,
                           displayElapsed: TimeInterval? = nil, interruptionAnchor: TimeInterval? = nil) {
        guard !session.script.words.isEmpty else { return }
        interruptedAt = interruptionAnchor
        playTask?.cancel()
        player?.stop()
        player = nil
        error = nil
        currentWord = word
        parkedElapsed = displayElapsed
        registerRemote()
        observeAudioSession()
        guard resuming else {
            // A paused seek only moves the playhead. Opening audio is deferred until Play.
            ticker?.invalidate(); ticker = nil
            state = .paused
            refreshLockScreen()
            endBackgroundTask()
            savePosition(force: true)
            return
        }
        state = .loading
        beginBackgroundTask()
        refreshLockScreen()
        playTask = Task {
            do {
                let (prepared, offset) = try await session.seek(toWord: word)
                guard !Task.isCancelled, state != .paused else { return }
                startPlayer(prepared, at: offset + extraOffset)
            } catch {
                if !Task.isCancelled { fail(error) }
            }
        }
    }

    // MARK: Playback

    private enum PlaybackError: LocalizedError {
        case couldNotStart

        var errorDescription: String? { "Couldn't start audio playback." }
    }

    private func playAudio(_ audio: AVAudioPlayer, at offset: TimeInterval? = nil) throws {
        try activateAudioSession()
        if let offset {
            audio.prepareToPlay()
            audio.currentTime = min(max(0, offset), max(0, audio.duration - 0.05))
        }
        audio.rate = rate
        guard audio.play() else { throw PlaybackError.couldNotStart }
        interruptedAt = nil
        parkedElapsed = nil
        lastPlayingOffset = audio.currentTime
        state = .playing
    }

    private func startPlayer(_ p: PreparedChunk, at offset: TimeInterval) {
        do {
            let audio = try AVAudioPlayer(contentsOf: p.file)
            let delegate = Delegate { [weak self] finishedPlayer in
                guard let self, let active = self.player,
                      ObjectIdentifier(active) == finishedPlayer, self.state == .playing else { return }
                self.chunkFinished()
            }
            audio.delegate = delegate
            audio.enableRate = true
            try playAudio(audio, at: offset)
            player = audio
            self.delegate = delegate
            chunk = p.index
            startTicker()
            prefetch(after: p.index)
            updateNowPlaying()
            endBackgroundTask()
        } catch {
            fail(error)
        }
    }

    private func prefetch(after index: Int) {
        let last = min(session.script.chunks.count - 1, index + Self.lookahead)
        guard index + 1 <= last else { return }
        for i in (index + 1)...last where session.statuses[i] != .ready && session.statuses[i] != .generating {
            Task { _ = try? await session.prepare(chunk: i) }
        }
    }

    private func chunkFinished() {
        ticker?.invalidate(); ticker = nil
        player = nil   // a finished AVAudioPlayer rewinds to 0; never resume it
        let next = chunk + 1
        guard next < session.script.chunks.count else {
            currentWord = session.script.words.count - 1
            state = .finished
            session.setPosition(word: 0)   // a finished article starts over next time
            onProgress(1)
            onFinished()
            clearNowPlaying()
            return
        }
        state = session.statuses[next] == .ready ? .loading : .waiting
        currentWord = session.script.chunks[next].words.lowerBound
        // The next chunk isn't ready: playback waits; in the background, keep running until it is (or iOS says stop).
        if state == .waiting { beginBackgroundTask() }
        refreshLockScreen()
        playTask = Task {
            do {
                let p = try await session.prepare(chunk: next)
                guard !Task.isCancelled else { return }
                startPlayer(p, at: 0)
            } catch {
                if !Task.isCancelled { fail(error) }
            }
        }
    }

    private func fail(_ e: Error) {
        error = (e as? LocalizedError)?.errorDescription ?? e.localizedDescription
        state = .paused
        player = nil
        updateNowPlaying()
        endBackgroundTask()
    }

    private func startTicker() {
        ticker?.invalidate()
        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        // Keep the current word fresh while UIKit tracks a drag or decelerates.
        RunLoop.main.add(timer, forMode: .common)
        ticker = timer
    }

    private func tick() {
        guard let player, state == .playing, player.isPlaying else { return }
        lastPlayingOffset = player.currentTime
        // A little ahead of the playhead: audio output latency plus a frame to redraw.
        if let w = session.wordAt(chunk: chunk, time: player.currentTime + Self.highlightLead), w != currentWord {
            currentWord = w
            onProgress(session.progress(atWord: w))
            if savePosition(force: false) { refreshLockScreen() }
        }
    }

    /// Returns true when it saved (every 5 s while playing, or forced).
    @discardableResult
    private func savePosition(force: Bool) -> Bool {
        guard let w = currentWord, force || Date().timeIntervalSince(lastSaved) > 5 else { return false }
        lastSaved = Date()
        session.setPosition(word: w)
        return true
    }

    // MARK: Audio session (iOS)

    private func activateAudioSession() throws {
        #if os(iOS)
        let s = AVAudioSession.sharedInstance()
        // Use a nonmixing session so iOS can interrupt speech for higher-priority audio.
        try s.setCategory(.playback, mode: .spokenAudio, policy: .longFormAudio,
                           options: NarrationControls.articleCategoryOptions)
        try s.setActive(true)
        #endif
    }

    private func observeAudioSession() {
        #if os(iOS)
        guard observers.isEmpty else { return }
        let nc = NotificationCenter.default
        let session = AVAudioSession.sharedInstance()
        if #available(iOS 27, *) {
            // Resumption recommendations can arrive even when the interrupting app never sends an end event.
            observers.append(nc.addObserver(forName: AVAudioSession.didBecomeInactiveNotification,
                                           object: session, queue: .main) { [weak self] notification in
                guard let context = notification.userInfo?[AVAudioSession.deactivationContextKey]
                        as? AVAudioSession.DeactivationContext, context.source == .system else { return }
                MainActor.assumeIsolated {
                    self?.handleAudioInterruption(began: true, shouldResume: false)
                }
            })
            observers.append(nc.addObserver(forName: AVAudioSession.resumptionRecommendationNotification,
                                           object: session, queue: .main) { [weak self] notification in
                guard let context = notification.userInfo?[AVAudioSession.resumptionContextKey]
                        as? AVAudioSession.ResumptionContext else { return }
                MainActor.assumeIsolated {
                    self?.handleAudioInterruption(began: false, shouldResume: context.recommendation == .shouldResume)
                }
            })
        } else {
            observers.append(nc.addObserver(forName: AVAudioSession.interruptionNotification,
                                           object: session, queue: .main) { [weak self] notification in
                guard let type = (notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt)
                        .flatMap(AVAudioSession.InterruptionType.init) else { return }
                let options = AVAudioSession.InterruptionOptions(
                    rawValue: notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0)
                MainActor.assumeIsolated {
                    self?.handleAudioInterruption(began: type == .began, shouldResume: options.contains(.shouldResume))
                }
            })
        }
        observers.append(nc.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] n in
            let reason = (n.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt).flatMap(AVAudioSession.RouteChangeReason.init)
            // Headphones unplugged or AirPods taken out: pause, as Music does.
            guard reason == .oldDeviceUnavailable else { return }
            MainActor.assumeIsolated { if self?.state == .playing { self?.pause() } }
        })
        #endif
    }

    /// Sets the transport to playing at `word` without opening a chunk file. Interruption tests use it: a fake MP3
    /// never becomes an `AVAudioPlayer`, and the pause / rewind decisions only need the transport and the word times.
    func beginPlayingForTests(at word: Int) {
        currentWord = word
        state = .playing
        error = nil
        registerRemote()
        updateNowPlaying()
    }

    /// Began pauses (lock screen and Now Playing at rate 0). Ended with `shouldResume`, or a later press of play,
    /// rewinds five seconds from the interruption and plays; the highlight follows `currentWord`. A listener pause
    /// does not rewind. Headphones coming out are a plain pause, not this path.
    func handleAudioInterruption(began: Bool, shouldResume: Bool) {
        guard began || state == .paused else { return }
        let times = session.wordTimes()
        let word = currentWord ?? session.position
        let before = NarrationControls.ListeningTransport(
            playback: playback, elapsed: currentArticleElapsed(), word: word, rate: rate, interruptedAt: interruptedAt)
        let event: NarrationControls.InterruptionEvent = began ? .began : .ended(shouldResume: shouldResume)
        let after = NarrationControls.afterInterruption(event, before, times: times)
        if !began, state == .paused, after.playback == .playing, before.interruptedAt != nil {
            resume()
            return
        }
        let wasUnderway = before.playback == .playing || before.playback == .loading || before.playback == .waiting
        if after.playback == .paused, wasUnderway {
            pause()
        }
        interruptedAt = after.interruptedAt
    }

    /// A silent token (a dropped URL) shares the next word's time. Highlight the spoken word, as `wordAt` does.
    private func highlightWord(_ word: Int) -> Int {
        guard session.script.words.indices.contains(word) else { return word }
        var spoken = word
        while spoken > 0, session.script.words[spoken].spoken.isEmpty { spoken -= 1 }
        return spoken
    }

    /// Seconds into the article at the audio playhead, or at the current word when nothing is loaded yet.
    private func currentArticleElapsed() -> TimeInterval {
        if let player {
            // AVAudioPlayer may already have stopped and reset its time by the time iOS posts the interruption.
            return session.elapsed(chunk: chunk, offset: max(player.currentTime, lastPlayingOffset))
        }
        if let parkedElapsed { return parkedElapsed }
        return NarrationControls.elapsed(atWord: currentWord ?? session.position, times: session.wordTimes())
    }

    private func beginBackgroundTask() {
        #if os(iOS)
        guard backgroundTask == .invalid else { return }
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "narration") { [weak self] in
            MainActor.assumeIsolated { self?.endBackgroundTask() }
        }
        #endif
    }

    private func endBackgroundTask() {
        #if os(iOS)
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
        #endif
    }

    // MARK: Now Playing and remote commands

    private func registerRemote() {
        guard remoteTargets.isEmpty else { return }
        let c = MPRemoteCommandCenter.shared()
        func on(_ cmd: MPRemoteCommand, publishBeforeReturning: Bool = false, _ f: @escaping @MainActor (NarrationPlayer, MPRemoteCommandEvent) -> Void) {
            let t = cmd.addTarget { [weak self] event in
                guard let self else { return .commandFailed }
                let apply = { MainActor.assumeIsolated { f(self, event) } }
                if publishBeforeReturning {
                    // Publish the skip's new elapsed time and rate before acknowledging the command.
                    if Thread.isMainThread {
                        apply()
                    } else {
                        DispatchQueue.main.sync(execute: apply)
                    }
                } else {
                    Task { @MainActor in f(self, event) }
                }
                return .success
            }
            cmd.isEnabled = true
            remoteTargets.append((cmd, t))
        }
        on(c.togglePlayPauseCommand) { p, _ in p.toggle() }
        on(c.playCommand) { p, _ in
            switch p.state {
            case .idle, .paused, .finished: p.toggle()
            case .playing, .loading, .waiting: break
            }
        }
        on(c.pauseCommand) { p, _ in p.pause() }
        on(c.nextTrackCommand, publishBeforeReturning: true) { p, _ in p.nextSentence() }
        on(c.previousTrackCommand, publishBeforeReturning: true) { p, _ in p.previousSentence() }
        #if os(iOS)
        c.skipForwardCommand.preferredIntervals = [NSNumber(value: NarrationControls.skipInterval)]
        c.skipBackwardCommand.preferredIntervals = [NSNumber(value: NarrationControls.skipInterval)]
        on(c.skipForwardCommand, publishBeforeReturning: true) { p, e in p.skip(by: (e as? MPSkipIntervalCommandEvent)?.interval ?? NarrationControls.skipInterval) }
        on(c.skipBackwardCommand, publishBeforeReturning: true) { p, e in p.skip(by: -((e as? MPSkipIntervalCommandEvent)?.interval ?? NarrationControls.skipInterval)) }
        c.changePlaybackRateCommand.supportedPlaybackRates = Self.speeds.map { NSNumber(value: $0) }
        on(c.changePlaybackRateCommand) { p, e in
            if let r = (e as? MPChangePlaybackRateCommandEvent)?.playbackRate { p.rate = NarrationControls.nearestSpeed(r) }
        }
        #endif
    }

    /// iOS only: the lock screen also shows loading/buffering and keeps its elapsed time in step. The Mac's Now Playing
    /// updates only where it did in ticket 11.
    private func refreshLockScreen() {
        #if os(iOS)
        updateNowPlaying()
        #endif
    }

    private func updateNowPlaying() {
        guard state != .idle else { return }
        let center = MPNowPlayingInfoCenter.default()
        #if os(iOS)
        let waiting = state == .loading || state == .waiting
        let elapsed: TimeInterval
        if let player {
            elapsed = session.elapsed(chunk: chunk, offset: player.currentTime)
        } else if let parkedElapsed {
            elapsed = parkedElapsed
        } else if let word = currentWord {
            elapsed = NarrationControls.elapsed(atWord: word, times: session.wordTimes())
        } else {
            elapsed = 0
        }
        let shownRate = NarrationControls.playbackRate(playing: state == .playing, rate: rate)
        let line = error.map { "Paused: \($0)" } ?? (waiting ? "Buffering…" : "Deepwell")
        center.nowPlayingInfo = [
            MPMediaItemPropertyTitle: title,
            // There's no buffering flag for the lock screen: say it in the second line while a chunk is generated.
            MPMediaItemPropertyArtist: line,
            MPMediaItemPropertyPlaybackDuration: session.totalDuration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: elapsed,
            MPNowPlayingInfoPropertyPlaybackRate: shownRate,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
            MPNowPlayingInfoPropertyPlaybackProgress: progress,
        ]
        #else
        center.nowPlayingInfo = [
            MPMediaItemPropertyTitle: title,
            MPMediaItemPropertyArtist: "Deepwell",
            MPNowPlayingInfoPropertyPlaybackRate: NarrationControls.playbackRate(playing: state == .playing, rate: rate),
            MPNowPlayingInfoPropertyPlaybackProgress: progress,
        ]
        center.playbackState = state == .playing ? .playing : .paused
        #endif
    }

    private func clearNowPlaying() {
        for (cmd, t) in remoteTargets { cmd.removeTarget(t) }
        remoteTargets = []
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        #if os(macOS)
        MPNowPlayingInfoCenter.default().playbackState = .stopped
        #endif
    }

    private final class Delegate: NSObject, AVAudioPlayerDelegate {
        let finished: @MainActor (ObjectIdentifier) -> Void
        init(_ finished: @escaping @MainActor (ObjectIdentifier) -> Void) { self.finished = finished }
        func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
            guard flag else { return }
            let identity = ObjectIdentifier(player)
            Task { @MainActor in self.finished(identity) }
        }
    }
}
