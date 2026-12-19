import SwiftUI
import WebKit

enum ArticleImageFormat {
    static func isSVG(url: URL, mimeType: String?) -> Bool {
        if let mimeType, mimeType.lowercased() == "image/svg+xml" { return true }
        return url.pathExtension.lowercased() == "svg"
    }
}

/// Display SVG bytes in WebKit's image context, where SVG scripts and external resources are disabled.
struct SVGDataImage: View {
    let data: Data
    let alt: String
    var fitted: Bool = false
    let onFailure: () -> Void

    @State private var size: CGSize?

    var body: some View {
        ZStack {
            SVGWebView(data: data) { loadedSize in
                if let loadedSize {
                    size = loadedSize
                } else {
                    onFailure()
                }
            }
            .aspectRatio(size.map { $0.width / $0.height }, contentMode: fitted ? .fill : .fit)
            .frame(maxWidth: .infinity, maxHeight: fitted ? .infinity : nil)
            .frame(height: (!fitted && size == nil) ? 1 : nil)
            .opacity(size == nil ? 0 : 1)
            .allowsHitTesting(false)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(alt)
            .accessibilityHidden(size == nil)

            if !fitted, size == nil {
                ProgressView().frame(maxWidth: .infinity, minHeight: 120)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: fitted ? .infinity : nil)
    }
}

private struct SVGWebView {
    let data: Data
    let onLoad: (CGSize?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onLoad: onLoad) }

    func makeWebView(_ coordinator: Coordinator) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = coordinator
        web.underPageBackgroundColor = .clear
        #if os(iOS)
        web.isOpaque = false
        web.backgroundColor = .clear
        web.scrollView.backgroundColor = .clear
        web.scrollView.isScrollEnabled = false
        web.scrollView.contentInsetAdjustmentBehavior = .never
        #endif
        return web
    }

    func update(_ web: WKWebView, coordinator: Coordinator) {
        guard coordinator.data != data else { return }
        coordinator.data = data
        let html = """
        <!doctype html>
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src data:; style-src 'unsafe-inline'">
        <style>html, body { margin: 0; padding: 0; background: transparent; overflow: hidden; } img { display: block; width: 100%; height: auto; }</style>
        <img src="data:image/svg+xml;base64,\(data.base64EncodedString())">
        """
        coordinator.navigation = web.loadHTMLString(html, baseURL: nil)
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var data: Data?
        var navigation: WKNavigation?
        let onLoad: (CGSize?) -> Void

        init(onLoad: @escaping (CGSize?) -> Void) { self.onLoad = onLoad }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            webView.evaluateJavaScript("const img = document.images[0]; [img.naturalWidth, img.naturalHeight]") { result, _ in
                guard self.navigation === navigation else { return }
                guard let dimensions = result as? [Double], dimensions.count == 2,
                      dimensions.allSatisfy({ $0.isFinite && $0 > 0 }) else {
                    self.onLoad(nil)
                    return
                }
                self.onLoad(CGSize(width: dimensions[0], height: dimensions[1]))
            }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
            if self.navigation === navigation { onLoad(nil) }
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
            if self.navigation === navigation { onLoad(nil) }
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { onLoad(nil) }
    }
}

#if os(macOS)
extension SVGWebView: NSViewRepresentable {
    func makeNSView(context: Context) -> WKWebView { makeWebView(context.coordinator) }
    func updateNSView(_ web: WKWebView, context: Context) { update(web, coordinator: context.coordinator) }
}
#else
extension SVGWebView: UIViewRepresentable {
    func makeUIView(context: Context) -> WKWebView { makeWebView(context.coordinator) }
    func updateUIView(_ web: WKWebView, context: Context) { update(web, coordinator: context.coordinator) }
}
#endif
