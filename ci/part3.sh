set -e
mkdir -p "$(dirname "Sources/CarPlay/CarWebViewController.swift")"
cat > "Sources/CarPlay/CarWebViewController.swift" <<'CVEOF'
import Combine
import UIKit

/// Botão desenhado pelo app. O toque é resolvido pelo controller (não pelo UIKit).
final class CarControl: UIView {
    let action: () -> Void

    init(frame: CGRect, symbol: String? = nil, title: String? = nil, selected: Bool = false,
         action: @escaping () -> Void) {
        self.action = action
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = selected
            ? UIColor.systemRed.withAlphaComponent(0.75)
            : UIColor.black.withAlphaComponent(0.65)
        layer.cornerRadius = symbol != nil ? min(frame.width, frame.height) / 2 : 12
        layer.borderWidth = 1
        layer.borderColor = UIColor.white.withAlphaComponent(0.25).cgColor
        if let symbol {
            let iv = UIImageView(image: UIImage(systemName: symbol))
            iv.tintColor = .white
            iv.contentMode = .scaleAspectFit
            iv.frame = bounds.insetBy(dx: frame.width * 0.27, dy: frame.height * 0.27)
            addSubview(iv)
        } else if let title {
            let l = UILabel(frame: bounds.insetBy(dx: 14, dy: 0))
            l.text = title
            l.textColor = .white
            l.font = .systemFont(ofSize: 18, weight: .semibold)
            l.lineBreakMode = .byTruncatingTail
            addSubview(l)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) não usado") }
}

/// Tela do carro: página web, botões, menu (Favoritos e Abas), tela cheia e capa de segurança.
final class CarWebViewController: UIViewController {
    var onCommand: ((PlayerCommand) -> Void)?

    private let store = BrowserStore.shared
    private var bag = Set<AnyCancellable>()

    private let cover = UIView()
    private let coverLabel = UILabel()
    private let infoBar = UIView()
    private let titleLabel = UILabel()
    private let timeLabel = UILabel()
    private let progress = UIProgressView(progressViewStyle: .default)
    private let menuPanel = UIView()

    private var controls: [CarControl] = []
    private var isBlocked = true
    private var configured = false
    private var isFullscreen = false
    private var overlayVisible = true
    private var menuOpen = false
    private var hideTimer: Timer?
    private var lastPaused = true
    private var lastSize = CGSize.zero

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        store.setHost(view, interactive: false)

        menuPanel.backgroundColor = UIColor.black.withAlphaComponent(0.88)
        menuPanel.layer.cornerRadius = 20
        menuPanel.isHidden = true
        view.addSubview(menuPanel)

        infoBar.backgroundColor = UIColor.black.withAlphaComponent(0.65)
        infoBar.isHidden = true
        titleLabel.textColor = .white
        titleLabel.font = .boldSystemFont(ofSize: 20)
        timeLabel.textColor = .white
        timeLabel.font = .monospacedDigitSystemFont(ofSize: 16, weight: .regular)
        timeLabel.textAlignment = .right
        progress.progressTintColor = .systemRed
        progress.trackTintColor = UIColor.white.withAlphaComponent(0.3)
        [titleLabel, progress, timeLabel].forEach { infoBar.addSubview($0) }
        view.addSubview(infoBar)

        cover.backgroundColor = .black
        coverLabel.text = "Pare o carro para assistir"
        coverLabel.textColor = .white
        coverLabel.font = .boldSystemFont(ofSize: 28)
        coverLabel.textAlignment = .center
        coverLabel.numberOfLines = 0
        cover.addSubview(coverLabel)
        view.addSubview(cover)

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        view.addGestureRecognizer(tap)
        view.addGestureRecognizer(pan)

        store.$status
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.apply(status: $0) }
            .store(in: &bag)
        store.$tabs.dropFirst().receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refreshMenu() }.store(in: &bag)
        store.$selectedID.dropFirst().receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refreshMenu() }.store(in: &bag)
        store.$favorites.dropFirst().receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refreshMenu() }.store(in: &bag)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let w = view.bounds.width, h = view.bounds.height
        cover.frame = view.bounds
        coverLabel.frame = cover.bounds.insetBy(dx: 24, dy: 0)
        infoBar.frame = CGRect(x: 0, y: h - 96, width: w, height: 96)
        titleLabel.frame = CGRect(x: 16, y: 8, width: w - 32, height: 28)
        progress.frame = CGRect(x: 16, y: 48, width: w - 32, height: 6)
        timeLabel.frame = CGRect(x: 16, y: 58, width: w - 32, height: 28)
        if view.bounds.size != lastSize {
            lastSize = view.bounds.size
            rebuildControls()
        }
    }

    // MARK: Estado

    func setBlocked(_ blocked: Bool) {
        loadViewIfNeeded()
        if configured && blocked == isBlocked { return }
        configured = true
        isBlocked = blocked
        cover.isHidden = !blocked
        if blocked { menuOpen = false }
        rebuildControls()
        scheduleHide()
    }

    private func apply(status: PlayerStatus) {
        titleLabel.text = status.title
        progress.progress = status.duration > 0 ? Float(status.current / status.duration) : 0
        timeLabel.text = "\(PlayerStatus.format(status.current)) / \(PlayerStatus.format(status.duration))"
        if status.paused != lastPaused {
            lastPaused = status.paused
            if isFullscreen { rebuildControls() }
        }
    }

    private func refreshMenu() {
        if menuOpen { rebuildControls() }
    }

    private func setFullscreen(_ on: Bool) {
        isFullscreen = on
        overlayVisible = true
        onCommand?(.fullscreen(on))
        rebuildControls()
        scheduleHide()
    }

    private func scheduleHide() {
        hideTimer?.invalidate()
        guard isFullscreen, overlayVisible, !menuOpen, !isBlocked else { return }
        hideTimer = Timer.scheduledTimer(withTimeInterval: 4, repeats: false) { [weak self] _ in
            self?.overlayVisible = false
            self?.rebuildControls()
        }
    }

    // MARK: Botões

    private func rebuildControls() {
        controls.forEach { $0.removeFromSuperview() }
        controls.removeAll()
        menuPanel.isHidden = true
        menuPanel.subviews.forEach { $0.removeFromSuperview() }
        infoBar.isHidden = true
        if !isBlocked {
            if menuOpen {
                buildMenu()
            } else if isFullscreen {
                if overlayVisible { buildFullscreenControls() }
            } else {
                buildBrowseControls()
            }
        }
        controls.forEach { view.addSubview($0) }
        view.bringSubviewToFront(cover)
    }

    private func button(_ symbol: String, x: CGFloat, y: CGFloat, size: CGFloat = 56,
                        action: @escaping () -> Void) {
        controls.append(CarControl(frame: CGRect(x: x, y: y, width: size, height: size),
                                   symbol: symbol, action: action))
    }

    private func buildBrowseControls() {
        let w = view.bounds.width, h = view.bounds.height
        let s: CGFloat = 56, m: CGFloat = 16
        button("line.3.horizontal", x: m, y: m) { [weak self] in
            self?.menuOpen = true
            self?.rebuildControls()
        }
        button("chevron.backward", x: w - 2 * s - m - 10, y: m) { [weak self] in self?.onCommand?(.back) }
        button("chevron.forward", x: w - s - m, y: m) { [weak self] in self?.onCommand?(.forward) }
        let x = w - s - m, cy = h / 2
        button("chevron.up", x: x, y: cy - s * 1.5 - 10) { [weak self] in self?.onCommand?(.scroll(dy: -350)) }
        button("chevron.down", x: x, y: cy - s / 2) { [weak self] in self?.onCommand?(.scroll(dy: 350)) }
        button("arrow.up.left.and.arrow.down.right", x: x, y: cy + s / 2 + 10) { [weak self] in
            self?.setFullscreen(true)
        }
    }

    private func buildFullscreenControls() {
        let w = view.bounds.width, h = view.bounds.height
        let s: CGFloat = 56, m: CGFloat = 16
        infoBar.isHidden = false
        button("arrow.down.right.and.arrow.up.left", x: w - s - m, y: m) { [weak self] in
            self?.setFullscreen(false)
        }
        let x = w - s - m, cy = (h - 96) / 2
        button("gobackward.10", x: x, y: cy - s * 1.5 - 10) { [weak self] in self?.onCommand?(.seek(seconds: -10)) }
        button(lastPaused ? "play.fill" : "pause.fill", x: x, y: cy - s / 2) { [weak self] in
            self?.onCommand?(.togglePlay)
        }
        button("goforward.10", x: x, y: cy + s / 2 + 10) { [weak self] in self?.onCommand?(.seek(seconds: 10)) }
    }

    private func buildMenu() {
        let panel = view.bounds.insetBy(dx: 40, dy: 24)
        menuPanel.frame = panel
        menuPanel.isHidden = false

        func heading(_ text: String, y: CGFloat) {
            let l = UILabel(frame: CGRect(x: 20, y: y, width: 240, height: 28))
            l.text = text
            l.textColor = .white
            l.font = .boldSystemFont(ofSize: 22)
            menuPanel.addSubview(l)
        }
        func control(_ title: String, frame: CGRect, selected: Bool = false, action: @escaping () -> Void) {
            controls.append(CarControl(frame: frame.offsetBy(dx: panel.minX, dy: panel.minY),
                                       title: title, selected: selected, action: action))
        }

        heading("Favoritos", y: 14)
        let cols: CGFloat = 3, gap: CGFloat = 12
        let itemW = (panel.width - 40 - gap * (cols - 1)) / cols
        for (i, fav) in store.favorites.prefix(6).enumerated() {
            let col = CGFloat(i % Int(cols)), row = CGFloat(i / Int(cols))
            let frame = CGRect(x: 20 + col * (itemW + gap), y: 48 + row * 60, width: itemW, height: 48)
            control(fav.title, frame: frame) { [weak self] in
                self?.store.openFavorite(fav)
                self?.closeMenu()
            }
        }
        let rows = CGFloat((min(store.favorites.count, 6) + 2) / 3)
        let tabsY = 48 + rows * 60 + 8
        heading("Abas", y: tabsY)
        control("+ Nova aba", frame: CGRect(x: panel.width - 20 - 180, y: tabsY - 4, width: 180, height: 36)) {
            [weak self] in
            self?.store.newTab(url: BrowserStore.homeURL)
            self?.closeMenu()
        }
        for (i, tab) in store.tabs.prefix(3).enumerated() {
            let selected = tab.id == store.selectedID
            let frame = CGRect(x: 20, y: tabsY + 38 + CGFloat(i) * 52, width: panel.width - 40, height: 44)
            control((selected ? "● " : "") + tab.title, frame: frame, selected: selected) { [weak self] in
                self?.store.select(tab.id)
                self?.closeMenu()
            }
        }
        controls.append(CarControl(
            frame: CGRect(x: panel.maxX - 56 - 12, y: panel.minY + 8, width: 40, height: 40),
            symbol: "xmark", action: { [weak self] in self?.closeMenu() }
        ))
    }

    private func closeMenu() {
        menuOpen = false
        rebuildControls()
    }

    // MARK: Toques

    @objc private func handleTap(_ g: UITapGestureRecognizer) {
        guard !isBlocked else { return }
        let p = g.location(in: view)
        if let c = controls.reversed().first(where: { $0.frame.contains(p) }) {
            c.action()
            if isFullscreen { scheduleHide() }
            return
        }
        if menuOpen {
            closeMenu()
        } else if isFullscreen {
            overlayVisible.toggle()
            rebuildControls()
            scheduleHide()
        } else {
            onCommand?(.tap(x: Double(p.x), y: Double(p.y)))
        }
    }

    @objc private func handlePan(_ g: UIPanGestureRecognizer) {
        guard !isBlocked, !isFullscreen, !menuOpen,
              let sv = store.current?.webView.scrollView else { return }
        let t = g.translation(in: view)
        g.setTranslation(.zero, in: view)
        let minY = -sv.adjustedContentInset.top
        let maxY = max(minY, sv.contentSize.height - sv.bounds.height + sv.adjustedContentInset.bottom)
        let y = min(max(sv.contentOffset.y - t.y, minY), maxY)
        sv.setContentOffset(CGPoint(x: sv.contentOffset.x, y: y), animated: false)
    }
}
CVEOF
