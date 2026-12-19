import Foundation
import DeepwellModel

public enum BookFiles {
    public static let folderName = "books"

    public static func folder(in library: URL) -> URL {
        library.appendingPathComponent(folderName, isDirectory: true)
    }

    public static func assets(forItemAt url: URL) -> URL { url.deletingPathExtension() }

    public static func chapterURL(_ chapter: BookChapter, itemURL: URL) -> URL? {
        let name = chapter.fileName
        guard name.hasSuffix(".md"), !name.hasPrefix("."), !name.contains("/") else { return nil }
        return assets(forItemAt: itemURL).appendingPathComponent(name)
    }
}
