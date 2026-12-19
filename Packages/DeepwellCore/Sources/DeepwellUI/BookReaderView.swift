import SwiftUI
import DeepwellIndex
import DeepwellLibrary
import DeepwellModel
import DeepwellNarration

public struct BookReaderView: View {
    let url: URL
    let annotationsModel: ArticleAnnotationsModel?
    let onEditAnnotation: ((Annotation) -> Void)?
    let onAnnotationsChanged: (() -> Void)?
    let makeNarrationSession: ((String, String, URL) -> NarrationSession)?
    let listenTrigger: Int

    @Environment(\.scenePhase) private var scenePhase
    @State private var session: BookReadingSession
    @State private var start: BookPosition
    @State private var resetCount = 0
    @State private var loadedChapterIndex: Int?
    @State private var loadedChapterBody: String?
    @State private var narration: NarrationPlayer?
    @State private var overlayWords: [Int: [(range: Range<Int>, index: Int)]] = [:]
    @State private var following = true
    @State private var coverFailed = false

    public init(item: Item, url: URL,
                annotationsModel: ArticleAnnotationsModel? = nil,
                onEditAnnotation: ((Annotation) -> Void)? = nil,
                onAnnotationsChanged: (() -> Void)? = nil,
                makeNarrationSession: ((String, String, URL) -> NarrationSession)? = nil,
                listenTrigger: Int = 0,
                onChanged: @escaping () -> Void) {
        self.url = url
        self.annotationsModel = annotationsModel
        self.onEditAnnotation = onEditAnnotation
        self.onAnnotationsChanged = onAnnotationsChanged
        self.makeNarrationSession = makeNarrationSession
        self.listenTrigger = listenTrigger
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
        let activeNarration = narration?.isActive == true ? narration : nil
        let nextIndex = start.chapter + 1
        let nextChapter = chapters.indices.contains(nextIndex) ? chapters[nextIndex] : nil
        Group {
            if chapters.indices.contains(start.chapter) {
                VStack(spacing: 0) {
                    Picker("Chapter", selection: Binding(get: { start.chapter }, set: selectChapter)) {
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
                            following: $following,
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
            if makeNarrationSession != nil, chapters.indices.contains(start.chapter) {
#if os(iOS)
                ToolbarItem(placement: .primaryAction) { listenButton }
#else
                ToolbarItem { listenButton }
#endif
            }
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
            selectChapter(chapter)
        }
        .onChange(of: listenTrigger) { _, newValue in
            guard newValue > 0 else { return }
            listen()
        }
        .onDisappear {
            stopNarration()
            session.flush()
        }
#if os(iOS)
        .onChange(of: scenePhase) { if scenePhase != .active { session.flush() } }
#endif
    }

    private var listenButton: some View {
        Button { listen() } label: {
            Label(narration?.state == .playing ? "Pause" : "Listen",
                  systemImage: narration?.state == .playing ? "pause.fill" : "headphones")
        }
        .disabled(loadedChapterIndex != start.chapter || loadedChapterBody == nil)
        .help("Listen to this chapter (⇧⌘L)")
    }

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
            NarrationOverlay(script: $0.session.script, current: $0.currentWord, words: overlayWords)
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
            following: activeNarration != nil && following,
            annotations: annotationsModel?.overlay(forChapter: index),
            scrollTarget: chapterTarget,
            bottomInset: bottomInset,
            onLoaded: { body in
                guard start.chapter == index else { return }
                loadedChapterIndex = index
                loadedChapterBody = body
            },
            onUserScroll: { if activeNarration != nil { following = false } },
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
                following = true
                narration?.play(fromWord: w)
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
                ArticleHeader(item: session.item)
            }
        } else {
            ArticleHeader(item: session.item)
        }
    }

    private func listen() {
        if let narration {
            narration.toggle()
            return
        }
        let chapters = session.item.bookChapters
        guard let makeNarrationSession,
              chapters.indices.contains(start.chapter),
              loadedChapterIndex == start.chapter,
              let chapterBody = loadedChapterBody else { return }
        let chapter = chapters[start.chapter]
        guard let folder = NarrationSession.folder(forBookChapter: chapter, itemFile: url) else { return }
        let narrationSession = makeNarrationSession(chapter.title, chapterBody, folder)
        let player = NarrationPlayer(session: narrationSession, title: "\(session.item.title): \(chapter.title)")
        overlayWords = NarrationOverlay.words(of: narrationSession.script)
        narration = player
        following = true
        Task {
            await narrationSession.open()
            player.start()
        }
    }

    private func stopNarration() {
        narration?.stop()
        narration = nil
        overlayWords = [:]
        following = true
    }

    private func selectChapter(_ index: Int) {
        guard index != start.chapter else { return }
        stopNarration()
        loadedChapterIndex = nil
        loadedChapterBody = nil
        start = BookPosition(chapter: index)
        session.track(start)
    }

    private func markStatus(_ status: ItemStatus) {
        guard session.setStatus(status), status == .unread else { return }
        stopNarration()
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
