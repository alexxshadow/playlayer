import SwiftUI
import WebKit

@MainActor
final class WebGuard: NSObject, WKNavigationDelegate, WKUIDelegate {
    static let shared = WebGuard()
    private var spare: WKWebView?
    private let observers = NSMapTable<WKWebView, LayerWebView.Coordinator>.weakToWeakObjects()

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard let observer = observers.object(forKey: webView), let navigation,
              observer.navigation === navigation else { return }
        observer.navigation = nil
        observer.ready?()
        observer.ready = nil
    }
    private let store = WKWebsiteDataStore.nonPersistent()
    private var rules: Task<WKContentRuleList, Error>?
    private lazy var threeScript: WKUserScript? = {
        guard let url = Bundle.main.url(forResource: "three.min", withExtension: "js"),
              let library = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return WKUserScript(source: "if (self !== top) {\n" + library + "\n" + Sandbox.stage + "\n}",
                            injectionTime: .atDocumentStart, forMainFrameOnly: false)
    }()

    func prepare() async throws -> WKContentRuleList {
        if rules == nil {
            rules = Task {
                guard let list = try await WKContentRuleListStore.default().compileContentRuleList(
                    forIdentifier: "Playlayer-Deny-v2", encodedContentRuleList: Sandbox.rules) else { throw URLError(.cannotParseResponse) }
                return list
            }
        }
        return try await rules!.value
    }

    func prewarm() async {
        guard spare == nil, let rule = try? await prepare(), spare == nil else { return }
        let web = makeView()
        spare = web
        web.configuration.userContentController.add(rule)
        web.loadHTMLString(Sandbox.document("<main></main>"), baseURL: nil)
    }

    func takeView() -> WKWebView {
        let web = spare ?? makeView()
        spare = nil
        return web
    }

    func makeView() -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = store
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        // CSP governs network loads. Also remove peer APIs, which can use other transports.
        let script = WKUserScript(source: """
        for(const name of ['RTCPeerConnection','webkitRTCPeerConnection','RTCDataChannel','WebTransport','open']){
          Object.defineProperty(window,name,{value:undefined,configurable:false,writable:false})
        }
        """, injectionTime: .atDocumentStart, forMainFrameOnly: false)
        configuration.userContentController.addUserScript(script)
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = self
        view.uiDelegate = self
        view.allowsLinkPreview = false
        view.scrollView.isScrollEnabled = false
        view.isOpaque = false
        return view
    }

    func load(_ content: LayerContent, in view: WKWebView, observer: LayerWebView.Coordinator? = nil) async throws {
        let rule = try await prepare()
        try Task.checkCancellation()
        guard let html = content.html, html.utf8.count <= 16384 else { throw URLError(.dataLengthExceedsMaximum) }
        let controller = view.configuration.userContentController
        controller.removeAllContentRuleLists()
        controller.add(rule)
        if html.contains("THREE") || html.contains("playScene") {
            guard let threeScript else { throw URLError(.fileDoesNotExist) }
            controller.addUserScript(threeScript)
        }
        let navigation = view.loadHTMLString(Sandbox.document(html), baseURL: nil)
        if let observer {
            guard let navigation else { throw URLError(.cannotLoadFromNetwork) }
            observer.navigation = navigation
            observers.setObject(observer, forKey: view)
        }
    }

    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping ([URL]?) -> Void) {
        completionHandler(nil)
    }

    func webView(_ webView: WKWebView, decideMediaCapturePermissionsFor origin: WKSecurityOrigin,
                 initiatedBy frame: WKFrameInfo, type: WKMediaCaptureType) async -> WKPermissionDecision {
        .deny
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let destination = action.request.url?.absoluteString
        let internalPage = destination == "about:blank" || destination == "about:srcdoc"
        decisionHandler(internalPage && action.targetFrame != nil && action.navigationType == .other ? .allow : .cancel)
    }
}

struct LayerWebView: UIViewRepresentable {
    let content: LayerContent
    var onReady: () -> Void = {}
    let onError: () -> Void

    final class Coordinator {
        var task: Task<Void, Never>?
        var navigation: WKNavigation?
        var ready: (() -> Void)?
    }
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> WKWebView {
        let web = WebGuard.shared.takeView()
        let observer = context.coordinator
        observer.ready = onReady
        observer.task = Task { [weak observer] in
            do {
                try await WebGuard.shared.load(content, in: web, observer: observer)
            }
            catch { if !Task.isCancelled { onError() } }
        }
        return web
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
    static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) {
        coordinator.task?.cancel()
        coordinator.navigation = nil
        coordinator.ready = nil
        view.stopLoading()
        view.navigationDelegate = nil
    }
}
