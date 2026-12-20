import Foundation
import DeepwellMenu
import DeepwellIndex
import DeepwellLibrary

/// Offline pinning (ticket 17): the phone keeps the Current Focus queue downloaded, each item's `.md` and its
/// `.narration/` folder, so it can be read and listened to in airplane mode. `pins` is pure (tested); the rest asks
/// iCloud to download and reads back how far it got.
public enum OfflinePins {
    public struct Pin: Equatable, Sendable {
        public var itemID: String
        public var item: URL
        public var narration: URL
    }

    /// How a pinned item's files stand on this device.
    public enum State: Equatable, Sendable { case downloaded, downloading, notDownloaded }

    /// One file's state as iCloud reports it.
    public enum FileState: Equatable, Sendable { case local, downloading, remote }

    /// What to keep downloaded for a queue: each entry whose item is in the index (by id → path relative to the
    /// library), in queue order, once each.
    public static func pins(queue: WeekQueue?, relativePaths: [String: String], library: URL) -> [Pin] {
        guard let queue else { return [] }
        var seen = Set<String>()
        return queue.entries.compactMap { e in
            guard let rel = relativePaths[e.itemID], seen.insert(e.itemID).inserted else { return nil }
            let item = library.appendingPathComponent(rel)
            return Pin(itemID: e.itemID, item: item, narration: NarrationSession.folder(forItemFile: item))
        }
    }

    /// The item file and every narration file (none if it was never narrated) decide the badge.
    public static func state(item: FileState, narration: [FileState]) -> State {
        let all = [item] + narration
        if all.allSatisfy({ $0 == .local }) { return .downloaded }
        if all.contains(.downloading) { return .downloading }
        return .notDownloaded
    }

    // MARK: iCloud

    /// Asks iCloud to download the item and its narration folder(s) (each file in them, placeholders included).
    /// For books, also includes chapter `.narration/` folders inside the book's `.assets` directory.
    /// Harmless for files already local or outside iCloud.
    public static func request(_ pin: Pin, fileManager fm: FileManager = .default) {
        try? fm.startDownloadingUbiquitousItem(at: pin.item)
        for folder in narrationFolders(pin, fileManager: fm) {
            try? fm.startDownloadingUbiquitousItem(at: folder)
        }
        for url in narrationFiles(pin, fileManager: fm) { try? fm.startDownloadingUbiquitousItem(at: url) }
    }

    public static func state(of pin: Pin, fileManager fm: FileManager = .default) -> State {
        state(item: fileState(pin.item, fileManager: fm), narration: narrationFiles(pin, fileManager: fm).map { fileState($0, fileManager: fm) })
    }

    /// All narration folders for `pin`: the item's own `.narration/` plus any chapter `.narration/` folders inside a book's `.assets` folder.
    static func narrationFolders(_ pin: Pin, fileManager fm: FileManager) -> [URL] {
        var folders = [pin.narration]
        let assets = BookFiles.assets(forItemAt: pin.item)
        if let names = try? fm.contentsOfDirectory(atPath: assets.path) {
            for name in names.sorted() where name.hasSuffix(".narration") {
                folders.append(assets.appendingPathComponent(name))
            }
        }
        return folders
    }

    /// The real URLs of the files in all narration folders (an evicted `.x.mp3.icloud` placeholder maps to `x.mp3`).
    static func narrationFiles(_ pin: Pin, fileManager fm: FileManager) -> [URL] {
        var out: [URL] = []
        for folder in narrationFolders(pin, fileManager: fm) {
            guard let names = try? fm.contentsOfDirectory(atPath: folder.path) else { continue }
            for name in names {
                let url = folder.appendingPathComponent(name)
                out.append(ICloudPlaceholder.realURL(forPlaceholder: url) ?? url)
            }
        }
        return out
    }

    static func fileState(_ url: URL, fileManager fm: FileManager) -> FileState {
        let keys: Set<URLResourceKey> = [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey, .ubiquitousItemIsDownloadingKey]
        guard let v = try? url.resourceValues(forKeys: keys), v.isUbiquitousItem == true else {
            // Not in iCloud (or not readable): local if the file itself is there, else remote (a placeholder or nothing yet).
            return fm.fileExists(atPath: url.path) ? .local : .remote
        }
        switch v.ubiquitousItemDownloadingStatus {
        case .current?, .downloaded?: return .local
        default: return v.ubiquitousItemIsDownloading == true ? .downloading : .remote
        }
    }
}
