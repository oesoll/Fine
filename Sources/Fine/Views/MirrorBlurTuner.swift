import AppKit
import QuartzCore
import SwiftUI

/// 사이드바 밑 거울(배경 확장)을 흐리고 상의 색을 낮추는 자기 블러 판. 사이드바에는 자기 색 판이 없다 — 회색·검정
/// 판을 덮으니 상의 검은 부분까지 들떠 사이드바가 제 색을 가진 판처럼 부자연스러웠다(SEOL 11/12).
///
/// 시스템 거울의 블러 레이어를 직접 고쳐 쓰지 않는다: SwiftUI가 갱신할 때마다 시스템이 제 값으로 되돌리고 우리가
/// 1초마다 다시 덮어써서, 0.1초 선명했다가 안개가 되는 깜빡임이 났다(11/12). 대신 이 판이 밑에 비친 것을 받아(백드롭)
/// 가변 블러 → 채도 → 밝기(곱)를 건다. 왼쪽 끝이 가장 흐리고 경계로 갈수록 완만하게 선명해져 `sharpEdge`배가 된다.
///
/// 그 위에 사이드바의 기본 회색을 "밝은 쪽 택하기"(lighten)로 얹는다: 비치는 게 있으면 상이 보이고(자기 색을 살리지
/// 않는다), 비치는 게 없으면 기본 회색으로 돌아간다(SEOL 11/12 분석, 음악 앱 실측: 어두운 곳은 회색 (35,38,41), 전구
/// 불빛 158은 사이드바에서 76 — 상의 밝기 약 ×0.5와 회색 중 밝은 쪽). 백드롭은 비공개 클래스라, 없으면 시스템 블러만 남는다.
struct MirrorBlurTuner: NSViewRepresentable {
    var radius: Double
    var sharpEdge: Double
    var saturation: Double
    var brightness: Double
    /// 사이드바 기본 회색의 밝기 배율(1 = 음악 앱 회색 #252A2E).
    var base: Double

    func makeNSView(context: Context) -> MirrorBlurView { MirrorBlurView() }
    func updateNSView(_ view: MirrorBlurView, context: Context) {
        view.configure(radius: radius, sharpEdge: sharpEdge, saturation: saturation, brightness: brightness, base: base)
    }
}

final class MirrorBlurView: NSView {
    private var backdrop: CALayer?
    private(set) var usesSystemMaterial = false
    private let baseLayer = CALayer()
    private var settings = (radius: 0.0, sharpEdge: 0.0, saturation: 1.0, brightness: 1.0, base: 1.0)
    private var mapWidth = 0

    override convenience init(frame: NSRect) {
        self.init(frame: frame, systemMaterialOnly: false)
    }

    init(frame: NSRect, systemMaterialOnly: Bool) {
        super.init(frame: frame)
        wantsLayer = true
        guard !systemMaterialOnly,
              let type = NSClassFromString("CABackdropLayer") as? CALayer.Type,
              NSClassFromString("CAFilter") != nil else {
            installSystemMaterial()
            return
        }
        let mirror = type.init()
        mirror.anchorPoint = .zero
        layer?.addSublayer(mirror)
        backdrop = mirror
        baseLayer.anchorPoint = .zero
        baseLayer.compositingFilter = "lightenBlendMode"
        self.layer?.addSublayer(baseLayer)
        setAccessibilityElement(false)
    }

    // Keep text readable even when an OS update removes the optional custom blur.
    private func installSystemMaterial() {
        guard !usesSystemMaterial else { return }
        usesSystemMaterial = true
        backdrop?.removeFromSuperlayer()
        backdrop = nil
        baseLayer.removeFromSuperlayer()
        let material = NSVisualEffectView(frame: bounds)
        material.material = .sidebar
        material.blendingMode = .withinWindow
        material.state = .active
        material.autoresizingMask = [.width, .height]
        addSubview(material)
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("not supported") }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func configure(radius: Double, sharpEdge: Double, saturation: Double, brightness: Double, base: Double) {
        guard !usesSystemMaterial else { return }
        func bounded(_ number: Double, _ maximum: Double, fallback: Double) -> Double {
            number.isFinite ? min(max(0, number), maximum) : fallback
        }
        let next = (bounded(radius, 128, fallback: 16), bounded(sharpEdge, 1, fallback: 0),
                    bounded(saturation, 4, fallback: 1), bounded(brightness, 1, fallback: 0.5),
                    bounded(base, 8, fallback: 0))
        guard next != settings else { return }
        settings = next
        mapWidth = 0
        needsLayout = true
    }

    override func layout() {
        super.layout()
        guard let backdrop else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        backdrop.frame = bounds
        baseLayer.frame = bounds
        let b = settings.base
        baseLayer.backgroundColor = CGColor(srgbRed: min(1, 37 / 255 * b), green: min(1, 42 / 255 * b),
                                            blue: min(1, 46 / 255 * b), alpha: 1)
        let width = max(1, Int(bounds.width.rounded()))
        if width != mapWidth {
            mapWidth = width
            guard let blur = Self.variableBlur(settings.radius, map: rampImage(width: width)) else {
                installSystemMaterial()
                return
            }
            backdrop.filters = [blur,
                                settings.saturation != 1 ? Self.filter("colorSaturate", ["inputAmount": settings.saturation]) : nil,
                                settings.brightness != 1 ? Self.multiply(settings.brightness) : nil].compactMap { $0 }
        }
    }

    /// 블러 세기 지도: 왼쪽 끝 1 → 오른쪽 경계 sharpEdge(완만한 직선). 가변 블러는 알파를 세기로 읽는다 — 알파 전용
    /// 회색 이미지는 만들어지지 않아(nil) 조정이 통째로 빠진 적이 있다(11/12). 늘 만들어지는 RGBA로 쓴다.
    private func rampImage(width: Int) -> CGImage? {
        var pixels = [UInt8](repeating: 0, count: width * 4)
        for x in 0..<width {
            let t = Double(x) / Double(max(1, width - 1))
            let a = UInt8(clamping: Int((1 - t * (1 - settings.sharpEdge)) * 255))
            for c in 0..<4 { pixels[x * 4 + c] = a }
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(width: width, height: 1, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    private static func filter(_ type: String, _ values: [String: Any]) -> NSObject? {
        guard let kind = NSClassFromString("CAFilter") as? NSObject.Type else { return nil }
        let make = NSSelectorFromString("filterWithType:")
        guard kind.responds(to: make),
              let filter = kind.perform(make, with: type)?.takeUnretainedValue() as? NSObject else { return nil }
        values.forEach { filter.setValue($0.value, forKey: $0.key) }
        return filter
    }

    private static func variableBlur(_ radius: Double, map: CGImage?) -> NSObject? {
        if let map, let effect = filter("variableBlur", ["inputRadius": radius, "inputMaskImage": map, "inputNormalizeEdges": true]) {
            return effect
        }
        return filter("gaussianBlur", ["inputRadius": radius])
    }

    /// 상의 색에 곱한다. 아주 약간 차갑게(파랑 쪽을 덜 낮춘다) — 음악 앱 사이드바의 푸른 기.
    private static func multiply(_ amount: Double) -> NSObject? {
        let k = max(0, min(1, amount))
        return filter("multiplyColor", ["inputColor": CGColor(srgbRed: k, green: min(1, k * 1.03), blue: min(1, k * 1.08), alpha: 1)])
    }
}
