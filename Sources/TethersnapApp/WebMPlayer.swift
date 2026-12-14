import SwiftUI
import WebKit

/// Loads WebKit's built-in video player directly from the source file.
struct WebMPlayer: NSViewRepresentable {
    let url: URL
    let onFailure: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(url: url, onFailure: onFailure)
    }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.mediaTypesRequiringUserActionForPlayback = []

        let scripts = configuration.userContentController
        scripts.add(context.coordinator, contentWorld: .defaultClient, name: Coordinator.errorMessageName)
        // WebKit's standalone media styles set a minimum player width that can
        // overflow the sheet. Use the element's inline controls and fit it here.
        scripts.addUserScript(WKUserScript(source: """
        const style = document.createElement('style');
        style.textContent = `
            html, body {
                width: 100%;
                height: 100%;
                margin: 0;
                overflow: hidden;
                overscroll-behavior: none;
            }
            body > video {
                position: fixed;
                inset: 0;
                width: 100%;
                height: 100%;
                object-fit: contain;
            }
        `;
        document.documentElement.append(style);

        // WebKit adds the class after the document-start script runs. Its
        // important rules inside the media controls' shadow root win over ours.
        new MutationObserver(() => {
            document.querySelector('body > video.media-document')?.classList.remove('media-document');
        }).observe(document.documentElement, { childList: true, subtree: true, attributes: true, attributeFilter: ['class'] });

        document.addEventListener('error', event => {
            if (event.target instanceof HTMLMediaElement) {
                window.webkit.messageHandlers.\(Coordinator.errorMessageName).postMessage(null);
            }
        }, true);
        """, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .defaultClient))

        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        view.loadFileURL(url, allowingReadAccessTo: url)
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {}

    static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) {
        view.navigationDelegate = nil
        view.configuration.userContentController.removeScriptMessageHandler(forName: Coordinator.errorMessageName, contentWorld: .defaultClient)
        view.pauseAllMediaPlayback()
        view.stopLoading()
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        static let errorMessageName = "mediaError"
        private static let plugInHandledLoadCode = 204

        private let url: URL
        private let onFailure: () -> Void

        init(url: URL, onFailure: @escaping () -> Void) {
            self.url = url
            self.onFailure = onFailure
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            action.request.url == url && action.targetFrame?.isMainFrame == true ? .allow : .cancel
        }

        func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
            guard response.canShowMIMEType, response.response.mimeType == "video/webm" else {
                onFailure()
                return .cancel
            }
            return .allow
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            handleNavigationFailure(error)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            handleNavigationFailure(error)
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            onFailure()
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            onFailure()
        }

        private func handleNavigationFailure(_ error: Error) {
            let error = error as NSError
            // WebKit cancels the page load when its video element takes over the file.
            // The element reports its own playback errors through the message handler.
            guard error.domain != "WebKitErrorDomain" || error.code != Self.plugInHandledLoadCode else { return }
            onFailure()
        }
    }
}
