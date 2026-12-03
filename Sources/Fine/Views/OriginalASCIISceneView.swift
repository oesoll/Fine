import AppKit
import SwiftUI
import WebKit

/// The original ascii.rest artwork and canvas renderer, loaded entirely from the bundle.
struct OriginalASCIISceneView: NSViewRepresentable {
    var scene: ASCIIScene = .mistyForest
    var reduceMotion: Bool
    /// 왼쪽에서부터 이 폭(pt)만큼 장면을 흐린다 — 반투명한 사이드바 밑.
    var blurBand: CGFloat = 0
    var onPresented: ((ASCIIScene) -> Void)? = nil

    func makeNSView(context: Context) -> OriginalASCIISceneNSView {
        OriginalASCIISceneNSView(frame: .zero, scene: scene)
    }

    func updateNSView(_ view: OriginalASCIISceneNSView, context: Context) {
        view.reduceMotion = reduceMotion
        view.onPresented = onPresented
        view.blurBand = blurBand
        view.setScene(scene)
        view.updatePlayback()
    }

    static func dismantleNSView(_ view: OriginalASCIISceneNSView, coordinator: ()) {
        view.stop()
    }
}

final class OriginalASCIISceneNSView: NSView, WKNavigationDelegate {
    static let resourceURL = Bundle.module.url(forResource: "scene", withExtension: "html", subdirectory: "Scenes")
    let webView: WKWebView
    var reduceMotion = false
    var onPresented: ((ASCIIScene) -> Void)?
    private(set) var isReady = false
    private(set) var scene: ASCIIScene
    private var presentedScene: ASCIIScene?
    private var observers: [NSObjectProtocol] = []
    private var playing: Bool?
    var blurBand: CGFloat = 0 {
        didSet { if oldValue != blurBand { applyBlurBand() } }
    }

    init(frame: NSRect, scene: ASCIIScene = .mistyForest) {
        self.scene = scene
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        webView = WKWebView(frame: frame, configuration: configuration)
        super.init(frame: frame)
        webView.navigationDelegate = self
        webView.setValue(false, forKey: "drawsBackground")
        webView.frame = bounds
        webView.autoresizingMask = [.width, .height]
        addSubview(webView)
        setAccessibilityElement(false)
        for name in [NSWindow.didChangeOcclusionStateNotification, NSWindow.didMiniaturizeNotification,
                     NSWindow.didDeminiaturizeNotification, Notification.Name.NSProcessInfoPowerStateDidChange] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.updatePlayback()
            })
        }
        if let url = Self.resourceURL {
            var components = URLComponents(url: url, resolvingAgainstBaseURL: false)!
            components.fragment = scene.rawValue
            webView.loadFileURL(components.url!, allowingReadAccessTo: url.deletingLastPathComponent())
        }
    }

    required init?(coder: NSCoder) { fatalError("not supported") }
    deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updatePlayback()
    }

    override func layout() {
        super.layout()
        updatePlayback()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        isReady = true
        playing = nil
        sendScene(animated: false)
        applyBlurBand()
        updatePlayback()
    }

    private func applyBlurBand() {
        guard isReady else { return }
        let width = max(0, Int(blurBand.rounded()))
        let script = "document.getElementById('sidebar-blur').style.width = '\(width)px'"
        webView.evaluateJavaScript(script, completionHandler: nil)
    }

    func setScene(_ next: ASCIIScene) {
        guard next != scene else {
            if presentedScene == next {
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.scene == next else { return }
                    self.onPresented?(next)
                }
            }
            return
        }
        scene = next
        if isReady { sendScene(animated: !reduceMotion) }
    }

    private func sendScene(animated: Bool) {
        let target = scene
        webView.evaluateJavaScript("window.fineScene.setScene('\(target.rawValue)', \(animated))") { [weak self] _, error in
            guard let self, error == nil, self.scene == target else { return }
            self.presentedScene = target
            self.onPresented?(target)
        }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        isReady = false
        presentedScene = nil
        playing = nil
        webView.reload()
    }

    static func shouldAnimate(visible: Bool, reduceMotion: Bool, lowPower: Bool) -> Bool {
        visible && !reduceMotion && !lowPower
    }

    func updatePlayback() {
        guard isReady else { return }
        let visible = window.map { $0.isVisible && !$0.isMiniaturized && $0.occlusionState.contains(.visible) } ?? false
        let next = Self.shouldAnimate(visible: visible && !isHiddenOrHasHiddenAncestor,
                                      reduceMotion: reduceMotion,
                                      lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled)
        guard next != playing else { return }
        playing = next
        webView.evaluateJavaScript("window.fineScene.setPlaying(\(next ? "true" : "false"))", completionHandler: nil)
    }

    func stop() {
        webView.evaluateJavaScript("window.fineScene?.setPlaying(false)", completionHandler: nil)
        webView.stopLoading()
        playing = false
    }
}
