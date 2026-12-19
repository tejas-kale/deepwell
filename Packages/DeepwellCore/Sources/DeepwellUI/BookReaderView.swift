import SwiftUI
import DeepwellIndex
import DeepwellLibrary
import DeepwellModel

public struct BookReaderView: View {
    let url: URL

    @Environment(\.scenePhase) private var scenePhase
    @State private var session: BookReadingSession
    @State private var start: BookPosition
    @State private var resetCount = 0

    public init(item: Item, url: URL, onChanged: @escaping () -> Void) {
        self.url = url
        _session = State(initialValue: BookReadingSession(item: item, url: url, onChanged: onChanged))
        let saved = item.bookPosition ?? BookPosition(chapter: 0)
        _start = State(initialValue: item.bookChapters.indices.contains(saved.chapter) ? saved : BookPosition(chapter: 0))
    }

    public var body: some View {
        let chapters = session.item.bookChapters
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
                    chapterView(chapters, index: start.chapter)
                        .id(ChapterViewID(chapter: start.chapter, reset: resetCount))
                }
            } else {
                ContentUnavailableView("No chapters", systemImage: "book.closed")
            }
        }
        .toolbar {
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
        .onDisappear { session.flush() }
#if os(iOS)
        .onChange(of: scenePhase) { if scenePhase != .active { session.flush() } }
#endif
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

    private func chapterView(_ chapters: [BookChapter], index: Int) -> some View {
        let next = index + 1
        let chapterStart = start
        let chapterReset = resetCount
        return BookChapterView(chapter: chapters[index], itemURL: url, start: chapterStart) { position, end in
            guard start == chapterStart, resetCount == chapterReset else { return }
            session.track(position, reachedChapterEnd: end)
        } header: {
            ArticleHeader(item: session.item)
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

    private func selectChapter(_ index: Int) {
        guard index != start.chapter else { return }
        start = BookPosition(chapter: index)
        session.track(start)
    }

    private func markStatus(_ status: ItemStatus) {
        guard session.setStatus(status), status == .unread else { return }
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
    let onPosition: (BookPosition, Bool) -> Void
    @ViewBuilder let header: () -> Header
    @ViewBuilder let footer: () -> Footer

    @State private var blocks: [ArticleBlock]?
    @State private var error: String?

    var body: some View {
        Group {
            if let blocks {
                BookChapterScroll(start: start, blocks: blocks, wordCount: chapter.wordCount,
                                  imageBase: BookFiles.assets(forItemAt: itemURL), onPosition: onPosition,
                                  header: header, footer: footer)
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
                blocks = ArticleBlocks.blocks(for: try CoordinatedFile.readString(file), title: chapter.title)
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
