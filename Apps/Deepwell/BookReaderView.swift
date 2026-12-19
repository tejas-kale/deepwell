import SwiftUI
import DeepwellIndex
import DeepwellLibrary
import DeepwellModel
import DeepwellUI

struct BookReaderView: View {
    let item: Item
    let url: URL

    @State private var selected = 0

    var body: some View {
        let chapters = item.bookChapters
        if chapters.indices.contains(selected) {
            VStack(spacing: 0) {
                Picker("Chapter", selection: $selected) {
                    ForEach(chapters.indices, id: \.self) { i in
                        Text(chapters[i].title).tag(i)
                    }
                }
                .padding()
                Divider()
                BookChapterView(chapter: chapters[selected], itemURL: url, item: item)
                    .id(chapters[selected].fileName)
            }
        } else {
            ContentUnavailableView("No chapters", systemImage: "book.closed")
        }
    }
}

private struct BookChapterView: View {
    let chapter: BookChapter
    let itemURL: URL
    let item: Item

    @State private var blocks: [ArticleBlock]?
    @State private var error: String?

    var body: some View {
        Group {
            if let blocks {
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        ArticleHeader(item: item)
                        Text(chapter.title).font(.title2)
                        MarkdownBody(blocks: blocks, overlay: nil, imageBase: BookFiles.assets(forItemAt: itemURL)) { _ in }
                    }
                    .padding(.horizontal, 32).padding(.vertical, 40)
                    .frame(maxWidth: 700, alignment: .leading)
                    .frame(maxWidth: .infinity)
                }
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
