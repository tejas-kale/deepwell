import Foundation
import Observation
import AVFoundation
import DeepwellModel
import DeepwellTagging
import DeepwellTranscription
import DeepwellIndex
import DeepwellLibrary

/// Which speech model and voice narrate articles. Stored by the app in UserDefaults.
public struct NarrationSettings: Codable, Equatable, Sendable {
    public static let defaultModel = "microsoft/mai-voice-2-flash"
    /// The 30 prebuilt voices supported by Gemini 3.8 Flash and Flash-Lite TTS.
    public static let geminiVoices: [String] = [
        "Kore", "Charon", "Aoede", "Puck", "Zephyr", "Fenrir",
        "Leda", "Orus", "Callirrhoe", "Autonoe", "Enceladus", "Iapetus",
        "Umbriel", "Algieba", "Despina", "Erinome", "Algenib", "Rasalgethi",
        "Laomedeia", "Achernar", "Alnilam", "Schedar", "Gacrux", "Pulcherrima",
        "Achird", "Zubenelgenubi", "Vindemiatrix", "Sadachbia", "Sadaltager", "Sulafat",
    ]
    /// Known voices per model. Other model IDs and voices can be typed in Settings.
    public static let voicesByModel: [(model: String, name: String, voices: [String])] = [
        ("microsoft/mai-voice-2-flash", "MAI-Voice-2 Flash", ["en-US-Harper:MAI-Voice-2"]),
        ("microsoft/mai-voice-2", "MAI-Voice-2", ["en-US-Harper:MAI-Voice-2"]),
        ("deepgram/flux-tts:free", "Deepgram Flux (free)", ["flux-haley-en"]),
        ("gemini-3.8-flash-tts", "Gemini 3.8 Flash TTS", geminiVoices),
        ("gemini-3.8-flash-lite-tts", "Gemini 3.8 Flash-Lite TTS", geminiVoices),
    ]

    public var model: String
    public var voice: String

    public var provider: SpeechProvider { Self.provider(for: model) }

    public init(model: String = defaultModel, voice: String? = nil) {
        self.model = model
        self.voice = voice ?? Self.defaultVoice(for: model) ?? "en-US-Harper:MAI-Voice-2"
    }

    public static func provider(for model: String) -> SpeechProvider {
        model.lowercased().hasPrefix("gemini-") ? .gemini : .openRouter
    }

    public static func defaultVoice(for model: String) -> String? {
        voicesByModel.first { $0.model == model }?.voices.first
    }
}

public enum ChunkStatus: Equatable, Sendable {
    case missing, generating, ready
    case failed(String)
}

/// A chunk's audio, ready to play: the MP3 and the start time of each of its words (relative to the chunk).
public struct PreparedChunk: Equatable, Sendable {
    public var index: Int
    public var file: URL
    public var duration: TimeInterval
    /// One per word in `script.chunks[index].words`, in order, non-decreasing.
    public var starts: [TimeInterval]
}

/// What is saved in `<item>.narration/manifest.json`.
struct NarrationManifest: Codable, Equatable {
    struct Chunk: Codable, Equatable {
        var file: String
        var duration: TimeInterval
        var starts: [TimeInterval]
        /// False while the times are a proportional estimate.
        var aligned: Bool
        /// Which `WordAligner.version` produced the times; older alignments are redone.
        var alignVersion: Int?
        /// True when the audio's length could not be read and `duration` is a guess; such chunks are left out of
        /// pace checks. Missing (older builds) means measured.
        var estimated: Bool? = nil
        var isCurrentlyAligned: Bool { aligned && alignVersion == WordAligner.version }
    }
    /// `at`: when the position was set (ticket 17), seconds since 1970 with the fraction (ISO-8601 dates here are whole
    /// seconds, and older builds can't read fractional ones), so the newer of two devices' positions wins a merge.
    /// Builds before ticket 17 don't write it; `updatedAt` stands in.
    struct Position: Codable, Equatable { var chunk: Int; var word: Int; var at: Double? }

    var version = 1
    var model: String
    var voice: String
    /// Keyed by chunk key, so reordered or unchanged chunks survive edits.
    var chunks: [String: Chunk] = [:]
    var position: Position?
    /// For local Fish Audio narrations, `false` while chunks are still missing on disk;
    /// `true` (or `nil` in manifests written before per-chunk batching) when complete.
    var complete: Bool? = nil
    var updatedAt = Date()

    var positionTime: Date { position?.at.map(Date.init(timeIntervalSince1970:)) ?? updatedAt }

    /// What to write when `disk` is what another device (or an earlier session) left in the file: with the same model
    /// and voice, chunks the other side made for this script are kept (a word-aligned copy beats an estimate), and the
    /// newer position wins. If `disk` holds a pre-generated local Fish Audio narration and `local` is a cloud session,
    /// `disk` is preserved (adopting a newer position if any) so automatic cloud saves never overwrite local Fish audio.
    /// Otherwise with a different model or voice, `local` replaces it, as before ticket 17.
    static func merged(local: NarrationManifest, disk: NarrationManifest?, keys: Set<String>) -> NarrationManifest {
        guard let disk else { return local }
        if LocalFishNarration.isLocalModel(disk.model) && !LocalFishNarration.isLocalModel(local.model) {
            var preserved = disk
            if local.position != nil, disk.position == nil || local.positionTime > disk.positionTime {
                preserved.position = local.position
                if preserved.position?.at == nil { preserved.position?.at = local.updatedAt.timeIntervalSince1970 }
            }
            return preserved
        }
        guard disk.model == local.model, disk.voice == local.voice else { return local }
        var out = local
        for (key, d) in disk.chunks where keys.contains(key) {
            if let l = out.chunks[key] {
                if d.isCurrentlyAligned && !l.isCurrentlyAligned && d.file == l.file { out.chunks[key] = d }
            } else {
                out.chunks[key] = d
            }
        }
        if disk.position != nil, local.position == nil || disk.positionTime > local.positionTime {
            out.position = disk.position
            if out.position?.at == nil { out.position?.at = disk.updatedAt.timeIntervalSince1970 }
        }
        return out
    }
}

/// Narration of one article: builds the script, generates chunk audio on demand through OpenRouter, times each word
/// with on-device recognition, and keeps everything in the item's sidecar folder in the library.
///
/// The app plays the files `prepare(chunk:)` returns and asks `wordAt(chunk:time:)` what to highlight.
@Observable
@MainActor
public final class NarrationSession {
    public nonisolated static let manifestName = "manifest.json"

    public private(set) var script: NarrationScript
    public let folder: URL
    public let settings: NarrationSettings
    public private(set) var statuses: [ChunkStatus]
    /// True when `open()` adopted a complete pre-generated local Fish Audio narration from `manifest.json`.
    public private(set) var isUsingLocalNarration = false
    /// The model ID currently active in the manifest (the local Fish model when adopted, else `settings.model`).
    public var activeModel: String { manifest.model }
    /// Global word index of the saved listening position.
    public private(set) var position: Int = 0
    /// Bumped when a chunk's word times improve (alignment finished), so the highlight can refresh.
    public private(set) var timingRevision = 0

    private var manifest: NarrationManifest
    private let preferLocalNarration: Bool
    private var quoteFingerprint: String?
    private let rebuildScript: ([String: String]) -> NarrationScript
    private var loadedImageNarrations: [String: String]
    private let client: SpeechClient
    private let transcriber: Transcriber?
    private let durationOf: (URL) -> TimeInterval?
    @ObservationIgnored private var inflight: [Int: Task<PreparedChunk, Error>] = [:]
    @ObservationIgnored private var aligning: [Int: Task<Void, Never>] = [:]
    @ObservationIgnored private var alignTried: Set<String> = []
    @ObservationIgnored private var lastAlignment: Task<Void, Never>?

    /// `<item file name without .md>.narration`, next to the item.
    public nonisolated static func folder(forItemFile url: URL) -> URL {
        url.deletingPathExtension().appendingPathExtension("narration")
    }

    /// `<chapter file name without .md>.narration`, inside the book's asset folder.
    public nonisolated static func folder(forBookChapter chapter: BookChapter, itemFile url: URL) -> URL? {
        BookFiles.chapterURL(chapter, itemURL: url).map { folder(forItemFile: $0) }
    }

    /// Returns true if `folder` already holds a complete local Fish Audio manifest (or an iCloud placeholder for one)
    /// with every audio file (or placeholder) present on disk.
    public nonisolated static func hasLocalNarration(in folder: URL, fileManager fm: FileManager = .default) -> Bool {
        let manifestURL = folder.appendingPathComponent(manifestName)
        if let data = try? Data(contentsOf: manifestURL),
           let m = try? JSONDecoder.narration.decode(NarrationManifest.self, from: data),
           LocalFishNarration.isLocalModel(m.model),
           m.complete != false,
           !m.chunks.isEmpty {
            return m.chunks.values.allSatisfy { rec in
                let fileURL = folder.appendingPathComponent(rec.file)
                return fm.fileExists(atPath: fileURL.path)
                    || fm.fileExists(atPath: ICloudPlaceholder.placeholderURL(forReal: fileURL).path)
            }
        }
        return fm.fileExists(atPath: ICloudPlaceholder.placeholderURL(forReal: manifestURL).path)
    }

    /// Removes the entire narration folder (audio, manifest, and golden-set artefacts) cleanly.
    public nonisolated static func clearNarration(in folder: URL, fileManager fm: FileManager = .default) throws {
        guard fm.fileExists(atPath: folder.path) else { return }
        try CoordinatedFile.delete(folder, fileManager: fm)
    }

    public convenience init(item: Item, body: String, folder: URL, settings: NarrationSettings, pronunciations: [String: String],
                            keys: APIKeyStore, transport: HTTPTransport = URLSessionTransport(), transcriber: Transcriber?,
                            durationOf: @escaping (URL) -> TimeInterval? = NarrationSession.audioDuration,
                            retryDelays: [TimeInterval] = [1, 2, 4],
                            preferLocalNarration: Bool = true) {
        let initialImages = ImageNarrationSidecar.load(from: folder)?.spokenNarrations ?? [:]
        let builder: ([String: String]) -> NarrationScript = { images in
            NarrationScript.build(item: item, body: body, pronunciations: pronunciations,
                                  model: settings.model, voice: settings.voice, imageNarrations: images)
        }
        self.init(script: builder(initialImages), rebuildScript: builder, loadedImageNarrations: initialImages,
                  folder: folder, settings: settings, keys: keys, transport: transport,
                  transcriber: transcriber, durationOf: durationOf, retryDelays: retryDelays,
                  preferLocalNarration: preferLocalNarration)
        if item.type == .article {
            quoteFingerprint = try? QuotePassage.fingerprint(QuotePassage.article(body, title: item.title))
        }
    }

    public convenience init(chapterTitle: String, chapterBody: String, folder: URL, settings: NarrationSettings,
                            pronunciations: [String: String], keys: APIKeyStore,
                            transport: HTTPTransport = URLSessionTransport(), transcriber: Transcriber?,
                            durationOf: @escaping (URL) -> TimeInterval? = NarrationSession.audioDuration,
                            retryDelays: [TimeInterval] = [1, 2, 4],
                            preferLocalNarration: Bool = true) {
        let initialImages = ImageNarrationSidecar.load(from: folder)?.spokenNarrations ?? [:]
        let builder: ([String: String]) -> NarrationScript = { images in
            NarrationScript.buildChapter(title: chapterTitle, body: chapterBody, pronunciations: pronunciations,
                                         model: settings.model, voice: settings.voice, imageNarrations: images)
        }
        self.init(script: builder(initialImages), rebuildScript: builder, loadedImageNarrations: initialImages,
                  folder: folder, settings: settings, keys: keys, transport: transport,
                  transcriber: transcriber, durationOf: durationOf, retryDelays: retryDelays,
                  preferLocalNarration: preferLocalNarration)
    }

    private init(script: NarrationScript, rebuildScript: @escaping ([String: String]) -> NarrationScript,
                 loadedImageNarrations: [String: String], folder: URL, settings: NarrationSettings, keys: APIKeyStore,
                 transport: HTTPTransport, transcriber: Transcriber?,
                 durationOf: @escaping (URL) -> TimeInterval?, retryDelays: [TimeInterval],
                 preferLocalNarration: Bool) {
        self.script = script
        self.rebuildScript = rebuildScript
        self.loadedImageNarrations = loadedImageNarrations
        self.folder = folder
        self.settings = settings
        self.statuses = Array(repeating: .missing, count: script.chunks.count)
        self.manifest = NarrationManifest(model: settings.model, voice: settings.voice)
        self.preferLocalNarration = preferLocalNarration
        self.client = SpeechClient(keys: keys, transport: transport, retryDelays: retryDelays)
        self.transcriber = transcriber
        self.durationOf = durationOf
    }

    private var manifestURL: URL { folder.appendingPathComponent(Self.manifestName) }
    private func fileURL(_ name: String) -> URL { folder.appendingPathComponent(name) }
    private static func fileName(forKey key: String, extension ext: String = "mp3") -> String { "\(key.prefix(20)).\(ext)" }

    // MARK: Opening

    /// Reads the saved narration, marks which chunks can be reused, and removes audio the article no longer uses.
    public func open() async {
        let fm = FileManager.default
        var trusted = true   // only delete orphans when the saved manifest was actually read
        var diskHasLocalManifest = false
        let imageSidecarURL = ImageNarrationSidecar.fileURL(in: folder)
        try? await ICloudPlaceholder.ensureLocal(imageSidecarURL, timeout: 15)
        let folderCopy = folder
        if let refreshedImages = await Task.detached(operation: {
            ImageNarrationSidecar.load(from: folderCopy)?.spokenNarrations
        }).value, refreshedImages != loadedImageNarrations {
            loadedImageNarrations = refreshedImages
            script = rebuildScript(refreshedImages)
            statuses = Array(repeating: .missing, count: script.chunks.count)
        }
        do { try await ICloudPlaceholder.ensureLocal(manifestURL, timeout: 15) } catch { trusted = false }
        let url = manifestURL
        if let data = await Task.detached(operation: { try? CoordinatedFile.read(url) }).value {
            if let m = try? JSONDecoder.narration.decode(NarrationManifest.self, from: data) {
                if LocalFishNarration.isLocalModel(m.model) {
                    diskHasLocalManifest = true
                }
                if preferLocalNarration, LocalFishNarration.isLocalModel(m.model) {
                    let original = script.forLocalFish(model: m.model, voice: m.voice)
                    var candidates = [original]
                    if let quoteFingerprint {
                        try? await ICloudPlaceholder.ensureLocal(QuoteSpeakers.url(folder), timeout: 15)
                        if let saved = QuoteSpeakers.load(folder, fingerprint: quoteFingerprint) {
                            candidates.insert(saved.applying(to: original, model: m.model), at: 0)
                        }
                    }
                    let legacyScript = script.forLegacySingleChunkLocalFish(model: m.model, voice: m.voice)
                    func isComplete(_ candidate: NarrationScript) -> Bool {
                        !candidate.chunks.isEmpty && candidate.chunks.allSatisfy { c in
                            guard let rec = m.chunks[c.key] else { return false }
                            return rec.starts.count == c.words.count && exists(rec.file)
                        }
                    }
                    if let matched = (candidates + [legacyScript]).first(where: isComplete) {
                        script = matched
                        statuses = Array(repeating: .missing, count: matched.chunks.count)
                        manifest = m
                        isUsingLocalNarration = true
                    } else {
                        manifest = NarrationManifest(model: settings.model, voice: settings.voice, position: m.position)
                        isUsingLocalNarration = false
                    }
                } else {
                    manifest = m
                    manifest.model = settings.model; manifest.voice = settings.voice
                    isUsingLocalNarration = false
                }
            } else { trusted = false }
        }
        for (i, c) in script.chunks.enumerated() {
            if let rec = manifest.chunks[c.key], rec.starts.count == c.words.count, exists(rec.file) { statuses[i] = .ready }
        }
        if let p = manifest.position, p.word < script.words.count { position = p.word }

        guard trusted else { return }
        let keys = Set(script.chunks.map(\.key))
        let before = manifest.chunks.count
        manifest.chunks = manifest.chunks.filter { keys.contains($0.key) }
        let sessionKeep = Set(manifest.chunks.values.map(\.file))
        let folderPath = folder.path
        let folderURL = folder
        // Coordinate orphan cleanup with manifest.json so chunks published concurrently by LocalNarrationQueue
        // are never deleted.
        await Task.detached {
            guard fm.fileExists(atPath: folderPath) else { return }
            try? CoordinatedFile.updateData(url) { current in
                var keep = sessionKeep
                if let current,
                   let latestDisk = try? JSONDecoder.narration.decode(NarrationManifest.self, from: current),
                   LocalFishNarration.isLocalModel(latestDisk.model) {
                    keep.formUnion(latestDisk.chunks.values.map(\.file))
                }
                if let names = try? fm.contentsOfDirectory(atPath: folderPath) {
                    for name in names {
                        if name.hasPrefix(".staging-") { continue }
                        let itemURL = folderURL.appendingPathComponent(name)
                        let real = ICloudPlaceholder.realURL(forPlaceholder: itemURL)?.lastPathComponent ?? name
                        guard !LocalNarrationArtefacts.protectedNames.contains(real) else { continue }
                        guard (real.hasSuffix(".mp3") || real.hasSuffix(".m4a") || real.hasSuffix(".wav")), !keep.contains(real) else { continue }
                        try? fm.removeItem(at: itemURL)
                    }
                }
                return nil
            }
        }.value
        if manifest.chunks.count != before && (!diskHasLocalManifest || isUsingLocalNarration) { save() }
    }

    /// The file, or its iCloud placeholder, is present.
    private func exists(_ name: String) -> Bool {
        let fm = FileManager.default
        let url = fileURL(name)
        return fm.fileExists(atPath: url.path) || fm.fileExists(atPath: ICloudPlaceholder.placeholderURL(forReal: url).path)
    }

    // MARK: Preparing audio

    /// Ensures chunk `index` has audio and word times: reuses the saved copy, or generates and saves it.
    /// Concurrent calls for the same chunk share one request.
    public func prepare(chunk index: Int) async throws -> PreparedChunk {
        precondition(script.chunks.indices.contains(index), "no chunk \(index)")
        if let t = inflight[index] { return try await t.value }
        let task = Task { try await self.load(index) }
        inflight[index] = task
        defer { inflight[index] = nil }
        return try await task.value
    }

    private func load(_ index: Int) async throws -> PreparedChunk {
        let chunk = script.chunks[index]
        if manifest.chunks[chunk.key] == nil, let disk = await readDisk(), disk.model == manifest.model,
           disk.voice == manifest.voice, let rec = disk.chunks[chunk.key] {
            manifest.chunks[chunk.key] = rec   // another device made it while this session was open
        }
        if var rec = manifest.chunks[chunk.key], rec.starts.count == chunk.words.count, exists(rec.file) {
            let url = fileURL(rec.file)
            do {
                try await ICloudPlaceholder.ensureLocal(url)
                if rec.aligned && !rec.isCurrentlyAligned {
                    // An older aligner's times may be badly off: play on the estimate until they are redone.
                    rec.starts = WordAligner.proportional(Array(script.words[chunk.words]), duration: rec.duration)
                    rec.aligned = false
                    manifest.chunks[chunk.key] = rec
                }
                statuses[index] = .ready
                alignIfNeeded(index)
                return PreparedChunk(index: index, file: url, duration: rec.duration, starts: rec.starts)
            } catch {
                if isUsingLocalNarration {
                    // Never fall through to cloud TTS or erase the Fish manifest record when iCloud download fails.
                    let localError = NarrationError.localAudioUnavailable(error.localizedDescription)
                    statuses[index] = .failed(localError.errorDescription ?? localError.localizedDescription)
                    throw localError
                }
                manifest.chunks[chunk.key] = nil   // could not download: generate again
            }
        }
        if isUsingLocalNarration {
            let localError = NarrationError.localAudioUnavailable("audio file has not synced to this device yet")
            statuses[index] = .failed(localError.errorDescription ?? localError.localizedDescription)
            throw localError
        }
        statuses[index] = .generating
        do {
            let words = Array(script.words[chunk.words])
            let (name, duration, estimated) = try await generate(index, words: words)
            let url = fileURL(name)
            let rec = NarrationManifest.Chunk(file: name, duration: duration,
                                              starts: WordAligner.proportional(words, duration: duration), aligned: false,
                                              estimated: estimated ? true : nil)
            manifest.chunks[chunk.key] = rec
            save()
            statuses[index] = .ready
            alignIfNeeded(index)
            return PreparedChunk(index: index, file: url, duration: duration, starts: rec.starts)
        } catch {
            statuses[index] = .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            throw error
        }
    }

    // MARK: Pacing

    /// A chunk is pace-checked only with this many spoken words: shorter ones have too much silence around the words.
    static let pacingMinWords = 15
    /// A chunk more than this far from the median pace of the chunks made so far is generated again.
    static let pacingTolerance = 0.15
    static let pacingRetries = 2

    /// Generates chunk `index`'s audio and saves it, returning the file name, its length, and whether that length is
    /// an estimate. Once two other chunks have a measured length, a chunk of at least `pacingMinWords` words whose words
    /// a minute is more than `pacingTolerance` off their median is generated again up to `pacingRetries` times, and the
    /// attempt nearest the median is kept. Attempts are measured in a scratch folder, so only the kept one reaches the
    /// synced narration folder.
    private func generate(_ index: Int, words: [ScriptWord]) async throws -> (name: String, duration: TimeInterval, estimated: Bool) {
        let chunk = script.chunks[index]
        let spoken = Self.spokenCount(words)
        let fm = FileManager.default
        let scratch = fm.temporaryDirectory.appendingPathComponent("deepwell-narration-\(UUID().uuidString)")
        try fm.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: scratch) }

        var median: Double?
        var tookMedian = false
        var best: (audio: SpeechAudio, duration: TimeInterval, estimated: Bool, drift: Double)?
        for attempt in 0...Self.pacingRetries {
            let audio: SpeechAudio
            do { audio = try await client.speak(chunk.text, model: settings.model, voice: settings.voice) }
            catch { if best == nil { throw error } else { break } }   // a failed retry keeps the best attempt so far
            let url = scratch.appendingPathComponent("\(attempt).\(audio.fileExtension)")
            try audio.data.write(to: url)
            let measured = durationOf(url)
            if !tookMedian {
                // Taken when the first reply arrives, so chunks that finished while it was being made count.
                median = spoken >= Self.pacingMinWords ? medianWordsPerMinute(excluding: index) : nil
                tookMedian = true
            }
            guard let measured else {
                if best == nil { best = (audio, Self.estimatedDuration(words), true, 0); break }
                continue   // an unmeasurable retry never replaces a measured attempt
            }
            guard let median else { best = (audio, measured, false, 0); break }
            let drift = abs(Double(spoken) / measured * 60 - median) / median
            if best == nil || drift < best!.drift { best = (audio, measured, false, drift) }
            if drift <= Self.pacingTolerance { break }
        }
        let keep = best!
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = Self.fileName(forKey: chunk.key, extension: keep.audio.fileExtension)
        try keep.audio.data.write(to: fileURL(name), options: .atomic)
        return (name, keep.duration, keep.estimated)
    }

    /// The median words a minute of this session's other ready chunks with a measured length, or `nil` while fewer than
    /// two have one.
    private func medianWordsPerMinute(excluding index: Int) -> Double? {
        let rates: [Double] = script.chunks.indices.compactMap { i in
            guard i != index, statuses[i] == .ready, let rec = manifest.chunks[script.chunks[i].key],
                  rec.estimated != true, rec.duration > 0 else { return nil }
            return Double(Self.spokenCount(script.words[script.chunks[i].words])) / rec.duration * 60
        }.sorted()
        guard rates.count >= 2 else { return nil }
        let mid = rates.count / 2
        return rates.count.isMultiple(of: 2) ? (rates[mid - 1] + rates[mid]) / 2 : rates[mid]
    }

    static func spokenCount(_ words: some Collection<ScriptWord>) -> Int { words.filter { !$0.spoken.isEmpty }.count }

    /// Times a chunk's words from its audio, once per session; until then (or if it fails) the estimate stands.
    private func alignIfNeeded(_ index: Int) {
        let chunk = script.chunks[index]
        guard let transcriber, let rec = manifest.chunks[chunk.key], !rec.isCurrentlyAligned,
              !alignTried.contains(chunk.key), aligning[index] == nil else { return }
        alignTried.insert(chunk.key)
        let url = fileURL(rec.file)
        let words = Array(script.words[chunk.words])
        let duration = rec.duration
        let previous = lastAlignment   // one recognition at a time, in the order chunks were prepared
        let task = Task {
            await previous?.value
            defer { aligning[index] = nil }
            guard let heard = try? await transcriber.transcribe(audioFile: url, progress: { _ in }) else { return }
            let starts = await Task.detached(priority: .utility) {
                WordAligner.align(words, recognised: heard, duration: duration)
            }.value
            guard let starts, var current = manifest.chunks[chunk.key] else { return }
            current.starts = starts
            current.aligned = true
            current.alignVersion = WordAligner.version
            manifest.chunks[chunk.key] = current
            save()
            timingRevision += 1
        }
        aligning[index] = task
        lastAlignment = task
    }

    /// Waits for any word timing still in progress.
    public func waitForAlignment() async {
        while let t = aligning.values.first { await t.value }
    }

    // MARK: Time and words

    /// Word times of a chunk that has been prepared (or saved earlier), else `nil`.
    public func starts(chunk index: Int) -> [TimeInterval]? {
        guard script.chunks.indices.contains(index), let rec = manifest.chunks[script.chunks[index].key],
              rec.starts.count == script.chunks[index].words.count else { return nil }
        return rec.starts
    }

    /// The global index of the word being spoken `time` seconds into chunk `index`.
    public func wordAt(chunk index: Int, time: TimeInterval) -> Int? {
        guard let s = starts(chunk: index), !s.isEmpty else { return nil }
        var lo = 0, hi = s.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if s[mid] <= time { lo = mid } else { hi = mid - 1 }
        }
        var w = lo
        // Silent tokens (dropped URLs) share the next word's time; highlight a spoken word.
        let base = script.chunks[index].words.lowerBound
        while w > 0, script.words[base + w].spoken.isEmpty { w -= 1 }
        return base + w
    }

    /// Where to play from to start at `word`: its chunk (prepared now if needed) and the offset in that chunk.
    public func seek(toWord word: Int) async throws -> (chunk: PreparedChunk, offset: TimeInterval) {
        let index = script.chunk(containing: word)
        let p = try await prepare(chunk: index)
        let local = word - script.chunks[index].words.lowerBound
        return (p, p.starts.indices.contains(local) ? p.starts[local] : 0)
    }

    /// Saves the listening position.
    public func setPosition(word: Int) {
        let w = min(max(0, word), max(0, script.words.count - 1))
        position = w
        manifest.position = .init(chunk: script.chunk(containing: w), word: w, at: Date().timeIntervalSince1970)
        save()
    }

    /// Re-reads `manifest.json`: if another device saved a newer position (stopped on the Mac, resuming on the phone),
    /// adopts it and returns true.
    @discardableResult
    public func refreshPosition() async -> Bool {
        guard let disk = await readDisk(), disk.model == manifest.model, disk.voice == manifest.voice,
              let p = disk.position, p.word < script.words.count,
              manifest.position == nil || disk.positionTime > manifest.positionTime else { return false }
        manifest.position = p
        if manifest.position?.at == nil { manifest.position?.at = disk.updatedAt.timeIntervalSince1970 }
        position = p.word
        return true
    }

    private func readDisk() async -> NarrationManifest? {
        let url = manifestURL
        guard let data = await Task.detached(operation: { try? CoordinatedFile.read(url) }).value else { return nil }
        return try? JSONDecoder.narration.decode(NarrationManifest.self, from: data)
    }

    // MARK: Timeline

    /// Seconds into the article at which each word starts: saved word times where a chunk has them, else an estimate
    /// spread over the chunk's (known or estimated) length. For the lock screen's elapsed/duration and ±15 s skips.
    public func wordTimes() -> [TimeInterval] {
        var out: [TimeInterval] = []
        out.reserveCapacity(script.words.count)
        var base: TimeInterval = 0
        for (i, c) in script.chunks.enumerated() {
            let words = Array(script.words[c.words])
            let d = chunkDuration(i)
            let s = starts(chunk: i) ?? WordAligner.proportional(words, duration: d)
            out.append(contentsOf: s.map { base + $0 })
            base += d
        }
        return out
    }

    /// The article's length in seconds (saved chunk lengths, estimates for the rest).
    public var totalDuration: TimeInterval { script.chunks.indices.reduce(0) { $0 + chunkDuration($1) } }

    /// Seconds into the article at `offset` seconds into chunk `index`.
    public func elapsed(chunk index: Int, offset: TimeInterval) -> TimeInterval {
        script.chunks.indices.prefix(while: { $0 < index }).reduce(0) { $0 + chunkDuration($1) } + offset
    }

    private func chunkDuration(_ i: Int) -> TimeInterval {
        if let rec = manifest.chunks[script.chunks[i].key] { return rec.duration }
        return Self.estimatedDuration(Array(script.words[script.chunks[i].words]))
    }

    /// 0...1 through the article's words.
    public func progress(atWord word: Int) -> Double {
        script.words.count <= 1 ? 1 : Double(word + 1) / Double(script.words.count)
    }

    // MARK: Saving

    /// Coordinated read-merge-write (ticket 17): the phone and the Mac share this file through iCloud, so what the other
    /// device added (chunks, a newer position) is kept rather than overwritten.
    private func save() {
        manifest.updatedAt = Date()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let keys = Set(script.chunks.map(\.key))
        var written = manifest
        try? CoordinatedFile.updateData(manifestURL) { data in
            let disk = data.flatMap { try? JSONDecoder.narration.decode(NarrationManifest.self, from: $0) }
            written = NarrationManifest.merged(local: manifest, disk: disk, keys: keys)
            return try JSONEncoder.narration.encode(written)
        }
        if written.model == manifest.model && written.voice == manifest.voice {
            manifest.chunks = written.chunks
        }
        manifest.position = written.position
    }

    /// About 2.6 words a second when the file's length cannot be read.
    static func estimatedDuration(_ words: [ScriptWord]) -> TimeInterval {
        max(1, Double(spokenCount(words)) / 2.6)
    }

    public nonisolated static func audioDuration(_ url: URL) -> TimeInterval? {
        guard let f = try? AVAudioFile(forReading: url), f.processingFormat.sampleRate > 0 else { return nil }
        let d = Double(f.length) / f.processingFormat.sampleRate
        return d > 0 ? d : nil
    }
}

extension JSONEncoder {
    static var narration: JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }
}

extension JSONDecoder {
    static var narration: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }
}

extension NarrationSettings {
    /// True when the voice isn't one of `voicesByModel`'s voices for this model (typed in by hand).
    public var isCustomVoice: Bool {
        !Self.voicesByModel.contains { $0.model == model && $0.voices.contains(voice) }
    }

    /// "<voice> · <model name>" for a settings row. Listed voices drop their ":<model>" suffix
    /// ("en-US-Harper:MAI-Voice-2" reads "en-US-Harper"); a custom voice shows its whole ID.
    public var summary: String {
        let modelName = Self.voicesByModel.first { $0.model == model }?.name ?? model
        let voiceName = isCustomVoice ? voice : (voice.components(separatedBy: ":").first ?? voice)
        return "\(voiceName) · \(modelName)"
    }
}
