import SwiftUI
import DeepwellModel
import DeepwellIndex
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// One library row (ticket 19 moved it here from the Mac app so the phone's Library uses it too): title (bold when
/// unread), snippet or summary, tag chips with the new-tag mark, capture date and a progress bar while reading. The
/// type icon (or book cover thumbnail when available) carries the status badge. `typeSymbol` is the app's SF Symbol
/// for the item type.
public struct ItemRow: View {
    let entry: IndexedItem
    let typeSymbol: String
    let coverURL: URL?

    public init(entry: IndexedItem, typeSymbol: String, coverURL: URL? = nil) {
        self.entry = entry
        self.typeSymbol = typeSymbol
        self.coverURL = coverURL
    }

    public var body: some View {
        HStack(alignment: .top, spacing: 10) {
            leadingArtwork
            VStack(alignment: .leading, spacing: 5) {
                Text(entry.item.title.isEmpty ? "Untitled" : entry.item.title)
                    .fontWeight(entry.item.status == .unread ? .semibold : .regular)
                    .foregroundStyle(entry.item.status == .done ? AnyShapeStyle(.secondary) : AnyShapeStyle(Ayu.text))
                    .lineLimit(2)
                if let line = entry.snippet ?? entry.item.summary.flatMap({ $0.isEmpty ? nil : $0 }) {
                    Text(line).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                if !entry.item.tags.isEmpty {
                    FlowLayout(spacing: 4) {
                        ForEach(entry.item.tags, id: \.self) { t in
                            let isNew = entry.newTags.contains(t)
                            Text(isNew ? "\(t) • new" : t)
                                .font(.caption2).lineLimit(1)
                                .padding(.horizontal, 6).padding(.vertical, 1)
                                .background(isNew ? Ayu.accent.opacity(0.3) : Ayu.chip, in: Capsule())
                        }
                    }
                }
                HStack(spacing: 6) {
                    if entry.item.type == .book { Text("Book") }
                    Text(entry.item.capturedAt, format: .dateTime.day().month(.abbreviated)).fixedSize()
                    if entry.item.status == .reading { ProgressView(value: entry.item.progress).frame(width: 40) }
                }
                .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 3)
    }

    @ViewBuilder
    private var leadingArtwork: some View {
        if let coverURL {
            BookCoverThumbnail(url: coverURL, status: entry.item.status, fallback: typeIcon)
        } else {
            typeIcon
        }
    }

    /// The type icon carries the status: a blue dot = unread, a half-filled ring = in progress, a check = done.
    private var typeIcon: some View {
        Image(systemName: typeSymbol)
            .font(.title3).foregroundStyle(.secondary).frame(width: 26, height: 26)
            .overlay(alignment: .topTrailing) { StatusBadge(status: entry.item.status) }
            .help(entry.item.status.rawValue.capitalized)
    }
}

/// Loads a local book cover image (downloading from iCloud if evicted) and falls back cleanly if unreadable.
struct BookCoverImage: View {
    let url: URL
    let width: CGFloat
    let height: CGFloat
    let cornerRadius: CGFloat
    let onFailed: () -> Void

    @State private var image: Image?
    @State private var svgData: Data?

    init(url: URL, width: CGFloat, height: CGFloat, cornerRadius: CGFloat = 4, onFailed: @escaping () -> Void = {}) {
        self.url = url
        self.width = width
        self.height = height
        self.cornerRadius = cornerRadius
        self.onFailed = onFailed
    }

    var body: some View {
        Group {
            if let image {
                image
                    .resizable()
                    .scaledToFill()
                    .frame(width: width, height: height)
                    .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
                    .overlay(RoundedRectangle(cornerRadius: cornerRadius).strokeBorder(.quaternary))
            } else if let svgData {
                SVGDataImage(data: svgData, alt: "", fitted: true) {
                    self.svgData = nil
                    onFailed()
                }
                .frame(width: width, height: height)
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
                .overlay(RoundedRectangle(cornerRadius: cornerRadius).strokeBorder(.quaternary))
            } else {
                Color.clear.frame(width: width, height: height)
            }
        }
        .task(id: url) {
            image = nil
            svgData = nil
            guard let data = await LocalImageLoader.load(url: url), !Task.isCancelled else {
                if !Task.isCancelled { onFailed() }
                return
            }
            if ArticleImageFormat.isSVG(url: url, mimeType: nil) {
                svgData = data
            } else if let decoded = Self.decode(data) {
                image = decoded
            } else {
                onFailed()
            }
        }
    }

    private static func decode(_ data: Data) -> Image? {
        #if canImport(UIKit)
        UIImage(data: data).map { Image(uiImage: $0) }
        #else
        NSImage(data: data).map { Image(nsImage: $0) }
        #endif
    }
}

private struct BookCoverThumbnail<Fallback: View>: View {
    let url: URL
    let status: ItemStatus
    let fallback: Fallback

    @State private var failed = false

    var body: some View {
        if failed {
            fallback
        } else {
            BookCoverImage(url: url, width: 28, height: 40, cornerRadius: 3) { failed = true }
                .overlay(alignment: .topTrailing) { StatusBadge(status: status) }
                .help(status.rawValue.capitalized)
        }
    }
}

public struct StatusBadge: View {
    let status: ItemStatus

    public init(status: ItemStatus) { self.status = status }

    public var body: some View {
        switch status {
        case .unread: Circle().fill(Ayu.blue).frame(width: 9, height: 9).offset(x: 3, y: -2)
        case .reading: Image(systemName: "circle.lefthalf.filled").font(.system(size: 9)).foregroundStyle(Ayu.orange).offset(x: 4, y: -3)
        case .done: Image(systemName: "checkmark.circle.fill").font(.system(size: 10)).foregroundStyle(Ayu.green).offset(x: 4, y: -3)
        }
    }
}

/// Left-to-right layout that wraps onto new lines, so tags are never truncated to "age…".
public struct FlowLayout: Layout {
    var spacing: CGFloat = 4

    public init(spacing: CGFloat = 4) { self.spacing = spacing }

    public func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(subviews, width: proposal.width ?? .infinity).size
    }

    public func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let r = arrange(subviews, width: bounds.width)
        for (i, p) in r.origins.enumerated() { subviews[i].place(at: CGPoint(x: bounds.minX + p.x, y: bounds.minY + p.y), proposal: .unspecified) }
    }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> (origins: [CGPoint], size: CGSize) {
        var origins: [CGPoint] = [], x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0, maxX: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width { x = 0; y += rowH + spacing; rowH = 0 }
            origins.append(CGPoint(x: x, y: y))
            x += size.width + spacing; rowH = max(rowH, size.height); maxX = max(maxX, x - spacing)
        }
        return (origins, CGSize(width: maxX, height: y + rowH))
    }
}
