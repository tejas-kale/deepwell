import SwiftUI
import DeepwellUI
import DeepwellModel
import DeepwellIndex
import DeepwellLibrary
import DeepwellMagazines
import DeepwellNarration
import DeepwellTagging
import DeepwellTranscription

extension Notification.Name {
    /// Reader > Listen / Pause.
    static let deepwellListen = Notification.Name("deepwell.listen")
}

/// Opens one item: downloads it first if iCloud evicted it, renders the Markdown body, and writes scroll
/// progress / status back to the file's frontmatter. Articles and magazine articles can be listened to.
struct ReaderView: View {
    let entry: IndexedItem
    let url: URL
    /// Library root: where the user's pronunciations.yml and annotations live.
    let libraryFolder: URL
    var index: LibraryIndex? = nil
    var initialAnnotationTarget: AnnotationScrollTarget? = nil
    var annotationsRevision: Int = 0
    var localNarration: LocalNarrationQueue? = nil
    var onGenerateLocalAudio: ((Item, String, URL) -> Void)? = nil
    var onGenerateLocalAudioForChapter: ((String, String, String, URL) -> Void)? = nil
    let onChanged: () -> Void

    enum Phase { case loading, ready(ItemDocument), failed(String) }
    @State private var phase = Phase.loading
    @State private var status: ItemStatus = .unread
    @State private var saveTask: Task<Void, Never>?
    @State private var lastProgress = 0.0
    @State private var showIssue = false

    @State private var blocks: [ArticleBlock] = []
    @State private var narration: NarrationPlayer?
    @State private var overlayWords: [Int: [(range: Range<Int>, index: Int)]] = [:]
    /// Auto-scroll follows the spoken word until the reader scrolls by hand.
    @State private var following = true
    @State private var annotationsModel: ArticleAnnotationsModel?
    @State private var showAnnotations = false
    @State private var editingAnnotation: Annotation?
    @State private var bookListenTrigger = 0
    private var openRouter: OpenRouterAccount { .shared }
    private var gemini: GeminiAccount { .shared }

    private var wordsPerMinute: Int { Preferences.shared.menu.wordsPerMinute }
    private var speechProvider: SpeechProvider { Preferences.shared.narration.provider }
    private var providerAvailability: ProviderAvailability {
        ProviderAvailability(hasAnthropic: MacKeys.anthropic.load() != nil,
                             hasOpenRouter: openRouter.hasKey,
                             hasGemini: gemini.hasKey)
    }
    private var hasSpeechKey: Bool {
        switch speechProvider {
        case .openRouter: providerAvailability.hasOpenRouter
        case .gemini: providerAvailability.hasGemini
        }
    }
    private var hasLocalNarration: Bool {
        NarrationSession.hasLocalNarration(in: NarrationSession.folder(forItemFile: url))
    }
    private var speechKeys: APIKeyStore {
        switch speechProvider {
        case .openRouter: openRouter.keys
        case .gemini: gemini.keys
        }
    }

    private func canListen(_ doc: ItemDocument) -> Bool {
        doc.item.type == .article || (doc.item.type == .magazineArticle && !showIssue)
    }

    private func canAnnotate(_ doc: ItemDocument) -> Bool {
        doc.item.type.supportsAnnotations && !showIssue
    }

    var body: some View {
        Group {
            switch phase {
            case .loading:
                VStack { ProgressView(); Text("Downloading from iCloud…").font(.caption).foregroundStyle(.secondary) }
            case .failed(let msg):
                Text(msg).foregroundStyle(Ayu.red).padding()
            case .ready(let doc) where doc.item.type == .book:
                BookReaderView(
                    item: doc.item,
                    url: url,
                    wordsPerMinute: wordsPerMinute,
                    annotationsModel: annotationsModel,
                    onEditAnnotation: { editingAnnotation = $0 },
                    onAnnotationsChanged: onChanged,
                    makeNarrationSession: { chapterTitle, chapterBody, folder in
                        NarrationSession(
                            chapterTitle: chapterTitle,
                            chapterBody: chapterBody,
                            folder: folder,
                            settings: Preferences.shared.narration,
                            pronunciations: PronunciationStore(libraryFolder: libraryFolder).merged(),
                            keys: speechKeys,
                            transcriber: AppleSpeechTranscriber(locale: Locale(identifier: "en-US"))
                        )
                    },
                    hasSpeechKey: hasSpeechKey,
                    listenTrigger: bookListenTrigger,
                    localNarrationQueue: localNarration,
                    onGenerateLocalAudio: onGenerateLocalAudioForChapter,
                    onChanged: onChanged
                )
            case .ready(let doc) where doc.item.type == .youtube:
                YouTubeTranscriptView(document: doc)
            case .ready(let doc) where doc.item.type == .podcast:
                PodcastPlayerView(document: doc)
            case .ready(let doc) where showIssue && doc.item.type == .magazineArticle && doc.item.issueID != nil:
                IssueReaderView(issueID: doc.item.issueID!, libraryFolder: url.deletingLastPathComponent(),
                                startUnit: IssuePosition.read(doc.item)?.start ?? 0)
            case .ready(let doc):
                article(doc)
            }
        }
        .toolbar {
            if case .ready(let doc) = phase, doc.item.type == .magazineArticle, doc.item.issueID != nil {
                ToolbarItem {
                    Picker("View", selection: $showIssue) {
                        Text("Article text").tag(false)
                        Text("In issue").tag(true)
                    }
                    .pickerStyle(.segmented)
                }
            }
            if case .ready(let doc) = phase, canAnnotate(doc) {
                ToolbarItem {
                    Button { showAnnotations = true } label: {
                        let count = annotationsModel?.annotations.count ?? 0
                        Label(count > 0 ? "Annotations (\(count))" : "Annotations", systemImage: "highlighter")
                    }
                    .help("View highlights and notes for this article")
                }
            }
            if case .ready(let doc) = phase, canListen(doc), hasSpeechKey || hasLocalNarration {
                ToolbarItem {
                    Button { listen() } label: {
                        Label(narration?.state == .playing ? "Pause" : "Listen",
                              systemImage: narration?.state == .playing ? "pause.fill" : "headphones")
                    }
                    .help("Listen to this article (⇧⌘L)")
                }
            }
            if case .ready(let doc) = phase, canListen(doc), let onGenerateLocalAudio {
                ToolbarItem {
                    if let localNarration {
                        QueueAudioToolbarButton(
                            queue: localNarration,
                            folder: NarrationSession.folder(forItemFile: url),
                            subject: "article"
                        ) {
                            onGenerateLocalAudio(doc.item, doc.body, url)
                        }
                    } else {
                        Button { onGenerateLocalAudio(doc.item, doc.body, url) } label: {
                            Label("Queue Audio", systemImage: "waveform.badge.plus")
                        }
                        .help("Queue local Fish Audio narration for this article")
                    }
                }
            }
            if entry.item.type != .book {
                ToolbarItem {
                    Picker("Status", selection: Binding(get: { status }, set: setStatus)) {
                        ForEach(ItemStatus.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
                    }
                    .pickerStyle(.segmented)
                }
            }
        }
        .task { await load() }
        .onChange(of: annotationsRevision) { annotationsModel?.reload() }
        .onChange(of: initialAnnotationTarget) { _, target in
            if let target {
                annotationsModel?.jumpTo(blockIndex: target.blockIndex, annotationID: target.annotationID, chapter: target.chapter)
            }
        }
        .onChange(of: showIssue) { if showIssue { narration?.stop() } }
        .sheet(isPresented: $showAnnotations) {
            if let annotationsModel {
                let chapters: [BookChapter] = {
                    if case .ready(let doc) = phase { return doc.item.bookChapters }
                    return []
                }()
                ArticleAnnotationsSheet(model: annotationsModel, chapters: chapters) { ann in
                    annotationsModel.jumpTo(ann)
                }
                .ayuTheme()
            }
        }
        .sheet(item: $editingAnnotation) { ann in
            AnnotationNoteEditor(
                title: ann.isArticleNote ? "Edit Article Note" : "Highlight Note",
                quote: ann.anchor?.quote,
                initialNote: ann.note ?? "",
                onSave: { text in
                    if annotationsModel?.updateNote(annotationID: ann.id, note: text) == nil {
                        return annotationsModel?.errorMessage ?? "Could not save note."
                    }
                    onChanged()
                    return nil
                },
                onDelete: {
                    annotationsModel?.delete(annotationID: ann.id)
                    onChanged()
                }
            )
            .ayuTheme()
        }
        .onReceive(NotificationCenter.default.publisher(for: .deepwellListen)) { _ in
            if case .ready(let doc) = phase {
                if doc.item.type == .book {
                    bookListenTrigger += 1
                } else if canListen(doc), hasSpeechKey || hasLocalNarration {
                    listen()
                }
            }
        }
        .onDisappear { narration?.stop(); saveTask?.cancel(); flush() }
    }

    @ViewBuilder
    private func article(_ doc: ItemDocument) -> some View {
        let n = narration?.isActive == true ? narration : nil
        let overlay = n.map { NarrationOverlay(script: $0.session.script, current: $0.currentWord, words: overlayWords) }
        ScrollProgressView(initialProgress: doc.item.progress,
                           following: n != nil && following,
                           scrollTarget: annotationsModel?.scrollTarget,
                           onUserScroll: { if n != nil { following = false } },
                           onProgress: { p in progressChanged(p) }) {
            VStack(alignment: .leading, spacing: 20) {
                ArticleHeader(item: doc.item, wordsPerMinute: wordsPerMinute)
                MarkdownBody(
                    blocks: blocks,
                    overlay: overlay,
                    imageBase: url.deletingLastPathComponent(),
                    annotations: doc.item.type.supportsAnnotations ? annotationsModel?.overlay : nil,
                    scrollTarget: doc.item.type.supportsAnnotations ? annotationsModel?.scrollTarget : nil,
                    onHighlight: doc.item.type.supportsAnnotations ? { anchor in
                        _ = annotationsModel?.addHighlight(anchor: anchor)
                        onChanged()
                    } : nil,
                    onAnnotate: doc.item.type.supportsAnnotations ? { anchor in
                        if let created = annotationsModel?.addHighlight(anchor: anchor) {
                            editingAnnotation = created
                            onChanged()
                        }
                    } : nil,
                    onSelectAnnotation: doc.item.type.supportsAnnotations ? { id in
                        if let ann = annotationsModel?.annotations.first(where: { $0.id == id }) {
                            editingAnnotation = ann
                        }
                    } : nil
                ) { w in following = true; narration?.play(fromWord: w) }
            }
            .padding(.horizontal, 32).padding(.vertical, 40)
            .padding(.bottom, n == nil ? 0 : 40)
            .frame(maxWidth: 700, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .overlay(alignment: .bottom) {
            if let n { ListenOverlay(player: n, following: $following) }
        }
    }

    private func listen() {
        if let narration { narration.toggle(); return }
        guard case .ready(let doc) = phase else { return }
        let session = NarrationSession(
            item: doc.item, body: doc.body, folder: NarrationSession.folder(forItemFile: url),
            settings: Preferences.shared.narration,
            pronunciations: PronunciationStore(libraryFolder: libraryFolder).merged(),
            keys: speechKeys, transcriber: AppleSpeechTranscriber(locale: Locale(identifier: "en-US")))
        let player = NarrationPlayer(session: session, title: doc.item.title)
        player.onProgress = { p in progressChanged(p) }
        player.onFinished = { setStatus(.done) }
        overlayWords = NarrationOverlay.words(of: session.script)
        narration = player
        following = true
        Task {
            await session.open()
            player.start()
        }
    }

    private func load() async {
        do {
            try await ICloudPlaceholder.ensureLocal(url)
            let text = try String(contentsOf: url, encoding: .utf8)
            let doc = try FrontmatterCodec.decode(text)
            status = doc.item.status
            lastProgress = doc.item.progress
            if doc.item.type != .book { blocks = ArticleBlocks.blocks(for: ArticleBlocks.readerBody(doc.body, item: doc.item), title: doc.item.title) }
            if doc.item.type.supportsAnnotations {
                let model = ArticleAnnotationsModel(itemID: doc.item.id, library: libraryFolder, index: index)
                if let initialAnnotationTarget {
                    model.jumpTo(blockIndex: initialAnnotationTarget.blockIndex,
                                 annotationID: initialAnnotationTarget.annotationID,
                                 chapter: initialAnnotationTarget.chapter)
                }
                annotationsModel = model
            }
            phase = .ready(doc)
        } catch {
            phase = .failed("Could not open this item: \(error.localizedDescription)")
        }
    }

    private func progressChanged(_ p: Double) {
        guard ReadingState.shouldSave(progress: p, lastSaved: lastProgress) else { return }
        lastProgress = max(lastProgress, p)
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(nanoseconds: ReadingState.saveDelayNanoseconds)
            if !Task.isCancelled { flush() }
        }
    }

    private func flush() {
        guard case .ready(let doc) = phase, doc.item.type != .book else { return }
        if let doc = try? ItemFileUpdater.setProgress(lastProgress, at: url) {
            status = doc.item.status
            onChanged()
        }
    }

    private func setStatus(_ s: ItemStatus) {
        status = s
        if s == .unread { lastProgress = 0 }
        if s == .done { lastProgress = 1 }
        if (try? ItemFileUpdater.setStatus(s, at: url)) != nil { onChanged() }
    }
}
