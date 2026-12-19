import SwiftUI
import DeepwellIndex
import DeepwellLibrary
import DeepwellModel
import DeepwellUI

struct BookReaderView: View {
    let url: URL

    @State private var session: BookReadingSession
    @State private var start: BookPosition
    @State private var resetCount = 0

    init(item: Item, url: URL, onChanged: @escaping () -> Void) {
        self.url = url
        _session = State(initialValue: BookReadingSession(item: item, url: url, onChanged: onChanged))
        let saved = item.bookPosition ?? BookPosition(chapter: 0)
        _start = State(initialValue: item.bookChapters.indices.contains(saved.chapter) ? saved : BookPosition(chapter: 0))
    }

    var body: some View {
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
            ToolbarItem {
                Picker("Status", selection: Binding(get: { session.item.status }, set: markStatus)) {
                    ForEach(ItemStatus.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
                }
                .pickerStyle(.segmented)
            }
        }
        .task { session.open() }
        .onDisappear { session.flush() }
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
                try await ICloudPlaceholder.ensureLocal(file)
                try Task.checkCancellation()
                blocks = ArticleBlocks.blocks(for: try CoordinatedFile.readString(file), title: chapter.title)
            } catch is CancellationError {
                return
            } catch {
                self.error = "Could not open \(chapter.title). \(error.localizedDescription)"
            }
        }
    }
}
