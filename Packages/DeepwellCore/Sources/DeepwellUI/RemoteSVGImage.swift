import SwiftUI
import WebKit

/// Display an SVG in WebKit's image context, where SVG scripts and external resources are disabled.
struct RemoteSVGImage: View {
    let url: URL
    let alt: String

    @State private var data: Data?
    @State private var size: CGSize?
    @State private var failed = false

    var body: some View {
        Group {
            if failed {
                Link(destination: url) {
                    Label(alt.isEmpty ? "Image unavailable. Open image" : "\(alt) (open image)", systemImage: "photo")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            } else {
                ZStack {
                    if let data {
                        SVGWebView(data: data) { size in
                            self.size = size
                            failed = size == nil
                        }
                        .aspectRatio(size ?? CGSize(width: 1, height: 1), contentMode: .fit)
                        .frame(height: size == nil ? 1 : nil)
                        .opacity(size == nil ? 0 : 1)
                        .allowsHitTesting(false)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(alt)
                        .accessibilityHidden(size == nil)
                    }
                    if size == nil {
                        ProgressView().frame(maxWidth: .infinity, minHeight: 120)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity)
        .task(id: url) {
            data = nil
            size = nil
            failed = false
            do {
                let (bytes, response) = try await URLSession.shared.data(from: url)
                try Task.checkCancellation()
                guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                    failed = true
                    return
                }
                data = bytes
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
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
        web.scrollView.isScrollEnabled = false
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
        <style>body { margin: 0; } img { display: block; width: 100%; }</style>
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
