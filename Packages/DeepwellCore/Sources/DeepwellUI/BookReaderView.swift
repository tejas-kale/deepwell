import SwiftUI
import Observation
import DeepwellIndex
import DeepwellLibrary
import DeepwellModel
import DeepwellNarration

/// Manages chapter-scoped narration lifecycle so switching chapters or leaving the reader cancels any pending
/// `NarrationSession.open()` before playback can start.
@Observable
@MainActor
final class BookChapterNarrationController {
    private(set) var player: NarrationPlayer?
    private(set) var overlayWords: [Int: [(range: Range<Int>, index: Int)]] = [:]
    var following = true
    @ObservationIgnored private var startTask: Task<Void, Never>?

    var activePlayer: NarrationPlayer? {
        player?.isActive == true ? player : nil
    }

    func startOrToggle(makeSession: () -> NarrationSession, title: String) {
        if let player {
            player.toggle()
            return
        }
        let session = makeSession()
        let newPlayer = NarrationPlayer(session: session, title: title)
        overlayWords = NarrationOverlay.words(of: session.script)
        player = newPlayer
        following = true
        startTask?.cancel()
        startTask = Task { [weak self, weak newPlayer] in
            await session.open()
            guard !Task.isCancelled, let self, let newPlayer, self.player === newPlayer else { return }
            newPlayer.start()
        }
    }

    func stop() {
        startTask?.cancel()
        startTask = nil
        player?.stop()
        player = nil
        overlayWords = [:]
        following = true
    }
}

public struct BookReaderView: View {
    let url: URL
    /// The "Reading speed" setting, for the time left in the header.
    let wordsPerMinute: Int
    let annotationsModel: ArticleAnnotationsModel?
    let onEditAnnotation: ((Annotation) -> Void)?
    let onAnnotationsChanged: (() -> Void)?
    let makeNarrationSession: ((String, String, URL) -> NarrationSession)?
    let hasSpeechKey: Bool
    let listenTrigger: Int
#if os(macOS)
    let localNarrationQueue: LocalNarrationQueue?
    /// `(chapterTitle, displayTitle, chapterBody, folder)`
    let onGenerateLocalAudio: ((String, String, String, URL) -> Void)?
#endif

    @Environment(\.scenePhase) private var scenePhase
    @State private var session: BookReadingSession
    @State private var start: BookPosition
    @State private var resetCount = 0
    @State private var loadedChapterIndex: Int?
    @State private var loadedChapterBody: String?
    @State private var narrationController = BookChapterNarrationController()
    @State private var coverFailed = false

    public init(item: Item, url: URL, wordsPerMinute: Int,
                annotationsModel: ArticleAnnotationsModel? = nil,
                onEditAnnotation: ((Annotation) -> Void)? = nil,
                onAnnotationsChanged: (() -> Void)? = nil,
                makeNarrationSession: ((String, String, URL) -> NarrationSession)? = nil,
                hasSpeechKey: Bool = true,
                listenTrigger: Int = 0,
                localNarrationQueue: LocalNarrationQueue? = nil,
                onGenerateLocalAudio: ((String, String, String, URL) -> Void)? = nil,
                onChanged: @escaping () -> Void) {
        self.url = url
        self.wordsPerMinute = wordsPerMinute
        self.annotationsModel = annotationsModel
        self.onEditAnnotation = onEditAnnotation
        self.onAnnotationsChanged = onAnnotationsChanged
        self.makeNarrationSession = makeNarrationSession
        self.hasSpeechKey = hasSpeechKey
        self.listenTrigger = listenTrigger
#if os(macOS)
        self.localNarrationQueue = localNarrationQueue
        self.onGenerateLocalAudio = onGenerateLocalAudio
#endif
        _session = State(initialValue: BookReadingSession(item: item, url: url, onChanged: onChanged))
        if let targetChapter = annotationsModel?.scrollTarget?.chapter,
           item.bookChapters.indices.contains(targetChapter) {
            _start = State(initialValue: BookPosition(chapter: targetChapter))
        } else {
            let saved = item.bookPosition ?? BookPosition(chapter: 0)
            _start = State(initialValue: item.bookChapters.indices.contains(saved.chapter) ? saved : BookPosition(chapter: 0))
        }
    }

    public var body: some View {
        let chapters = session.item.bookChapters
        let activeNarration = narrationController.activePlayer
        let nextIndex = start.chapter + 1
        let nextChapter = chapters.indices.contains(nextIndex) ? chapters[nextIndex] : nil
        Group {
            if chapters.indices.contains(start.chapter) {
                VStack(spacing: 0) {
                    Picker("Chapter", selection: Binding(get: { start.chapter }, set: { selectChapter($0) })) {
                        ForEach(chapters.indices, id: \.self) { i in
                            Text(chapters[i].title).tag(i)
                        }
                    }
                    .pickerStyle(.menu)
                    .padding()
                    if let message = session.errorMessage {
                        Text(message).font(.caption).foregroundStyle(Ayu.red).padding(.bottom, 8)
                    }
                    Divider()
                    chapterView(chapters, index: start.chapter, activeNarration: activeNarration)
                        .id(ChapterViewID(chapter: start.chapter, reset: resetCount))
                }
                .overlay(alignment: .bottom) {
                    if let activeNarration {
                        ListenOverlay(
                            player: activeNarration,
                            following: $narrationController.following,
                            nextChapterTitle: nextChapter?.title,
                            onNextChapter: nextChapter == nil ? nil : { selectChapter(nextIndex) }
                        )
                    }
                }
            } else {
                ContentUnavailableView("No chapters", systemImage: "book.closed")
            }
        }
        .toolbar {
            if makeNarrationSession != nil, chapters.indices.contains(start.chapter),
               hasSpeechKey || currentChapterHasLocalNarration {
#if os(iOS)
                ToolbarItem(placement: .primaryAction) { listenButton }
#else
                ToolbarItem { listenButton }
#endif
            }
#if os(macOS)
            if onGenerateLocalAudio != nil, chapters.indices.contains(start.chapter) {
                ToolbarItem { generateLocalAudioButton }
            }
#endif
#if os(iOS)
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    statusPicker
                } label: {
                    Label(session.item.status.rawValue.capitalized, systemImage: statusSymbol)
                }
            }
#else
            ToolbarItem { statusPicker.pickerStyle(.segmented) }
#endif
        }
        .task { session.open() }
        .onChange(of: annotationsModel?.scrollTarget) { _, target in
            guard let target, let chapter = target.chapter,
                  chapters.indices.contains(chapter), chapter != start.chapter else { return }
            selectChapter(chapter, preserveScrollTarget: true)
        }
        .onChange(of: listenTrigger) { _, newValue in
            guard newValue > 0 else { return }
            listen()
        }
        .onDisappear {
            narrationController.stop()
            session.flush()
        }
#if os(iOS)
        .onChange(of: scenePhase) { if scenePhase != .active { session.flush() } }
#endif
    }

    private var currentChapterHasLocalNarration: Bool {
        let chapters = session.item.bookChapters
        guard chapters.indices.contains(start.chapter),
              let folder = NarrationSession.folder(forBookChapter: chapters[start.chapter], itemFile: url) else {
            return false
        }
        return NarrationSession.hasLocalNarration(in: folder)
    }

    private var listenButton: some View {
        Button { listen() } label: {
            Label(narrationController.player?.state == .playing ? "Pause" : "Listen",
                  systemImage: narrationController.player?.state == .playing ? "pause.fill" : "headphones")
        }
        .disabled(loadedChapterIndex != start.chapter || loadedChapterBody == nil)
        .help("Listen to this chapter (⇧⌘L)")
    }

#if os(macOS)
    private var currentChapterNarrationFolder: URL? {
        let chapters = session.item.bookChapters
        guard chapters.indices.contains(start.chapter) else { return nil }
        return NarrationSession.folder(forBookChapter: chapters[start.chapter], itemFile: url)
    }

    @ViewBuilder
    private var generateLocalAudioButton: some View {
        let isChapterReady = loadedChapterIndex == start.chapter && loadedChapterBody != nil
        if let localNarrationQueue {
            QueueAudioToolbarButton(
                queue: localNarrationQueue,
                folder: currentChapterNarrationFolder,
                subject: "chapter",
                disabled: !isChapterReady
            ) {
                triggerGenerateLocalAudio()
            }
        } else {
            Button { triggerGenerateLocalAudio() } label: {
                Label("Queue Audio", systemImage: "waveform.badge.plus")
            }
            .disabled(!isChapterReady)
            .help("Queue local Fish Audio narration for this chapter")
        }
    }

    private func triggerGenerateLocalAudio() {
        let chapters = session.item.bookChapters
        guard let onGenerateLocalAudio,
              chapters.indices.contains(start.chapter),
              loadedChapterIndex == start.chapter,
              let chapterBody = loadedChapterBody,
              let folder = NarrationSession.folder(forBookChapter: chapters[start.chapter], itemFile: url) else { return }
        let chapter = chapters[start.chapter]
        onGenerateLocalAudio(chapter.title, "\(session.item.title): \(chapter.title)", chapterBody, folder)
    }
#endif

    private var statusPicker: some View {
        Picker("Status", selection: Binding(get: { session.item.status }, set: markStatus)) {
            ForEach(ItemStatus.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
        }
    }

    private var statusSymbol: String {
        switch session.item.status {
        case .unread: "circle"
        case .reading: "circle.lefthalf.filled"
        case .done: "checkmark.circle.fill"
        }
    }

    private func chapterView(_ chapters: [BookChapter], index: Int, activeNarration: NarrationPlayer?) -> some View {
        let next = index + 1
        let chapterStart = start
        let chapterReset = resetCount
        let narrationOverlay = activeNarration.map {
            NarrationOverlay(script: $0.session.script, current: $0.currentWord, words: narrationController.overlayWords)
        }
        let chapterTarget: AnnotationScrollTarget? = {
            guard let target = annotationsModel?.scrollTarget else { return nil }
            guard target.chapter == nil || target.chapter == index else { return nil }
            return target
        }()
        let bottomInset: CGFloat = {
            guard activeNarration != nil else { return 0 }
#if os(iOS)
            return 90
#else
            return 56
#endif
        }()
        return BookChapterView(
            chapter: chapters[index],
            itemURL: url,
            start: chapterStart,
            narrationOverlay: narrationOverlay,
            following: activeNarration != nil && narrationController.following,
            annotations: annotationsModel?.overlay(forChapter: index),
            scrollTarget: chapterTarget,
            onConsumeScrollTarget: { id in annotationsModel?.consumeScrollTarget(id) },
            bottomInset: bottomInset,
            onLoaded: { body in
                guard start.chapter == index else { return }
                loadedChapterIndex = index
                loadedChapterBody = body
            },
            onUserScroll: { if activeNarration != nil { narrationController.following = false } },
            onHighlight: annotationsModel == nil ? nil : { anchor in
                var chAnchor = anchor
                chAnchor.chapter = index
                _ = annotationsModel?.addHighlight(anchor: chAnchor)
                onAnnotationsChanged?()
            },
            onAnnotate: annotationsModel == nil ? nil : { anchor in
                var chAnchor = anchor
                chAnchor.chapter = index
                if let created = annotationsModel?.addHighlight(anchor: chAnchor) {
                    onEditAnnotation?(created)
                    onAnnotationsChanged?()
                }
            },
            onSelectAnnotation: annotationsModel == nil ? nil : { id in
                if let ann = annotationsModel?.annotations.first(where: { $0.id == id }) {
                    onEditAnnotation?(ann)
                }
            },
            onWord: { w in
                narrationController.following = true
                narrationController.player?.play(fromWord: w)
            },
            onPosition: { position, end in
                guard start == chapterStart, resetCount == chapterReset else { return }
                session.track(position, reachedChapterEnd: end)
            }
        ) {
            bookHeader
            if index > 0 {
                Button { selectChapter(index - 1) } label: {
                    Label("Previous chapter", systemImage: "chevron.left")
                }
                .help(chapters[index - 1].title)
            }
            Text(chapters[index].title).font(.title2)
        } footer: {
            if chapters.indices.contains(next) {
                Button { selectChapter(next) } label: {
                    Label("Next chapter", systemImage: "chevron.right")
                }
                .help(chapters[next].title)
            } else {
                // Gives chapters that fit on one screen a way to finish without requiring a scroll.
                Button("Finish book") { markStatus(.done) }
                    .disabled(session.item.status == .done)
            }
        }
    }

    @ViewBuilder
    private var bookHeader: some View {
        if let coverURL = BookFiles.coverURL(forItem: session.item, at: url), !coverFailed {
            HStack(alignment: .top, spacing: 18) {
                BookCoverImage(url: coverURL, width: 84, height: 126, cornerRadius: 6) {
                    coverFailed = true
                }
                .shadow(color: .black.opacity(0.15), radius: 4, y: 2)
                ArticleHeader(item: session.item, wordsPerMinute: wordsPerMinute)
            }
        } else {
            ArticleHeader(item: session.item, wordsPerMinute: wordsPerMinute)
        }
    }

    private func listen() {
        let chapters = session.item.bookChapters
        guard let makeNarrationSession,
              chapters.indices.contains(start.chapter),
              loadedChapterIndex == start.chapter,
              let chapterBody = loadedChapterBody else { return }
        let chapter = chapters[start.chapter]
        guard let folder = NarrationSession.folder(forBookChapter: chapter, itemFile: url) else { return }
        narrationController.startOrToggle(
            makeSession: { makeNarrationSession(chapter.title, chapterBody, folder) },
            title: "\(session.item.title): \(chapter.title)"
        )
    }

    private func selectChapter(_ index: Int, preserveScrollTarget: Bool = false) {
        guard index != start.chapter else { return }
        narrationController.stop()
        if !preserveScrollTarget {
            annotationsModel?.scrollTarget = nil
        }
        loadedChapterIndex = nil
        loadedChapterBody = nil
        start = BookPosition(chapter: index)
        session.track(start)
    }

    private func markStatus(_ status: ItemStatus) {
        guard session.setStatus(status), status == .unread else { return }
        narrationController.stop()
        annotationsModel?.scrollTarget = nil
        loadedChapterIndex = nil
        loadedChapterBody = nil
        start = BookPosition(chapter: 0)
        resetCount += 1
    }

    private struct ChapterViewID: Hashable {
        let chapter: Int
        let reset: Int
    }
}

private struct BookChapterView<Header: View, Footer: View>: View {
    let chapter: BookChapter
    let itemURL: URL
    let start: BookPosition
    let narrationOverlay: NarrationOverlay?
    let following: Bool
    let annotations: AnnotationOverlay?
    let scrollTarget: AnnotationScrollTarget?
    let onConsumeScrollTarget: (UUID) -> Void
    let bottomInset: CGFloat
    let onLoaded: (String) -> Void
    let onUserScroll: () -> Void
    let onHighlight: ((AnnotationAnchor) -> Void)?
    let onAnnotate: ((AnnotationAnchor) -> Void)?
    let onSelectAnnotation: ((String) -> Void)?
    let onWord: (Int) -> Void
    let onPosition: (BookPosition, Bool) -> Void
    @ViewBuilder let header: () -> Header
    @ViewBuilder let footer: () -> Footer

    @State private var blocks: [ArticleBlock]?
    @State private var error: String?

    var body: some View {
        Group {
            if let blocks {
                BookChapterScroll(
                    start: start,
                    blocks: blocks,
                    wordCount: chapter.wordCount,
                    imageBase: BookFiles.assets(forItemAt: itemURL),
                    narrationOverlay: narrationOverlay,
                    following: following,
                    annotations: annotations,
                    scrollTarget: scrollTarget,
                    onConsumeScrollTarget: onConsumeScrollTarget,
                    bottomInset: bottomInset,
                    onUserScroll: onUserScroll,
                    onHighlight: onHighlight,
                    onAnnotate: onAnnotate,
                    onSelectAnnotation: onSelectAnnotation,
                    onWord: onWord,
                    onPosition: onPosition,
                    header: header,
                    footer: footer
                )
            } else if let error {
                Text(error).foregroundStyle(Ayu.red).padding()
            } else {
                ProgressView("Opening chapter…")
            }
        }
        .task {
            do {
                guard let file = BookFiles.chapterURL(chapter, itemURL: itemURL) else { throw CocoaError(.fileReadInvalidFileName) }
#if os(iOS)
                try await ICloudPlaceholder.ensureLocal(file, waitForArrival: true)
#else
                try await ICloudPlaceholder.ensureLocal(file)
#endif
                try Task.checkCancellation()
                let body = try CoordinatedFile.readString(file)
                blocks = ArticleBlocks.blocks(for: body, title: chapter.title)
                onLoaded(body)
            } catch is CancellationError {
                return
            } catch ICloudPlaceholder.DownloadError.timedOut {
                self.error = "\(chapter.title) is still downloading from iCloud. Open the chapter again to retry."
            } catch {
                self.error = "Could not open \(chapter.title). \(error.localizedDescription)"
            }
        }
    }
}
