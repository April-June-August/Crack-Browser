import SwiftUI

/// The three original SpaceStyleEditor Lottie assets contain static Bezier
/// fill paths with animated layer rotation/scale. Render that exact subset,
/// including temporal cubic easing, without rasterizing the source vectors.
struct CrackAppearanceIcon: View {
    let name: String
    @State private var began = Date.distantPast
    @State private var running = false
    private var animation: CrackAppearanceAnimation? { CrackAppearanceAnimation.animations[name] }
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 60, paused: !running)) { clock in
            Canvas { context, size in
                guard let animation else { return }
                let frame = running ? min(animation.end, clock.date.timeIntervalSince(began) * animation.rate) : 0
                context.scaleBy(x: size.width / animation.width, y: size.height / animation.height)
                for layer in animation.layers.reversed() {
                    var ctx = context
                    let transform = layer.transform
                    let position = transform.value("p", frame, fallback: [0, 0])
                    let anchor = transform.value("a", frame, fallback: [0, 0])
                    let scale = transform.value("s", frame, fallback: [100, 100])
                    ctx.translateBy(x: position[0], y: position[1])
                    ctx.rotate(by: .degrees(transform.value("r", frame, fallback: [0])[0]))
                    ctx.scaleBy(x: scale[0] / 100, y: scale[1] / 100)
                    ctx.translateBy(x: -anchor[0], y: -anchor[1])
                    ctx.opacity = transform.value("o", frame, fallback: [100])[0] / 100
                    for path in layer.paths { ctx.fill(path, with: .foreground) }
                }
            }
        }
        .onHover { hover in
            if hover {
                began = .now; running = true
                let generation = began
                DispatchQueue.main.asyncAfter(deadline: .now() + (animation.map { $0.end / $0.rate } ?? 1.5)) {
                    if began == generation { running = false }
                }
            } else { running = false }
        }
        .accessibilityHidden(true)
    }
}

private struct CrackAppearanceAnimation {
    struct Layer { var paths: [Path]; var transform: [String: Any] }
    var width: Double; var height: Double; var rate: Double; var end: Double
    var layers: [Layer]
    static let animations: [String: Self] = {
        var result: [String: Self] = [:]
        for name in ["automatic", "sun", "moon"] {
            let url = CrackIconResources.root.appendingPathComponent("ARC_SpaceStyleEditor.bundle/Contents/Resources/\(name).json")
            guard let data = try? Data(contentsOf: url), let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let source = root["layers"] as? [[String: Any]] else { continue }
            var layers: [Layer] = []
            for layer in source {
                guard let transform = layer["ks"] as? [String: Any], let groups = layer["shapes"] as? [[String: Any]] else { continue }
                var paths: [Path] = []
                for group in groups {
                    guard let items = group["it"] as? [[String: Any]], items.contains(where: { $0["ty"] as? String == "fl" }) else { continue }
                    let groupTransform = items.first { $0["ty"] as? String == "tr" } ?? [:]
                    let p = groupTransform.value("p", 0, fallback: [0, 0])
                    let a = groupTransform.value("a", 0, fallback: [0, 0])
                    let s = groupTransform.value("s", 0, fallback: [100, 100])
                    let r = groupTransform.value("r", 0, fallback: [0])[0] * .pi / 180
                    let t = CGAffineTransform(translationX: p[0], y: p[1]).rotated(by: r).scaledBy(x: s[0] / 100, y: s[1] / 100).translatedBy(x: -a[0], y: -a[1])
                    for item in items where item["ty"] as? String == "sh" {
                        guard let ks = item["ks"] as? [String: Any], let shape = ks["k"] as? [String: Any],
                              let v = shape["v"] as? [[Double]], let i = shape["i"] as? [[Double]], let o = shape["o"] as? [[Double]],
                              !v.isEmpty, v.count == i.count, v.count == o.count else { continue }
                        var path = Path()
                        path.move(to: CGPoint(x: v[0][0], y: v[0][1]))
                        let closed = shape["c"] as? Bool == true
                        for step in 1..<(v.count + (closed ? 1 : 0)) {
                            let prev = step - 1, next = step % v.count
                            path.addCurve(to: CGPoint(x: v[next][0], y: v[next][1]),
                                control1: CGPoint(x: v[prev][0] + o[prev][0], y: v[prev][1] + o[prev][1]),
                                control2: CGPoint(x: v[next][0] + i[next][0], y: v[next][1] + i[next][1]))
                        }
                        if closed { path.closeSubpath() }
                        paths.append(path.applying(t))
                    }
                }
                layers.append(Layer(paths: paths, transform: transform))
            }
            result[name] = Self(width: root["w"] as? Double ?? 500, height: root["h"] as? Double ?? 500,
                                rate: root["fr"] as? Double ?? 60, end: root["op"] as? Double ?? 90, layers: layers)
        }
        return result
    }()
}

private extension Dictionary where Key == String, Value == Any {
    func value(_ key: String, _ frame: Double, fallback: [Double]) -> [Double] {
        guard let property = self[key] as? [String: Any] else { return fallback }
        if property["a"] as? Int != 1 {
            if let vector = property["k"] as? [Double] { return vector }
            if let scalar = property["k"] as? Double { return [scalar] }
            return fallback
        }
        guard let keys = property["k"] as? [[String: Any]], let first = keys.first,
              let firstValue = first["s"] as? [Double] else { return fallback }
        if frame <= first["t"] as? Double ?? 0 { return firstValue }
        for index in 0..<Swift.max(0, keys.count - 1) {
            let current = keys[index], next = keys[index + 1]
            let start = current["t"] as? Double ?? 0, end = next["t"] as? Double ?? 0
            guard frame < end, let from = current["s"] as? [Double], let to = next["s"] as? [Double] else { continue }
            let progress = Swift.max(0, Swift.min(1, (frame - start) / Swift.max(0.001, end - start)))
            if current["h"] as? Int == 1 { return from }
            let incoming = current["i"] as? [String: [Double]] ?? [:]
            let outgoing = current["o"] as? [String: [Double]] ?? [:]
            func component(_ vector: [Double]?, _ dimension: Int, _ fallback: Double) -> Double {
                guard let vector, !vector.isEmpty else { return fallback }
                return vector[Swift.min(dimension, vector.count - 1)]
            }
            return from.enumerated().map { dimension, value in
                guard to.indices.contains(dimension) else { return value }
                let x1 = component(outgoing["x"], dimension, 0), x2 = component(incoming["x"], dimension, 1)
                let y1 = component(outgoing["y"], dimension, 0), y2 = component(incoming["y"], dimension, 1)
                func cubic(_ t: Double, _ a: Double, _ b: Double) -> Double { 3 * (1-t) * (1-t) * t * a + 3 * (1-t) * t * t * b + t * t * t }
                var low = 0.0, high = 1.0
                for _ in 0..<18 { let middle = (low + high) / 2; if cubic(middle, x1, x2) < progress { low = middle } else { high = middle } }
                return value + (to[dimension] - value) * cubic((low + high) / 2, y1, y2)
            }
        }
        return keys.last?["s"] as? [Double] ?? firstValue
    }
}
