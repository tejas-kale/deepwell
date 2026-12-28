import Foundation
import Observation

/// Downloads `gemma-4-E2B-it.litertlm` into app-managed storage with live progress and cancellation.
@Observable
@MainActor
public final class GemmaModelDownloader {
    public enum State: Equatable {
        case notInstalled
        case downloading(progress: Double)
        case installed(sizeBytes: Int64)
        case failed(String)
    }

    public private(set) var state: State = .notInstalled
    public let modelURL: URL
    public let downloadURL: URL

    @ObservationIgnored private let session: URLSession
    @ObservationIgnored private var activeDownloadID: UUID?
    @ObservationIgnored private var downloadTask: URLSessionDownloadTask?
    @ObservationIgnored private var observation: NSKeyValueObservation?

    public init(
        modelURL: URL = GemmaModelStorage.defaultModelURL(),
        downloadURL: URL = GemmaModelStorage.modelDownloadURL,
        session: URLSession = .shared
    ) {
        self.modelURL = modelURL
        self.downloadURL = downloadURL
        self.session = session
        refresh()
    }

    public func refresh() {
        guard downloadTask == nil else { return }
        if GemmaModelStorage.isModelInstalled(at: modelURL),
           let attrs = try? FileManager.default.attributesOfItem(atPath: modelURL.path),
           let size = attrs[.size] as? NSNumber {
            state = .installed(sizeBytes: size.int64Value)
        } else {
            state = .notInstalled
        }
    }

    public func startDownload() {
        guard downloadTask == nil else { return }
        let downloadID = UUID()
        activeDownloadID = downloadID
        state = .downloading(progress: 0)
        let targetURL = modelURL
        let task = session.downloadTask(with: downloadURL) { [weak self] tempURL, response, error in
            let result: Result<Void, Error>
            if let error {
                result = .failure(error)
            } else if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                result = .failure(GemmaError.loadFailed("download failed (HTTP \(http.statusCode))"))
            } else if let tempURL {
                do {
                    try GemmaModelStorage.importModel(from: tempURL, to: targetURL)
                    result = .success(())
                } catch {
                    result = .failure(error)
                }
            } else {
                result = .failure(GemmaError.loadFailed("download did not produce a file"))
            }
            Task { @MainActor [weak self] in
                self?.finishDownload(id: downloadID, result: result)
            }
        }
        observation = task.progress.observe(\.fractionCompleted, options: [.new]) { [weak self] progress, _ in
            let fraction = min(max(progress.fractionCompleted, 0), 1)
            Task { @MainActor [weak self] in
                guard let self, self.activeDownloadID == downloadID, self.downloadTask != nil else { return }
                self.state = .downloading(progress: fraction)
            }
        }
        downloadTask = task
        task.resume()
    }

    public func cancelDownload() {
        activeDownloadID = nil
        downloadTask?.cancel()
        observation?.invalidate()
        observation = nil
        downloadTask = nil
        refresh()
    }

    public func importFile(from sourceURL: URL) {
        cancelDownload()
        do {
            try GemmaModelStorage.importModel(from: sourceURL, to: modelURL)
            refresh()
        } catch {
            state = .failed("Couldn't import model: \(error.localizedDescription)")
        }
    }

    public func removeModel() {
        cancelDownload()
        do {
            try GemmaModelStorage.removeModel(at: modelURL)
            refresh()
        } catch {
            state = .failed("Couldn't remove model: \(error.localizedDescription)")
        }
    }

    private func finishDownload(id: UUID, result: Result<Void, Error>) {
        // Ignore stale completions from a cancelled download after a newer download started.
        guard activeDownloadID == id else { return }
        activeDownloadID = nil
        observation?.invalidate()
        observation = nil
        downloadTask = nil
        switch result {
        case .success:
            refresh()
        case .failure(let error):
            if (error as NSError).code == NSURLErrorCancelled {
                refresh()
            } else {
                state = .failed(error.localizedDescription)
            }
        }
    }
}
