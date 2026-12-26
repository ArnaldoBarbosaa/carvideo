set -e
cat > "Sources/App/AppDelegate.swift" <<'CVEOF'
import AVFoundation
import UIKit

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
    ) -> Bool {
        configureAudio()
        NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  AVAudioSession.InterruptionType(rawValue: raw) == .ended else { return }
            self?.configureAudio()
        }
        return true
    }

    /// Áudio em segundo plano: categoria "playback" mantém o som com a tela bloqueada ou em outro app.
    private func configureAudio() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .moviePlayback)
        try? session.setActive(true)
    }
}
CVEOF
cat > "Sources/Web/BrowserTab.swift" <<'CVEOF'
import Combine
import WebKit

/// Uma aba: um WKWebView próprio. Todas dividem os mesmos cookies (login único).
final class BrowserTab: NSObject, ObservableObject, Identifiable, WKNavigationDelegate, WKUIDelegate {
    static let userAgent =
        "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 "
        + "(KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"

    /// Faz a página achar que está sempre visível, para o player não pausar em segundo plano.
    static let keepAliveScript = """
    (function(){
      try {
        var d = document;
        Object.defineProperty(d, 'hidden', {get: function(){ return false; }, configurable: true});
        Object.defineProperty(d, 'visibilityState', {get: function(){ return 'visible'; }, configurable: true});
        Object.defineProperty(d, 'webkitHidden', {get: function(){ return false; }, configurable: true});
        Object.defineProperty(d, 'webkitVisibilityState', {get: function(){ return 'visible'; }, configurable: true});
        var stop = function(e){ e.stopImmediatePropagation(); };
        d.addEventListener('visibilitychange', stop, true);
        d.addEventListener('webkitvisibilitychange', stop, true);
      } catch (e) {}
    })();
    """

    let id = UUID()
    let webView: WKWebView
    @Published var title = "Nova aba"
    @Published var urlString = ""
    private var observers: [NSKeyValueObservation] = []

    init(url: URL?) {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.websiteDataStore = .default()
        config.userContentController.addUserScript(
            WKUserScript(source: BrowserTab.keepAliveScript, injectionTime: .atDocumentStart, forMainFrameOnly: false)
        )
        webView = WKWebView(frame: .zero, configuration: config)
        webView.customUserAgent = BrowserTab.userAgent
        super.init()
        webView.navigationDelegate = self
        webView.uiDelegate = self
        observers = [
            webView.observe(\.title) { [weak self] w, _ in
                if let t = w.title, !t.isEmpty { self?.title = t }
            },
            webView.observe(\.url) { [weak self] w, _ in
                self?.urlString = w.url?.absoluteString ?? ""
            },
        ]
        if let url { webView.load(URLRequest(url: url)) }
    }

    // MARK: WKNavigationDelegate

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        let isMain = navigationAction.targetFrame?.isMainFrame ?? true
        if isMain, let url = navigationAction.request.url, !BrowserStore.isLoadable(url), url.scheme != "about" {
            decisionHandler(.cancel)
        } else {
            decisionHandler(.allow)
        }
    }

    // MARK: WKUIDelegate

    /// Links que abririam janela nova abrem na mesma aba.
    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if navigationAction.targetFrame == nil {
            webView.load(navigationAction.request)
        }
        return nil
    }
}
CVEOF
