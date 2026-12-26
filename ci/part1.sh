set -e
mkdir -p "$(dirname "Sources/App/AppDelegate.swift")"
cat > "Sources/App/AppDelegate.swift" <<'CVEOF'
import UIKit

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
    ) -> Bool {
        true
    }
}
CVEOF
mkdir -p "$(dirname "Sources/App/PhoneSceneDelegate.swift")"
cat > "Sources/App/PhoneSceneDelegate.swift" <<'CVEOF'
import SwiftUI
import UIKit

final class PhoneSceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(
        _ scene: UIScene,
        willConnectTo session: UISceneSession,
        options connectionOptions: UIScene.ConnectionOptions
    ) {
        guard let windowScene = scene as? UIWindowScene else { return }
        let window = UIWindow(windowScene: windowScene)
        window.rootViewController = UIHostingController(rootView: RootView())
        window.makeKeyAndVisible()
        self.window = window

        LocationSpeedProvider.shared.requestAuthorization()
        BrowserStore.shared.start()
    }
}
CVEOF
mkdir -p "$(dirname "Sources/Player/PlayerCommand.swift")"
cat > "Sources/Player/PlayerCommand.swift" <<'CVEOF'
import Foundation
import WebKit

enum PlayerCommand: Equatable {
    case togglePlay
    case pause
    case seek(seconds: Double)      // relativo: +10 / -10
    case seekTo(seconds: Double)    // absoluto
    case back
    case forward
    case scroll(dy: Double)
    case fullscreen(Bool)
    case tap(x: Double, y: Double)

    private static let videoGuard = "const v=document.querySelector('video'); if(!v) return;"

    var javaScript: String {
        let g = PlayerCommand.videoGuard
        switch self {
        case .togglePlay:
            return "(function(){\(g) if(v.paused){v.play();}else{v.pause();}})();"
        case .pause:
            return "(function(){\(g) v.pause();})();"
        case .seek(let seconds):
            return "(function(){\(g) if(!isFinite(v.duration)) return; "
                + "v.currentTime=Math.min(v.duration, Math.max(0, v.currentTime + (\(seconds))));})();"
        case .seekTo(let seconds):
            return "(function(){\(g) if(!isFinite(v.duration)) return; "
                + "v.currentTime=Math.min(v.duration, Math.max(0, \(seconds)));})();"
        case .back:
            return "history.back();"
        case .forward:
            return "history.forward();"
        case .scroll(let dy):
            return "window.scrollBy({top: \(dy), behavior: 'smooth'});"
        case .fullscreen(let on):
            if on {
                return "(function(){let s=document.getElementById('cv-fs'); "
                    + "if(!s){s=document.createElement('style'); s.id='cv-fs'; document.head.appendChild(s);} "
                    + "s.textContent='video{position:fixed!important;top:0!important;left:0!important;"
                    + "width:100vw!important;height:100vh!important;z-index:2147483647!important;"
                    + "background:#000!important} body{overflow:hidden!important}';})();"
            }
            return "(function(){const s=document.getElementById('cv-fs'); if(s) s.remove();})();"
        case .tap(let x, let y):
            return "(function(){const e=document.elementFromPoint(\(x),\(y)); if(!e) return; "
                + "['pointerdown','mousedown','pointerup','mouseup','click'].forEach(function(t){"
                + "e.dispatchEvent(new MouseEvent(t,{bubbles:true,cancelable:true,clientX:\(x),clientY:\(y)}));});})();"
        }
    }

    /// Lê o estado do player e aplica a proporção (Preencher = cover, Ajustar = contain).
    static func statusScript(fill: Bool) -> String {
        "(function(){const v=document.querySelector('video'); "
            + "if(v){v.style.objectFit='\(fill ? "cover" : "contain")';} "
            + "return JSON.stringify({t:document.title||'', c:v?(v.currentTime||0):0, "
            + "d:(v&&isFinite(v.duration))?v.duration:0, p:v?v.paused:true, h:!!v});})();"
    }
}

final class PlayerController {
    private let provider: () -> WKWebView?

    init(provider: @escaping () -> WKWebView?) {
        self.provider = provider
    }

    func send(_ command: PlayerCommand) {
        let js = command.javaScript
        DispatchQueue.main.async { [provider] in
            provider()?.evaluateJavaScript(js, completionHandler: nil)
        }
    }
}
CVEOF
mkdir -p "$(dirname "Sources/Safety/LocationSpeedProvider.swift")"
cat > "Sources/Safety/LocationSpeedProvider.swift" <<'CVEOF'
import CoreLocation

final class LocationSpeedProvider: NSObject, CLLocationManagerDelegate {
    static let shared = LocationSpeedProvider()

    private let manager = CLLocationManager()
    private var lastSpeed: Double?
    private var lastDate: Date?

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.activityType = .automotiveNavigation
        manager.pausesLocationUpdatesAutomatically = false
    }

    var isAuthorized: Bool {
        let s = manager.authorizationStatus
        return s == .authorizedWhenInUse || s == .authorizedAlways
    }

    /// Velocidade em m/s. Devolve nil se a leitura tem mais de 5 s.
    var currentSpeed: Double? {
        guard let date = lastDate, Date().timeIntervalSince(date) < 5 else { return nil }
        return lastSpeed
    }

    func requestAuthorization() {
        manager.requestWhenInUseAuthorization()
    }

    func start() {
        manager.allowsBackgroundLocationUpdates = true
        manager.startUpdatingLocation()
    }

    func stop() {
        manager.stopUpdatingLocation()
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let loc = locations.last else { return }
        lastSpeed = loc.speed
        lastDate = loc.timestamp
    }
}
CVEOF
mkdir -p "$(dirname "Sources/Safety/SpeedGate.swift")"
cat > "Sources/Safety/SpeedGate.swift" <<'CVEOF'
import Foundation

enum MotionState: Equatable {
    case stopped
    case moving
}

/// Decide se o carro está parado. Qualquer dúvida conta como "em movimento".
final class SpeedGate {
    private let stopThresholdMps: Double
    private let settleSeconds: TimeInterval
    private let now: () -> Date
    private var stillSince: Date?

    init(
        stopThresholdMps: Double = 0.8,
        settleSeconds: TimeInterval = 3,
        now: @escaping () -> Date = Date.init
    ) {
        self.stopThresholdMps = stopThresholdMps
        self.settleSeconds = settleSeconds
        self.now = now
    }

    func update(speedMps: Double?, authorized: Bool) -> MotionState {
        guard authorized, let speed = speedMps, speed >= 0, speed < stopThresholdMps else {
            stillSince = nil
            return .moving
        }
        let t = now()
        let start = stillSince ?? t
        stillSince = start
        return t.timeIntervalSince(start) >= settleSeconds ? .stopped : .moving
    }
}
CVEOF
mkdir -p "$(dirname "Sources/Web/BrowserStore.swift")"
cat > "Sources/Web/BrowserStore.swift" <<'CVEOF'
import Combine
import UIKit
import WebKit

/// Estado do navegador: abas, favoritos, ajustes e estado do player.
/// O WebView da aba atual fica na "host view" (iPhone ou janela do carro).
final class BrowserStore: ObservableObject {
    static let shared = BrowserStore()

    static let homeURL = URL(string: "https://m.youtube.com")!
    static let loginURL = URL(
        string: "https://accounts.google.com/ServiceLogin?service=youtube&continue=https%3A%2F%2Fm.youtube.com"
    )!

    private enum Keys {
        static let favorites = "favorites"
        static let fill = "fillScreen"
    }

    @Published private(set) var tabs: [BrowserTab] = []
    @Published private(set) var selectedID: UUID?
    @Published private(set) var favorites: [Favorite]
    @Published var carConnected = false
    @Published var carBlocked = true
    @Published var status = PlayerStatus.empty
    @Published var fillScreen: Bool {
        didSet { defaults.set(fillScreen, forKey: Keys.fill) }
    }

    private let defaults: UserDefaults
    private weak var host: UIView?
    private var hostInteractive = true
    private var timer: Timer?
    private(set) lazy var player = PlayerController { [weak self] in self?.current?.webView }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Keys.favorites),
           let saved = try? JSONDecoder().decode([Favorite].self, from: data) {
            favorites = saved
        } else {
            favorites = Favorite.defaults
        }
        fillScreen = defaults.object(forKey: Keys.fill) as? Bool ?? true
        newTab(url: BrowserStore.homeURL)
    }

    var current: BrowserTab? { tabs.first { $0.id == selectedID } }

    // MARK: Endereços

    static func isLoadable(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        return scheme == "http" || scheme == "https"
    }

    /// Endereço digitado vira URL. Qualquer outro texto vira busca no YouTube.
    static func resolve(_ text: String) -> URL? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        if !t.contains(" "), t.contains("."),
           let url = URL(string: t.hasPrefix("http") ? t : "https://" + t), isLoadable(url) {
            return url
        }
        var comps = URLComponents(string: "https://m.youtube.com/results")!
        comps.queryItems = [URLQueryItem(name: "search_query", value: t)]
        return comps.url
    }

    func go(_ text: String) {
        if let url = BrowserStore.resolve(text) { load(url) }
    }

    func load(_ url: URL) {
        current?.webView.load(URLRequest(url: url))
    }

    func signIn() { load(BrowserStore.loginURL) }

    // MARK: Abas

    @discardableResult
    func newTab(url: URL?, select: Bool = true) -> BrowserTab {
        let tab = BrowserTab(url: url)
        tabs.append(tab)
        if select || selectedID == nil {
            selectedID = tab.id
            attachCurrent()
        }
        return tab
    }

    func select(_ id: UUID) {
        guard tabs.contains(where: { $0.id == id }) else { return }
        selectedID = id
        attachCurrent()
    }

    func closeTab(_ id: UUID) {
        guard let i = tabs.firstIndex(where: { $0.id == id }) else { return }
        tabs[i].webView.removeFromSuperview()
        tabs.remove(at: i)
        if tabs.isEmpty {
            newTab(url: BrowserStore.homeURL)
        } else if selectedID == id {
            selectedID = tabs[min(i, tabs.count - 1)].id
            attachCurrent()
        }
    }

    // MARK: Favoritos

    func openFavorite(_ fav: Favorite) {
        if let url = URL(string: fav.url) { load(url) }
    }

    func addFavorite(title: String, url: String) {
        favorites.append(Favorite(title: title, url: url))
        saveFavorites()
    }

    func removeFavorite(_ id: UUID) {
        favorites.removeAll { $0.id == id }
        saveFavorites()
    }

    private func saveFavorites() {
        if let data = try? JSONEncoder().encode(favorites) {
            defaults.set(data, forKey: Keys.favorites)
        }
    }

    // MARK: WebView na tela

    /// Define onde o WebView da aba atual aparece. No carro, o toque é tratado pelo app.
    func setHost(_ view: UIView?, interactive: Bool) {
        host = view
        hostInteractive = interactive
        attachCurrent()
    }

    private func attachCurrent() {
        for t in tabs where t.id != selectedID { t.webView.removeFromSuperview() }
        guard let host, let wv = current?.webView else { return }
        wv.isUserInteractionEnabled = hostInteractive
        wv.removeFromSuperview()
        wv.translatesAutoresizingMaskIntoConstraints = false
        host.insertSubview(wv, at: 0)
        NSLayoutConstraint.activate([
            wv.topAnchor.constraint(equalTo: host.topAnchor),
            wv.bottomAnchor.constraint(equalTo: host.bottomAnchor),
            wv.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            wv.trailingAnchor.constraint(equalTo: host.trailingAnchor),
        ])
    }

    // MARK: Player

    /// Comando do controle remoto. Com o carro ligado, a trava de velocidade decide.
    func send(_ command: PlayerCommand) {
        if carConnected {
            CarSession.shared.handle(command)
        } else {
            player.send(command)
        }
    }

    func start() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            self?.pollStatus()
        }
    }

    private func pollStatus() {
        guard let wv = current?.webView else { return }
        wv.evaluateJavaScript(PlayerCommand.statusScript(fill: fillScreen)) { [weak self] result, _ in
            guard let json = result as? String,
                  let data = json.data(using: .utf8),
                  let st = try? JSONDecoder().decode(PlayerStatus.self, from: data) else { return }
            DispatchQueue.main.async {
                if self?.status != st { self?.status = st }
            }
        }
    }
}
CVEOF
mkdir -p "$(dirname "Sources/Web/BrowserTab.swift")"
cat > "Sources/Web/BrowserTab.swift" <<'CVEOF'
import Combine
import WebKit

/// Uma aba: um WKWebView próprio. Todas dividem os mesmos cookies (login único).
final class BrowserTab: NSObject, ObservableObject, Identifiable, WKNavigationDelegate, WKUIDelegate {
    static let userAgent =
        "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 "
        + "(KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"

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
mkdir -p "$(dirname "Sources/Web/Favorite.swift")"
cat > "Sources/Web/Favorite.swift" <<'CVEOF'
import Foundation

struct Favorite: Codable, Identifiable, Equatable {
    var id = UUID()
    var title: String
    var url: String

    static let defaults: [Favorite] = [
        Favorite(title: "YouTube", url: "https://m.youtube.com"),
        Favorite(title: "Google", url: "https://www.google.com"),
    ]
}
CVEOF
mkdir -p "$(dirname "Sources/Web/PlayerStatus.swift")"
cat > "Sources/Web/PlayerStatus.swift" <<'CVEOF'
import Foundation

struct PlayerStatus: Codable, Equatable {
    var title: String
    var current: Double
    var duration: Double
    var paused: Bool
    var hasVideo: Bool

    enum CodingKeys: String, CodingKey {
        case title = "t", current = "c", duration = "d", paused = "p", hasVideo = "h"
    }

    static let empty = PlayerStatus(title: "", current: 0, duration: 0, paused: true, hasVideo: false)

    static func format(_ seconds: Double) -> String {
        let s = Int(max(0, seconds))
        let h = s / 3600, m = (s % 3600) / 60, sec = s % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%d:%02d", m, sec)
    }
}
CVEOF
mkdir -p "$(dirname "project.yml")"
cat > "project.yml" <<'CVEOF'
name: CarVideo
options:
  bundleIdPrefix: com.carvideo
  deploymentTarget:
    iOS: "17.0"
settings:
  base:
    SWIFT_VERSION: "5.9"
    CODE_SIGN_STYLE: Automatic
    DEVELOPMENT_TEAM: ""   # o build_ipa.sh passa o Team ID
targets:
  CarVideo:
    type: application
    platform: iOS
    sources: [Sources]
    settings:
      base:
        PRODUCT_BUNDLE_IDENTIFIER: com.carvideo.carvideo
        PRODUCT_NAME: CarVideo
        TARGETED_DEVICE_FAMILY: "1"
        GENERATE_INFOPLIST_FILE: NO
    info:
      path: Sources/Info.plist
      properties:
        CFBundleDisplayName: CarVideo
        UILaunchScreen: {}
        UISupportedInterfaceOrientations: [UIInterfaceOrientationPortrait]
        UIBackgroundModes: [audio, location]
        NSLocationWhenInUseUsageDescription: "O app usa a velocidade do carro para liberar o vídeo só com o carro parado."
        UIApplicationSceneManifest:
          UIApplicationSupportsMultipleScenes: true
          UISceneConfigurations:
            CPTemplateApplicationSceneSessionRoleApplication:
              - UISceneClassName: CPTemplateApplicationScene
                UISceneConfigurationName: CarPlay
                UISceneDelegateClassName: $(PRODUCT_MODULE_NAME).CarPlaySceneDelegate
            UIWindowSceneSessionRoleApplication:
              - UISceneConfigurationName: Phone
                UISceneDelegateClassName: $(PRODUCT_MODULE_NAME).PhoneSceneDelegate
    entitlements:
      path: Sources/CarVideo.entitlements
      properties:
        com.apple.developer.carplay-maps: true
schemes:
  CarVideo:
    build:
      targets:
        CarVideo: all
CVEOF
