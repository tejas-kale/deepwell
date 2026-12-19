import Foundation
import DeepwellModel

public enum BookFiles {
    public static let folderName = "books"

    public static func folder(in library: URL) -> URL {
        library.appendingPathComponent(folderName, isDirectory: true)
    }

    public static func isItemFile(_ url: URL, in library: URL) -> Bool {
        url.pathExtension.lowercased() == "md"
            && url.deletingLastPathComponent().standardizedFileURL.pathComponents
                == folder(in: library).standardizedFileURL.pathComponents
    }

    public static func assets(forItemAt url: URL) -> URL { url.deletingPathExtension() }

    public static func chapterURL(_ chapter: BookChapter, itemURL: URL) -> URL? {
        let name = chapter.fileName
        guard name.hasSuffix(".md"), !name.hasPrefix("."), !name.contains("/") else { return nil }
        return assets(forItemAt: itemURL).appendingPathComponent(name)
    }

    public static func coverURL(forItemAt itemURL: URL, coverName: String) -> URL? {
        guard !coverName.isEmpty, !coverName.hasPrefix("."), !coverName.contains("/") else { return nil }
        return assets(forItemAt: itemURL).appendingPathComponent(coverName)
    }

    public static func coverURL(forItem item: Item, at itemURL: URL) -> URL? {
        guard let name = item.bookDetails?.cover else { return nil }
        return coverURL(forItemAt: itemURL, coverName: name)
    }
}
