import AppKit
import SwiftUI

/// Arc's shortcut smiley uses the Preferences 100×100 Lottie asset as a
/// 50×50 accent-color mask. It plays once (unless Reduce Motion is enabled),
/// then resets to frame 0 when removed from its window.
/// This bounded native renderer implements only that asset's path/transform
/// subset; every path, keyframe, and easing handle is read from the original JSON.
struct CrackShortcutSmiley: NSViewRepresentable {
    func makeNSView(context: Context) -> ShortcutSmileyView {
        ShortcutSmileyView(reduceMotion: context.environment.accessibilityReduceMotion)
    }
    func updateNSView(_ view: ShortcutSmileyView, context: Context) { view.needsDisplay = true }
}

@MainActor
final class ShortcutSmileyView: NSView {
    private let asset: ShortcutSmileyAsset?
    private var timer: Timer?
    private let start = CACurrentMediaTime()
    private var frameNumber = 0.0
    override var isFlipped: Bool { true }

    init(reduceMotion: Bool) {
        asset = Bundle.main.url(forResource: "shortcut-smiley", withExtension: "json", subdirectory: "CrackAssets")
            .flatMap { try? ShortcutSmileyAsset(url: $0) }
        super.init(frame: NSRect(x: 0, y: 0, width: 50, height: 50))
        if !reduceMotion, let asset {
            let timer = Timer(timeInterval: 1 / asset.frameRate, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.frameNumber = min(asset.endFrame, (CACurrentMediaTime() - self.start) * asset.frameRate)
                    self.needsDisplay = true
                    if self.frameNumber >= asset.endFrame { self.timer?.invalidate(); self.timer = nil }
                }
            }
            self.timer = timer
            RunLoop.main.add(timer, forMode: .common)
        }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { timer?.invalidate(); timer = nil; frameNumber = 0; needsDisplay = true }
    }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
        guard let asset, let context = NSGraphicsContext.current?.cgContext else { return }
        asset.draw(frame: frameNumber, in: context, bounds: bounds, color: NSColor.controlAccentColor.cgColor)
    }
    deinit { timer?.invalidate() }
}

struct ShortcutSmileyAsset {
    typealias Object = [String: Any]
    let layers: [Object]
    let frameRate: Double
    let endFrame: Double
    let width: Double
    let height: Double

    init(url: URL) throws {
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? Object ?? [:]
        layers = json["layers"] as? [Object] ?? []
        frameRate = json["fr"] as? Double ?? 30
        endFrame = json["op"] as? Double ?? 150
        width = json["w"] as? Double ?? 100
        height = json["h"] as? Double ?? 100
    }

    func draw(frame: Double, in context: CGContext, bounds: CGRect, color: CGColor) {
        let scale = min(bounds.width / width, bounds.height / height)
        context.saveGState()
        context.translateBy(x: bounds.midX - width * scale / 2, y: bounds.midY - height * scale / 2)
        context.scaleBy(x: scale, y: scale)
        for layer in layers.reversed() {
            context.saveGState()
            var ancestry = [layer]
            var current = layer
            while let parentID = current["parent"] as? Int,
                  let parent = layers.first(where: { $0["ind"] as? Int == parentID }) {
                ancestry.append(parent); current = parent
            }
            for entry in ancestry.reversed() { context.concatenate(transform(entry["ks"] as? Object ?? [:], frame: frame)) }
            for group in layer["shapes"] as? [Object] ?? [] {
                let items = group["it"] as? [Object] ?? []
                guard let shape = items.first(where: { $0["ty"] as? String == "sh" }),
                      let path = path(shape["ks"] as? Object ?? [:], frame: frame) else { continue }
                context.saveGState()
                if let groupTransform = items.first(where: { $0["ty"] as? String == "tr" }) {
                    context.concatenate(transform(groupTransform, frame: frame))
                }
                if items.contains(where: { $0["ty"] as? String == "fl" }) {
                    context.setFillColor(color); context.addPath(path); context.fillPath()
                }
                if let stroke = items.first(where: { $0["ty"] as? String == "st" }) {
                    context.setStrokeColor(color)
                    context.setLineWidth(value(stroke["w"] as? Object ?? [:], frame: frame)[0])
                    context.setLineCap(stroke["lc"] as? Int == 2 ? .round : .butt)
                    context.setLineJoin(.miter)
                    context.setMiterLimit(stroke["ml"] as? Double ?? 4)
                    context.addPath(path); context.strokePath()
                }
                context.restoreGState()
            }
            context.restoreGState()
        }
        context.restoreGState()
    }

    private func transform(_ item: Object, frame: Double) -> CGAffineTransform {
        let position = item["p"] as? Object ?? [:]
        let p = position["s"] as? Bool == true
            ? [value(position["x"] as? Object ?? [:], frame: frame)[0], value(position["y"] as? Object ?? [:], frame: frame)[0]]
            : value(position, frame: frame, fallback: [0, 0])
        let a = value(item["a"] as? Object ?? [:], frame: frame, fallback: [0, 0])
        let s = value(item["s"] as? Object ?? [:], frame: frame, fallback: [100, 100])
        let r = value(item["r"] as? Object ?? [:], frame: frame)[0]
        return CGAffineTransform(translationX: p[0], y: p[1])
            .rotated(by: r * .pi / 180).scaledBy(x: s[0] / 100, y: s[1] / 100)
            .translatedBy(x: -a[0], y: -a[1])
    }

    private func segment(_ keys: [Object], frame: Double) -> (Object, Object, Double) {
        guard let first = keys.first, let last = keys.last else { return ([:], [:], 0) }
        if frame <= first["t"] as? Double ?? 0 { return (first, first, 0) }
        for index in 0..<max(0, keys.count - 1) {
            let a = keys[index], b = keys[index + 1]
            let start = a["t"] as? Double ?? 0, end = b["t"] as? Double ?? 0
            if frame < end { return (a, b, (frame - start) / (end - start)) }
        }
        return (last, last, 0)
    }

    private func ease(_ key: Object, progress: Double, component: Int = 0) -> Double {
        func control(_ side: String, _ axis: String, fallback: Double) -> Double {
            let raw = (key[side] as? Object)?[axis]
            if let array = raw as? [Double], !array.isEmpty { return array[min(component, array.count - 1)] }
            return raw as? Double ?? fallback
        }
        let x1 = control("o", "x", fallback: 0), y1 = control("o", "y", fallback: 0)
        let x2 = control("i", "x", fallback: 1), y2 = control("i", "y", fallback: 1)
        func cubic(_ t: Double, _ a: Double, _ b: Double) -> Double {
            let inverse = 1 - t
            return 3 * inverse * inverse * t * a + 3 * inverse * t * t * b + t * t * t
        }
        var low = 0.0, high = 1.0
        for _ in 0..<24 { let t = (low + high) / 2; if cubic(t, x1, x2) < progress { low = t } else { high = t } }
        return cubic((low + high) / 2, y1, y2)
    }

    private func value(_ property: Object, frame: Double, fallback: [Double] = [0]) -> [Double] {
        guard property["a"] as? Int == 1, let keys = property["k"] as? [Object] else {
            return (property["k"] as? [Double]) ?? (property["k"] as? Double).map { [$0] } ?? fallback
        }
        let (first, last, progress) = segment(keys, frame: frame)
        let a = first["s"] as? [Double] ?? fallback, b = last["s"] as? [Double] ?? a
        return a.indices.map { a[$0] + (b[$0] - a[$0]) * ease(first, progress: progress, component: $0) }
    }

    private func path(_ property: Object, frame: Double) -> CGPath? {
        var a = property["k"] as? Object ?? [:], b = a, progress = 0.0
        if let keys = property["k"] as? [Object] {
            let segment = segment(keys, frame: frame)
            a = (segment.0["s"] as? [Object])?.first ?? [:]
            b = (segment.1["s"] as? [Object])?.first ?? a
            progress = ease(segment.0, progress: segment.2)
        }
        func points(_ name: String) -> [CGPoint] {
            let first = a[name] as? [[Double]] ?? [], last = b[name] as? [[Double]] ?? first
            return first.indices.map { CGPoint(x: first[$0][0] + (last[$0][0] - first[$0][0]) * progress,
                                               y: first[$0][1] + (last[$0][1] - first[$0][1]) * progress) }
        }
        let vertices = points("v"), incoming = points("i"), outgoing = points("o")
        guard let first = vertices.first else { return nil }
        let path = CGMutablePath(); path.move(to: first)
        for i in 1..<vertices.count {
            path.addCurve(to: vertices[i], control1: CGPoint(x: vertices[i - 1].x + outgoing[i - 1].x, y: vertices[i - 1].y + outgoing[i - 1].y),
                          control2: CGPoint(x: vertices[i].x + incoming[i].x, y: vertices[i].y + incoming[i].y))
        }
        if a["c"] as? Bool == true, let last = vertices.last {
            let index = vertices.count - 1
            path.addCurve(to: first,
                          control1: CGPoint(x: last.x + outgoing[index].x, y: last.y + outgoing[index].y),
                          control2: CGPoint(x: first.x + incoming[0].x, y: first.y + incoming[0].y))
            path.closeSubpath()
        }
        return path
    }
}
