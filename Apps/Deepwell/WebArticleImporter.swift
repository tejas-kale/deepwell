import WebKit
import DeepwellMagazines

/// Run the Safari capture scripts in an isolated world without sharing browser cookies.
@MainActor
final class WebArticleImporter: NSObject, WKNavigationDelegate {
    private let completion = AsyncThrowingStream<Void, Error>.makeStream()

    func extract(_ url: URL?) async throws -> String {
        guard let url, ["https", "http"].contains(url.scheme?.lowercased() ?? "") else {
            throw URLError(.badURL)
        }
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let world = WKContentWorld.world(name: "DeepwellImport")
        for name in ["readability", "turndown", "turndown-plugin-gfm", "extract"] {
            guard let file = Bundle.main.url(forResource: name, withExtension: "js") else {
                throw CocoaError(.fileNoSuchFile)
            }
            let script = try String(contentsOf: file, encoding: .utf8)
            config.userContentController.addUserScript(WKUserScript(
                source: script, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: world))
        }
        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = self
        web.load(URLRequest(url: url, timeoutInterval: 30))
        let timeout = Task {
            try await Task.sleep(for: .seconds(45))
            completion.continuation.finish(throwing: URLError(.timedOut))
        }
        defer {
            timeout.cancel()
            web.stopLoading()
        }
        for try await _ in completion.stream {}
        let script = """
        DeepwellExtract.extract(document, location.href, {
            Readability, TurndownService, gfm: turndownPluginGfm.gfm
        })?.markdown
        """
        guard let body = try await web.evaluateJavaScript(script, in: nil, in: world) as? String else {
            throw ArticleReimport.Failure.empty
        }
        return body
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        completion.continuation.finish()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        completion.continuation.finish(throwing: error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        completion.continuation.finish(throwing: error)
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        if response.isForMainFrame, let http = response.response as? HTTPURLResponse,
           !(200..<300).contains(http.statusCode) {
            completion.continuation.finish(throwing: URLError(.badServerResponse))
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }
}
