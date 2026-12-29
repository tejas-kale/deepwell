import SwiftUI
import DeepwellUI
import DeepwellModel
import DeepwellIndex
import DeepwellLibrary
import DeepwellNarration
import DeepwellTagging
import DeepwellTranscription

/// The iOS reader shell around DeepwellUI's views: downloads the item if iCloud evicted it, shows articles and
/// magazine articles (article text), YouTube (embed plus transcript) and podcasts (player plus transcript), and writes
/// status and scroll progress back through `ItemFileUpdater` with the Mac reader's debounce (`ReadingState`).
/// Ticket 17: articles and magazine articles can be listened to, as on the Mac (DeepwellUI's `NarrationPlayer`,
/// `ListenOverlay`, word highlight and tap-to-seek); playback carries on with the screen locked.
struct MobileReaderView: View {
    let title: String
    let url: URL
    /// Library root: where the shared pronunciations.yml and annotations live.
    let libraryFolder: URL
    /// The "Reading speed" setting synced from the Mac.
    let wordsPerMinute: Int
    var index: LibraryIndex? = nil
    var initialAnnotationTarget: AnnotationScrollTarget? = nil
    var annotationsRevision: Int = 0
    let onChanged: () -> Void

    @Environment(MobileAppModel.self) private var model
    @State private var narration: NarrationPlayer?
    @State private var overlayWords: [Int: [(range: Range<Int>, index: Int)]] = [:]
    /// Auto-scroll follows the spoken word until the reader scrolls by hand.
    @State private var following = true
    @State private var annotationsModel: ArticleAnnotationsModel?
    @State private var showAnnotations = false
    @State private var editingAnnotation: Annotation?

    enum Phase { case loading, ready(ItemDocument), failed(String) }
    @State private var phase = Phase.loading
    @State private var status: ItemStatus = .unread
    @State private var saveTask: Task<Void, Never>?
    @State private var lastProgress = 0.0
    @State private var blocks: [ArticleBlock] = []
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Group {
            switch phase {
            case .loading:
                VStack(spacing: 8) { ProgressView(); Text("Downloading from iCloud…").font(.caption).foregroundStyle(.secondary) }
            case .failed(let msg):
                ContentUnavailableView("Can't open this item", systemImage: "exclamationmark.icloud", description: Text(msg))
            case .ready(let doc) where doc.item.type == .book:
                BookReaderView(
                    item: doc.item,
                    url: url,
                    wordsPerMinute: wordsPerMinute,
                    annotationsModel: annotationsModel,
                    onEditAnnotation: { editingAnnotation = $0 },
                    onAnnotationsChanged: onChanged,
                    makeNarrationSession: { chapterTitle, chapterBody, folder in
                        model.settings.reloadKeys()
                        let speechAccount = model.settings.speechAccount(for: model.settings.narration.provider)
                        return NarrationSession(
                            chapterTitle: chapterTitle,
                            chapterBody: chapterBody,
                            folder: folder,
                            settings: model.settings.narration,
                            pronunciations: PronunciationStore(libraryFolder: libraryFolder).merged(),
                            keys: speechAccount.store,
                            transcriber: NarrationTranscribers.bestAvailable(locale: Locale(identifier: "en-US"))
                        )
                    },
                    hasSpeechKey: hasSpeechKey,
                    onChanged: onChanged
                )
            case .ready(let doc) where doc.item.type == .youtube:
                YouTubeTranscriptView(document: doc)
            case .ready(let doc) where doc.item.type == .podcast:
                PodcastPlayerView(document: doc)
            case .ready(let doc):
                article(doc)
            }
        }
        .background(Ayu.background)
        .navigationTitle(bookDocument?.item.title ?? title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if case .ready(let doc) = phase, doc.item.type.supportsAnnotations {
                ToolbarItem(placement: .primaryAction) {
                    Button { showAnnotations = true } label: {
                        let count = annotationsModel?.annotations.count ?? 0
                        Label(count > 0 ? "Annotations (\(count))" : "Annotations", systemImage: "highlighter")
                    }
                }
            }
            if case .ready(let doc) = phase, canListen(doc), hasSpeechKey || hasLocalNarration {
                ToolbarItem(placement: .primaryAction) {
                    Button { listen() } label: {
                        Label(narration?.state == .playing ? "Pause" : "Listen",
                              systemImage: narration?.state == .playing ? "pause.fill" : "headphones")
                    }
                }
            }
            if bookDocument == nil {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Picker("Status", selection: Binding(get: { status }, set: setStatus)) {
                            ForEach(ItemStatus.allCases, id: \.self) { s in
                                Label(s.rawValue.capitalized, systemImage: s.symbol).tag(s)
                            }
                        }
                    } label: {
                        Label(status.rawValue.capitalized, systemImage: status.symbol)
                    }
                    .disabled(!isReady)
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
        // Leaving the article stops listening (locking the screen doesn't: that isn't a disappear).
        .onDisappear { narration?.stop(); saveTask?.cancel(); flush() }
        // iOS may suspend or end the app in the background: write pending progress before that.
        .onChange(of: scenePhase) { if scenePhase != .active { saveTask?.cancel(); flush() } }
    }

    private var bookDocument: ItemDocument? {
        guard case .ready(let doc) = phase, doc.item.type == .book else { return nil }
        return doc
    }

    private var isReady: Bool { if case .ready = phase { true } else { false } }

    private var hasSpeechKey: Bool {
        let availability = ProviderAvailability(
            hasAnthropic: model.settings.anthropic.hasKey,
            hasOpenRouter: model.settings.openRouter.hasKey,
            hasGemini: model.settings.gemini.hasKey
        )
        switch model.settings.narration.provider {
        case .openRouter: return availability.hasOpenRouter
        case .gemini: return availability.hasGemini
        }
    }

    private var hasLocalNarration: Bool {
        NarrationSession.hasLocalNarration(in: NarrationSession.folder(forItemFile: url))
    }

    private func canListen(_ doc: ItemDocument) -> Bool {
        doc.item.type == .article || doc.item.type == .magazineArticle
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
            .padding(.horizontal, 20).padding(.vertical, 24)
            .padding(.bottom, n == nil ? 0 : 90)
            .frame(maxWidth: 700, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .overlay(alignment: .bottom) {
            if let n { ListenOverlay(player: n, following: $following) }
        }
    }

    /// Listen / Pause. The first tap builds the session (same `.narration/` folder and chunk keys as the Mac, so audio
    /// made there is reused) and resumes from the position saved on either device.
    private func listen() {
        if let narration { narration.toggle(); return }
        guard case .ready(let doc) = phase else { return }
        model.settings.reloadKeys()
        let speechAccount = model.settings.speechAccount(for: model.settings.narration.provider)
        guard speechAccount.hasKey else { return }
        let session = NarrationSession(
            item: doc.item, body: doc.body, folder: NarrationSession.folder(forItemFile: url),
            settings: model.settings.narration,
            pronunciations: PronunciationStore(libraryFolder: libraryFolder).merged(),
            keys: speechAccount.store,
            transcriber: NarrationTranscribers.bestAvailable(locale: Locale(identifier: "en-US")))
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
            let doc = try await Task.detached { [url] in
                try FrontmatterCodec.decode(CoordinatedFile.readString(url))
            }.value
            try Task.checkCancellation()
            if doc.item.type != .book {
                status = doc.item.status
                lastProgress = doc.item.progress
                blocks = ArticleBlocks.blocks(for: ArticleBlocks.readerBody(doc.body, item: doc.item), title: doc.item.title)
            }
            if doc.item.type.supportsAnnotations {
                let annModel = ArticleAnnotationsModel(itemID: doc.item.id, library: libraryFolder, index: index)
                if let initialAnnotationTarget {
                    annModel.jumpTo(blockIndex: initialAnnotationTarget.blockIndex,
                                    annotationID: initialAnnotationTarget.annotationID,
                                    chapter: initialAnnotationTarget.chapter)
                }
                annotationsModel = annModel
            }
            phase = .ready(doc)
        } catch is CancellationError {
            return
        } catch ICloudPlaceholder.DownloadError.timedOut {
            phase = .failed("It hasn't downloaded from iCloud yet. Check your connection and try again.")
        } catch {
            phase = .failed(error.localizedDescription)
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

    /// Writes the furthest progress (coordinated read-modify-write; progress never moves back, done stays done).
    private func flush() {
        guard isReady, bookDocument == nil, lastProgress > 0 else { return }
        if let doc = try? ItemFileUpdater.setProgress(lastProgress, at: url) {
            status = doc.item.status
            onChanged()
        }
    }

    private func setStatus(_ s: ItemStatus) {
        saveTask?.cancel()
        status = s
        if s == .unread { lastProgress = 0 }
        if s == .done { lastProgress = 1 }
        if (try? ItemFileUpdater.setStatus(s, at: url)) != nil { onChanged() }
    }
}

extension ItemStatus {
    var symbol: String {
        switch self {
        case .unread: "circle"
        case .reading: "circle.lefthalf.filled"
        case .done: "checkmark.circle.fill"
        }
    }
}

extension ItemType {
    var symbol: String {
        switch self {
        case .article: "doc.text"
        case .youtube: "play.rectangle"
        case .podcast: "waveform"
        case .magazineArticle: "magazine"
        case .book: "book.closed"
        }
    }
}
