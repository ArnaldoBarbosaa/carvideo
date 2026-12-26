set -e
mkdir -p "$(dirname "Sources/CarPlay/CarPlaySceneDelegate.swift")"
cat > "Sources/CarPlay/CarPlaySceneDelegate.swift" <<'CVEOF'
import CarPlay
import UIKit

final class CarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate {
    private var interfaceController: CPInterfaceController?

    func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene,
        didConnect interfaceController: CPInterfaceController,
        to window: CPWindow
    ) {
        self.interfaceController = interfaceController

        let viewController = CarWebViewController()
        window.rootViewController = viewController
        BrowserStore.shared.carConnected = true
        CarSession.shared.start(viewController: viewController)

        let template = CarTemplateFactory().makeMapTemplate { command in
            CarSession.shared.handle(command)
        }
        interfaceController.setRootTemplate(template, animated: false, completion: nil)
    }

    func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene,
        didDisconnect interfaceController: CPInterfaceController,
        from window: CPWindow
    ) {
        CarSession.shared.stop()
        BrowserStore.shared.setHost(nil, interactive: true)
        BrowserStore.shared.carConnected = false
        self.interfaceController = nil
    }
}
CVEOF
mkdir -p "$(dirname "Sources/CarPlay/CarSession.swift")"
cat > "Sources/CarPlay/CarSession.swift" <<'CVEOF'
import Foundation

/// Liga a trava de velocidade, a tela do carro e os comandos do player.
final class CarSession {
    static let shared = CarSession()

    private let gate = SpeedGate()
    private let location = LocationSpeedProvider.shared
    private var timer: Timer?
    private weak var viewController: CarWebViewController?
    private(set) var isBlocked = true

    func start(viewController: CarWebViewController) {
        self.viewController = viewController
        viewController.onCommand = { [weak self] command in self?.handle(command) }
        isBlocked = true
        BrowserStore.shared.carBlocked = true
        viewController.setBlocked(true)
        location.requestAuthorization()
        location.start()
        BrowserStore.shared.start()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            self?.tick()
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        location.stop()
        BrowserStore.shared.player.send(.pause)
        BrowserStore.shared.carBlocked = true
        viewController = nil
    }

    /// Comandos do carro e do controle remoto. Com o carro em movimento, ninguém age.
    func handle(_ command: PlayerCommand) {
        guard !isBlocked else { return }
        BrowserStore.shared.player.send(command)
    }

    private func tick() {
        let state = gate.update(speedMps: location.currentSpeed, authorized: location.isAuthorized)
        isBlocked = (state == .moving)
        BrowserStore.shared.carBlocked = isBlocked
        viewController?.setBlocked(isBlocked)
        if isBlocked { BrowserStore.shared.player.send(.pause) }
    }
}
CVEOF
mkdir -p "$(dirname "Sources/CarPlay/CarTemplateFactory.swift")"
cat > "Sources/CarPlay/CarTemplateFactory.swift" <<'CVEOF'
import CarPlay
import UIKit

struct CarTemplateFactory {
    /// Os 4 botões do mapa, em ordem. (O CarPlay aceita no máximo 4.)
    static let buttonSpecs: [(symbol: String, command: PlayerCommand)] = [
        ("playpause.fill", .togglePlay),
        ("gobackward.10", .seek(seconds: -10)),
        ("goforward.10", .seek(seconds: 10)),
        ("chevron.backward", .back),
    ]

    static let forwardSymbol = "chevron.forward"

    func makeMapTemplate(onCommand: @escaping (PlayerCommand) -> Void) -> CPMapTemplate {
        let template = CPMapTemplate()
        template.mapButtons = CarTemplateFactory.buttonSpecs.map { spec in
            let button = CPMapButton { _ in onCommand(spec.command) }
            button.image = UIImage(systemName: spec.symbol)
            return button
        }
        let forward = CPBarButton(image: UIImage(systemName: CarTemplateFactory.forwardSymbol)!) { _ in
            onCommand(.forward)
        }
        template.leadingNavigationBarButtons = [forward]
        template.automaticallyHidesNavigationBar = false
        return template
    }
}
CVEOF
mkdir -p "$(dirname "Sources/UI/NavegadorView.swift")"
cat > "Sources/UI/NavegadorView.swift" <<'CVEOF'
import SwiftUI

struct NavegadorView: View {
    @ObservedObject private var store = BrowserStore.shared
    @State private var address = ""
    @State private var showTabs = false
    @State private var editing = false

    var body: some View {
        VStack(spacing: 14) {
            HStack(spacing: 12) {
                TextField("Buscar ou digitar endereço", text: $address)
                    .textFieldStyle(.roundedBorder)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.webSearch)
                    .onSubmit {
                        store.go(address)
                        address = ""
                    }
                Image(systemName: "car.fill")
                    .foregroundColor(store.carConnected ? .green : .gray)
                Button { showTabs = true } label: { Image(systemName: "square.on.square") }
            }

            favoritesCard

            if store.carConnected {
                RemoteControlView()
            } else {
                WebContainer()
                    .clipShape(RoundedRectangle(cornerRadius: 12))
            }
        }
        .padding()
        .sheet(isPresented: $showTabs) { TabsSheet() }
    }

    private var favoritesCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Favoritos").font(.headline)
                Spacer()
                Button("Entrar") { store.signIn() }
                Button(editing ? "OK" : "Editar") { editing.toggle() }
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 16) {
                    ForEach(store.favorites) { fav in
                        VStack(spacing: 4) {
                            ZStack(alignment: .topTrailing) {
                                Text(String(fav.title.prefix(1)).uppercased())
                                    .font(.title2.bold())
                                    .frame(width: 56, height: 56)
                                    .background(fav.title == "YouTube" ? Color.red : Color.gray.opacity(0.4))
                                    .clipShape(RoundedRectangle(cornerRadius: 14))
                                if editing {
                                    Button { store.removeFavorite(fav.id) } label: {
                                        Image(systemName: "minus.circle.fill").foregroundColor(.red)
                                    }
                                    .offset(x: 6, y: -6)
                                }
                            }
                            Text(fav.title).font(.caption).lineLimit(1)
                        }
                        .frame(width: 64)
                        .onTapGesture { if !editing { store.openFavorite(fav) } }
                    }
                    if editing, let cur = store.current, !cur.urlString.isEmpty {
                        Button {
                            store.addFavorite(title: cur.title, url: cur.urlString)
                        } label: {
                            VStack(spacing: 4) {
                                Image(systemName: "plus").frame(width: 56, height: 56)
                                    .background(Color.gray.opacity(0.3))
                                    .clipShape(RoundedRectangle(cornerRadius: 14))
                                Text("Adicionar").font(.caption)
                            }
                        }
                    }
                }
            }
        }
        .padding(14)
        .background(Color.white.opacity(0.08))
        .clipShape(RoundedRectangle(cornerRadius: 16))
    }
}
CVEOF
mkdir -p "$(dirname "Sources/UI/RemoteControlView.swift")"
cat > "Sources/UI/RemoteControlView.swift" <<'CVEOF'
import SwiftUI

/// Controle remoto no iPhone enquanto o vídeo roda no carro.
struct RemoteControlView: View {
    @ObservedObject private var store = BrowserStore.shared
    @State private var scrub: Double?

    var body: some View {
        let s = store.status
        VStack(spacing: 18) {
            if store.carBlocked {
                Label("Carro em movimento — vídeo travado", systemImage: "lock.fill")
                    .font(.subheadline)
                    .foregroundColor(.orange)
            }

            Text(s.title.isEmpty ? "Nenhum vídeo" : s.title)
                .font(.headline)
                .lineLimit(2)
                .multilineTextAlignment(.center)

            if s.hasVideo && s.duration > 0 {
                Slider(
                    value: Binding(get: { scrub ?? s.current }, set: { scrub = $0 }),
                    in: 0...s.duration
                ) { editing in
                    if !editing, let v = scrub {
                        store.send(.seekTo(seconds: v))
                        scrub = nil
                    }
                }
                HStack {
                    Text(PlayerStatus.format(scrub ?? s.current))
                    Spacer()
                    Text(PlayerStatus.format(s.duration))
                }
                .font(.caption.monospacedDigit())
                .foregroundColor(.secondary)
            }

            HStack(spacing: 30) {
                control("chevron.backward") { store.send(.back) }
                control("gobackward.10") { store.send(.seek(seconds: -10)) }
                control(s.paused ? "play.fill" : "pause.fill", big: true) { store.send(.togglePlay) }
                control("goforward.10") { store.send(.seek(seconds: 10)) }
                control("chevron.forward") { store.send(.forward) }
            }
            Spacer()
        }
        .padding()
        .frame(maxWidth: .infinity)
        .background(Color.white.opacity(0.06))
        .clipShape(RoundedRectangle(cornerRadius: 16))
    }

    private func control(_ symbol: String, big: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: big ? 36 : 24))
                .frame(width: big ? 64 : 44, height: big ? 64 : 44)
        }
        .disabled(store.carBlocked)
    }
}
CVEOF
mkdir -p "$(dirname "Sources/UI/RootView.swift")"
cat > "Sources/UI/RootView.swift" <<'CVEOF'
import SwiftUI

struct RootView: View {
    var body: some View {
        TabView {
            NavegadorView()
                .tabItem { Label("Navegador", systemImage: "safari.fill") }
            SettingsView()
                .tabItem { Label("Ajustes", systemImage: "gearshape.fill") }
        }
        .tint(.red)
        .preferredColorScheme(.dark)
    }
}

/// Mostra o WebView da aba atual no iPhone (só quando o carro não está conectado).
struct WebContainer: UIViewRepresentable {
    func makeUIView(context: Context) -> UIView {
        let v = UIView()
        v.backgroundColor = .black
        BrowserStore.shared.setHost(v, interactive: true)
        return v
    }

    func updateUIView(_ uiView: UIView, context: Context) {}
}
CVEOF
mkdir -p "$(dirname "Sources/UI/SettingsView.swift")"
cat > "Sources/UI/SettingsView.swift" <<'CVEOF'
import SwiftUI

struct SettingsView: View {
    @ObservedObject private var store = BrowserStore.shared

    var body: some View {
        NavigationStack {
            Form {
                Section("Geral") {
                    Picker("Proporção", selection: $store.fillScreen) {
                        Text("Preencher").tag(true)
                        Text("Ajustar").tag(false)
                    }
                }
                Section("Segurança") {
                    Text("No carro, o vídeo só libera depois de 3 s com o carro parado. "
                        + "Se o carro andar, o vídeo pausa e a tela escurece.")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
                Section("Sobre") {
                    HStack {
                        Text("Versão")
                        Spacer()
                        Text("1.0").foregroundColor(.secondary)
                    }
                }
            }
            .navigationTitle("Ajustes")
        }
    }
}
CVEOF
mkdir -p "$(dirname "Sources/UI/TabsSheet.swift")"
cat > "Sources/UI/TabsSheet.swift" <<'CVEOF'
import SwiftUI

struct TabsSheet: View {
    @ObservedObject private var store = BrowserStore.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                    ForEach(store.tabs) { tab in
                        TabCard(
                            tab: tab,
                            selected: tab.id == store.selectedID,
                            onSelect: { store.select(tab.id); dismiss() },
                            onClose: { store.closeTab(tab.id) }
                        )
                    }
                    Button {
                        store.newTab(url: BrowserStore.homeURL)
                        dismiss()
                    } label: {
                        VStack(spacing: 8) {
                            Image(systemName: "plus").font(.largeTitle)
                            Text("Nova aba")
                        }
                        .frame(maxWidth: .infinity, minHeight: 110)
                        .background(Color.white.opacity(0.08))
                        .clipShape(RoundedRectangle(cornerRadius: 14))
                    }
                }
                .padding()
            }
            .navigationTitle("Abas")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Concluído") { dismiss() }
                }
            }
        }
    }
}

private struct TabCard: View {
    @ObservedObject var tab: BrowserTab
    let selected: Bool
    let onSelect: () -> Void
    let onClose: () -> Void

    var body: some View {
        ZStack(alignment: .topTrailing) {
            VStack(alignment: .leading) {
                Spacer()
                Text(tab.title).font(.subheadline.bold()).lineLimit(2)
                Text(tab.urlString).font(.caption2).foregroundColor(.secondary).lineLimit(1)
            }
            .padding(10)
            .frame(maxWidth: .infinity, minHeight: 110, alignment: .leading)
            .background(Color.black)
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .overlay(
                RoundedRectangle(cornerRadius: 14)
                    .stroke(selected ? Color.red : Color.clear, lineWidth: 2)
            )
            .onTapGesture(perform: onSelect)

            Button(action: onClose) {
                Image(systemName: "xmark").font(.caption.bold()).padding(8)
            }
        }
    }
}
CVEOF
