import Foundation
#if os(iOS)
import AVFoundation
#endif

/// The pure parts of playback control, shared by the Mac and the phone (ticket 17) and tested in the package:
/// sentence skips, the lock screen's ±15 s buttons (including a skip while paused), rates, and what an audio
/// interruption does: pause, then resume five seconds earlier.
public enum NarrationControls {
    /// The speeds the player offers (and the lock screen's rate menu lists).
    public static let speeds: [Float] = [0.8, 1, 1.15, 1.25, 1.5, 1.75, 2]
    /// The lock screen / Control Center skip buttons show ±15 s.
    public static let skipInterval: TimeInterval = 15
    /// "Previous sentence" within this long of a sentence's start goes back one more.
    public static let restartWindow: TimeInterval = 1.5

    /// The commands the phone's lock screen, Control Center and AirPods send, as the player acts on them.
    public enum Remote: Equatable, Sendable {
        case play, pause, toggle
        /// Next / previous track (AirPods double / triple press): one sentence.
        case nextSentence, previousSentence
        /// The ±15 s buttons: about that far, landing on a sentence start.
        case skip(TimeInterval)
        case rate(Float)
    }

    /// The word to play from for "previous sentence": the current sentence's start, or the one before when within
    /// `restartWindow` of it. `sinceSentenceStart` is how long the current sentence has been playing (nil: unknown).
    public static func previousSentence(word: Int, sentences: [Range<Int>], sentenceOf: (Int) -> Int,
                                        sinceSentenceStart: TimeInterval?) -> Int {
        let s = sentenceOf(word)
        if s > 0, let t = sinceSentenceStart, t < restartWindow { return sentences[s - 1].lowerBound }
        return sentences[s].lowerBound
    }

    /// The word to play from for "next sentence", or nil at the last sentence.
    public static func nextSentence(word: Int, sentences: [Range<Int>], sentenceOf: (Int) -> Int) -> Int? {
        let s = sentenceOf(word)
        return s + 1 < sentences.count ? sentences[s + 1].lowerBound : nil
    }

    /// Skips about `seconds` (negative: back) from `word`, then snaps to the start of the sentence holding that time,
    /// moving at least one sentence in that direction. `times[i]` is when word `i` starts, in seconds into the article.
    public static func skip(from word: Int, by seconds: TimeInterval, times: [TimeInterval], sentences: [Range<Int>],
                            sentenceOf: (Int) -> Int) -> Int {
        guard !times.isEmpty, !sentences.isEmpty, times.indices.contains(word) else { return word }
        let target = times[word] + seconds
        // Last word starting at or before the target.
        var lo = 0, hi = times.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if times[mid] <= target { lo = mid } else { hi = mid - 1 }
        }
        let here = sentenceOf(word)
        var s = sentenceOf(lo)
        if seconds > 0 {
            // Landing mid-sentence going forward: the next sentence start (never replay what was skipped over).
            if sentences[s].lowerBound < lo || s <= here { s += 1 }
            if s >= sentences.count { return sentences[sentences.count - 1].lowerBound }
        } else if seconds < 0 {
            if s >= here { s = max(0, here - 1) }
        }
        return sentences[s].lowerBound
    }

    /// The player's transport, as far as a skip needs to know it. Matches `NarrationPlayer.State`.
    public enum Playback: Equatable, Sendable {
        case idle, loading, playing, paused, waiting, finished
    }

    /// A paused article stays paused. Playing, loading a chunk, or waiting for the next one keeps going, so a
    /// second skip during that seek does not stop a playing article. Idle and finished are unchanged from a skip
    /// that starts playback: the lock screen is not showing them.
    public static func resumesAfterSkip(_ playback: Playback) -> Bool {
        playback != .paused
    }

    /// Where a ±15 s skip lands, and what Now Playing should show afterwards.
    public struct SkipResult: Equatable, Sendable {
        public var word: Int
        public var playing: Bool
        public var elapsed: TimeInterval
        public var playbackRate: Double
    }

    /// `playing` comes from `resumesAfterSkip`. A skip while paused stays paused: the playhead moves, `playbackRate`
    /// is 0, and `elapsed` is the new position. A skip while playing keeps playing at `rate`.
    public static func skipResult(from word: Int, by seconds: TimeInterval, times: [TimeInterval], sentences: [Range<Int>],
                                  sentenceOf: (Int) -> Int, playing: Bool, rate: Float) -> SkipResult {
        let landing = skip(from: word, by: seconds, times: times, sentences: sentences, sentenceOf: sentenceOf)
        return SkipResult(word: landing, playing: playing, elapsed: elapsed(atWord: landing, times: times),
                          playbackRate: playbackRate(playing: playing, rate: rate))
    }

    /// Seconds into the article at which `word` starts, for the lock screen's elapsed time. 0 when it is unknown.
    public static func elapsed(atWord word: Int, times: [TimeInterval]) -> TimeInterval {
        times.indices.contains(word) ? times[word] : 0
    }

    /// Now Playing's playback rate. 0 while paused, so the lock screen keeps showing paused after a skip.
    public static func playbackRate(playing: Bool, rate: Float) -> Double {
        playing ? Double(rate) : 0
    }

    /// The offered speed nearest to `rate` (the lock screen can send any value).
    public static func nearestSpeed(_ rate: Float) -> Float {
        speeds.min { abs($0 - rate) < abs($1 - rate) } ?? 1
    }

    /// After an interruption (a call, Siri, an Apple Watch or Fitness notification) ends: resume only if it was
    /// playing when it began and the system says resuming is appropriate.
    public static func resumeAfterInterruption(wasPlaying: Bool, shouldResume: Bool) -> Bool {
        wasPlaying && shouldResume
    }

    /// How far before the interruption playback starts again. Clamped to the beginning of the article.
    public static let interruptionRewind: TimeInterval = 5

    /// The session an article is played on. A phone call, Watch notification or Fitness notification should pause
    /// the article. `.mixWithOthers` lets that sound duck the article while `AVAudioPlayer` keeps its rate, so Now
    /// Playing never shows paused. `.duckOthers` is the wrong way round for an article and leaves the playhead
    /// running under the same short sound. With neither option, the sound is an interruption (`began` / `ended`).
    public struct ArticleAudioSession: Equatable, Sendable {
        public var mixesWithOthers: Bool
        public var ducksOthers: Bool

        public init(mixesWithOthers: Bool, ducksOthers: Bool) {
            self.mixesWithOthers = mixesWithOthers
            self.ducksOthers = ducksOthers
        }

        /// False when a notification sound ducks the article instead of pausing it.
        public var pausesForNotificationSounds: Bool { !mixesWithOthers && !ducksOthers }
    }

    public static let articleAudioSession = ArticleAudioSession(mixesWithOthers: false, ducksOthers: false)

    #if os(iOS)
    /// Category options for `articleAudioSession`. Empty, so a notification sound interrupts instead of ducking.
    public static var articleCategoryOptions: AVAudioSession.CategoryOptions {
        var options: AVAudioSession.CategoryOptions = []
        if articleAudioSession.mixesWithOthers { options.insert(.mixWithOthers) }
        if articleAudioSession.ducksOthers { options.insert(.duckOthers) }
        return options
    }
    #endif

    /// Where the article is, and whether an interruption still owes it a five-second rewind.
    /// `interruptedAt` is the elapsed time when playback was paused by an interruption. It stays nil for a pause
    /// the listener chose, and a skip while paused clears it so the skip is where Play continues.
    public struct ListeningTransport: Equatable, Sendable {
        public var playback: Playback
        public var elapsed: TimeInterval
        public var word: Int
        public var rate: Float
        public var interruptedAt: TimeInterval?

        public init(playback: Playback, elapsed: TimeInterval, word: Int, rate: Float, interruptedAt: TimeInterval? = nil) {
            self.playback = playback
            self.elapsed = elapsed
            self.word = word
            self.rate = rate
            self.interruptedAt = interruptedAt
        }

        /// Now Playing's rate. 0 while paused, including for the whole interruption.
        public var playbackRate: Double { NarrationControls.playbackRate(playing: playback == .playing, rate: rate) }
    }

    public enum InterruptionEvent: Equatable, Sendable {
        case began
        case ended(shouldResume: Bool)
    }

    /// What an interruption does. Began while playing, loading or waiting pauses where it is (rate 0). Only audio
    /// that was actually playing (`playback == .playing`) arms the rewind. Ended with `shouldResume` then plays
    /// from five seconds before that point. Without `shouldResume` it stays paused until the listener presses play.
    public static func afterInterruption(_ event: InterruptionEvent, _ state: ListeningTransport,
                                         times: [TimeInterval]) -> ListeningTransport {
        switch event {
        case .began:
            guard state.playback == .playing || state.playback == .loading || state.playback == .waiting else { return state }
            var paused = state
            paused.playback = .paused
            paused.interruptedAt = state.playback == .playing ? state.elapsed : state.interruptedAt
            return paused
        case .ended(let shouldResume):
            guard state.interruptedAt != nil,
                  resumeAfterInterruption(wasPlaying: true, shouldResume: shouldResume) else { return state }
            return rewound(from: state, times: times)
        }
    }

    /// Play pressed while paused. After an interruption, the playhead moves back five seconds first. A pause the
    /// listener chose, or a skip that cleared the interruption, continues from the current place.
    public static func afterListenerPlay(_ state: ListeningTransport, times: [TimeInterval]) -> ListeningTransport {
        guard state.interruptedAt != nil else {
            var playing = state
            playing.playback = .playing
            return playing
        }
        return rewound(from: state, times: times)
    }

    /// Five seconds before `interruptedAt`, never before the start. `word` is the one the highlight shows there.
    private static func rewound(from state: ListeningTransport, times: [TimeInterval]) -> ListeningTransport {
        let elapsed = max(0, (state.interruptedAt ?? state.elapsed) - interruptionRewind)
        return ListeningTransport(playback: .playing, elapsed: elapsed, word: word(atElapsed: elapsed, times: times),
                                  rate: state.rate, interruptedAt: nil)
    }

    /// The last word that has started by `elapsed` (the highlight at that playhead).
    static func word(atElapsed elapsed: TimeInterval, times: [TimeInterval]) -> Int {
        guard let first = times.first else { return 0 }
        if elapsed <= first { return 0 }
        var lo = 0, hi = times.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if times[mid] <= elapsed { lo = mid } else { hi = mid - 1 }
        }
        return lo
    }
}
