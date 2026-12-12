import XCTest
@testable import DeepwellUI
import DeepwellIndex

final class ArticleImageTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("deepwell-ui-images-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    func testLocalImageLoaderDownloadsEvictedPlaceholderBeforeReading() async throws {
        let photo = dir.appendingPathComponent("photo.jpg")
        let stub = ICloudPlaceholder.placeholderURL(forReal: photo)
        let expected = Data([0xFF, 0xD8, 0xFF, 0xE0])
        try Data().write(to: stub)

        let downloader = FakeDownloader { url in
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.1) {
                try? expected.write(to: url)
                try? FileManager.default.removeItem(at: stub)
            }
        }

        let loaded = await LocalImageLoader.load(url: photo, downloader: downloader, timeout: 5, pollInterval: 0.05)
        XCTAssertEqual(loaded, expected)
        XCTAssertEqual(downloader.requested, [photo])
    }

    func testLocalImageLoaderReturnsNilForMissingFile() async {
        let missing = dir.appendingPathComponent("missing.png")
        let downloader = FakeDownloader()
        let loaded = await LocalImageLoader.load(url: missing, downloader: downloader, timeout: 1, pollInterval: 0.05)
        XCTAssertNil(loaded)
        XCTAssertTrue(downloader.requested.isEmpty)
    }

    func testSVGDetectionMatchesExtensionAndMimeType() {
        XCTAssertTrue(ArticleImageFormat.isSVG(url: URL(string: "https://example.com/chart.svg")!, mimeType: nil))
        XCTAssertTrue(ArticleImageFormat.isSVG(url: URL(string: "https://example.com/chart.svg?v=2")!, mimeType: "application/octet-stream"))
        XCTAssertTrue(ArticleImageFormat.isSVG(url: URL(string: "https://cdn.example.com/image/12345")!, mimeType: "image/svg+xml"))
        XCTAssertFalse(ArticleImageFormat.isSVG(url: URL(string: "https://example.com/photo.png")!, mimeType: "image/png"))
    }
}

private final class FakeDownloader: UbiquitousDownloader, @unchecked Sendable {
    var requested: [URL] = []
    private let onStart: ((URL) -> Void)?

    init(onStart: ((URL) -> Void)? = nil) {
        self.onStart = onStart
    }

    func startDownloading(_ url: URL) throws {
        requested.append(url)
        onStart?(url)
    }
}
