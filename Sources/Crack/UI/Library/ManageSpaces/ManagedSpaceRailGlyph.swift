// Spatial interpolation follows Airbnb Lottie-iOS MathKit.
// Copyright 2018 Airbnb, Inc. Licensed under the Apache License, Version 2.0.
// The license is in LICENSES/lottie-ios-Apache-2.0.txt.
// This file is a bounded Core Graphics adaptation, not the Lottie runtime.
import AppKit
import QuartzCore
import SwiftUI

/// Library rail vector assets, at Arc's 28 pt rail size.
/// Colors are explicit because Arc supplies two semantic colors from its theme.
struct ManagedSpaceRailGlyph: NSViewRepresentable {
    let name: String
    let selected: Bool
    var primaryColor: Color = .primary
    var secondaryColor: Color = .accentColor

    func makeNSView(context: Context) -> ManagedSpaceRailGlyphView {
        let view = ManagedSpaceRailGlyphView(name: name, reduceMotion: context.environment.accessibilityReduceMotion)
        view.update(selected: selected, primary: NSColor(primaryColor), secondary: NSColor(secondaryColor))
        return view
    }
    func updateNSView(_ view: ManagedSpaceRailGlyphView, context: Context) {
        view.update(selected: selected, primary: NSColor(primaryColor), secondary: NSColor(secondaryColor))
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: ManagedSpaceRailGlyphView, context: Context) -> CGSize? {
        CGSize(width: 28, height: 28)
    }
}

@MainActor
final class ManagedSpaceRailGlyphView: NSView {
    let asset: ManagedSpaceRailAsset?
    let reduceMotion: Bool
    private(set) var selected: Bool?
    private(set) var frameNumber = 0.0
    private var primary = NSColor.labelColor
    private var secondary = NSColor.controlAccentColor
    private var timer: Timer?
    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: 28, height: 28) }

    init(name: String, reduceMotion: Bool) {
        self.reduceMotion = reduceMotion
        asset = Bundle.main.url(forResource: name, withExtension: "json", subdirectory: "CrackAssets/HomeRail")
            .flatMap { try? ManagedSpaceRailAsset(url: $0) }
        super.init(frame: NSRect(x: 0, y: 0, width: 28, height: 28))
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
    func update(selected newValue: Bool, primary: NSColor, secondary: NSColor) {
        let prior = selected
        selected = newValue; self.primary = primary; self.secondary = secondary
        needsDisplay = true
        guard !reduceMotion, newValue, prior != newValue, window != nil, let asset else { return }
        timer?.invalidate()
        let start = CACurrentMediaTime()
        frameNumber = asset.selectionStart
        let timer = Timer(timeInterval: 1 / asset.frameRate, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.frameNumber = min(asset.selectionEnd, asset.selectionStart + (CACurrentMediaTime() - start) * asset.frameRate)
                self.needsDisplay = true
                if self.frameNumber >= asset.selectionEnd { self.timer?.invalidate(); self.timer = nil }
            }
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { timer?.invalidate(); timer = nil; frameNumber = 0; needsDisplay = true }
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
        guard let asset, let context = NSGraphicsContext.current?.cgContext else { return }
        asset.draw(frame: frameNumber, in: context, bounds: bounds,
                   primary: primary.withAlphaComponent(selected == true ? 1 : 0.7).cgColor,
                   secondary: secondary.withAlphaComponent(selected == true ? 1 : 0).cgColor)
    }
    deinit { timer?.invalidate() }
}

/// Core Graphics interpreter for the shape operators used by the Library rail assets.
/// Unsupported visible operators fail loading rather than produce replacement artwork.
struct ManagedSpaceRailAsset {
    typealias Object = [String: Any]
    enum AssetError: Error { case unsupported(String), malformed }
    let layers: [Object]
    let frameRate: Double
    let selectionStart: Double
    let selectionEnd: Double
    let width: Double
    let height: Double

    init(url: URL) throws {
        guard let json = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? Object,
              let layers = json["layers"] as? [Object], let width = json["w"] as? Double,
              let height = json["h"] as? Double, let rate = json["fr"] as? Double,
              let markers = json["markers"] as? [Object],
              let start = markers.first(where: { $0["cm"] as? String == "hover-start" })?["tm"] as? Double,
              let end = markers.first(where: { $0["cm"] as? String == "selection-end" })?["tm"] as? Double else { throw AssetError.malformed }
        self.layers = layers; self.width = width; self.height = height
        frameRate = rate; selectionStart = start; selectionEnd = end
        for layer in layers {
            guard layer["ty"] as? Int == 4, layer["bm"] as? Int ?? 0 == 0,
                  layer["sr"] as? Double ?? 1 == 1, layer["st"] as? Double ?? 0 == 0,
                  ["primaryColor", "secondaryColor"].contains(layer["nm"] as? String ?? "") else { throw AssetError.unsupported("layer") }
            for mask in layer["masksProperties"] as? [Object] ?? [] {
                // boosts.json uses subtract masks as well as add masks.
                guard ["a", "s"].contains(mask["mode"] as? String ?? ""), mask["inv"] as? Bool != true,
                      Self.value(mask["o"] as? Object ?? [:], frame: 0, fallback: [100]) == [100],
                      Self.value(mask["x"] as? Object ?? [:], frame: 0) == [0] else { throw AssetError.unsupported("mask") }
            }
            try Self.validate(layer["shapes"] as? [Object] ?? [])
        }
    }
    private static func validate(_ items: [Object]) throws {
        for item in items {
            switch item["ty"] as? String {
            case "gr": try validate(item["it"] as? [Object] ?? [])
            case "sh", "fl", "st", "tr": break
            case "op":
                // Both assets have generated Offset Paths groups without a fill or stroke.
                // They have no drawing output; a styled offset group requires a real operator.
                guard !items.contains(where: { ["fl", "st"].contains($0["ty"] as? String ?? "") }) else { throw AssetError.unsupported("styled offset path") }
            default: throw AssetError.unsupported(item["ty"] as? String ?? "shape")
            }
        }
    }
    func draw(frame: Double, in context: CGContext, bounds: CGRect, primary: CGColor, secondary: CGColor) {
        let scale = min(bounds.width / width, bounds.height / height)
        context.saveGState()
        context.translateBy(x: bounds.midX - width * scale / 2, y: bounds.midY - height * scale / 2)
        context.scaleBy(x: scale, y: scale)
        for layer in layers.reversed() {
            guard frame >= layer["ip"] as? Double ?? 0, frame < layer["op"] as? Double ?? .infinity else { continue }
            context.saveGState()
            var chain = [layer], current = layer
            var visited = Set<Int>()
            while let parentID = current["parent"] as? Int, visited.insert(parentID).inserted,
                  let parent = layers.first(where: { $0["ind"] as? Int == parentID }) {
                chain.append(parent); current = parent
            }
            // Parenting contributes transforms, not the parent's mask or opacity.
            for ancestor in chain.reversed() { context.concatenate(Self.transform(ancestor["ks"] as? Object ?? [:], frame: frame)) }
            for mask in layer["masksProperties"] as? [Object] ?? [] {
                guard let path = Self.path(mask["pt"] as? Object ?? [:], frame: frame) else { continue }
                if mask["mode"] as? String == "s" {
                    // Keep what lies outside the path: everything, with the path as a hole.
                    context.addRect(CGRect(x: -10_000, y: -10_000, width: 20_000, height: 20_000))
                    context.addPath(path); context.clip(using: .evenOdd)
                } else { context.addPath(path); context.clip() }
            }
            let color = layer["nm"] as? String == "secondaryColor" ? secondary : primary
            context.setAlpha(Self.value((layer["ks"] as? Object)?["o"] as? Object ?? [:], frame: frame, fallback: [100])[0] / 100)
            context.beginTransparencyLayer(auxiliaryInfo: nil)
            Self.drawItems(layer["shapes"] as? [Object] ?? [], frame: frame, context: context, color: color)
            context.endTransparencyLayer()
            context.restoreGState()
        }
        context.restoreGState()
    }
    private static func drawItems(_ items: [Object], frame: Double, context: CGContext, color: CGColor) {
        context.saveGState()
        if let tr = items.first(where: { $0["ty"] as? String == "tr" }) { context.concatenate(transform(tr, frame: frame)) }
        let compound = CGMutablePath()
        for item in items where item["ty"] as? String == "sh" && item["hd"] as? Bool != true {
            if let p = path(item["ks"] as? Object ?? [:], frame: frame) { compound.addPath(p) }
        }
        // Lottie's shape list is a stack: styles at the end paint first.
        for item in items.reversed() where item["hd"] as? Bool != true {
            switch item["ty"] as? String {
            case "gr": drawItems(item["it"] as? [Object] ?? [], frame: frame, context: context, color: color)
            case "fl":
                context.saveGState(); context.setAlpha(value(item["o"] as? Object ?? [:], frame: frame, fallback: [100])[0] / 100)
                context.setFillColor(color); context.addPath(compound)
                context.drawPath(using: item["r"] as? Int == 2 ? .eoFill : .fill); context.restoreGState()
            case "st":
                context.saveGState(); context.setAlpha(value(item["o"] as? Object ?? [:], frame: frame, fallback: [100])[0] / 100)
                context.setStrokeColor(color); context.setLineWidth(value(item["w"] as? Object ?? [:], frame: frame)[0])
                context.setLineCap(item["lc"] as? Int == 2 ? .round : item["lc"] as? Int == 3 ? .square : .butt)
                context.setLineJoin(item["lj"] as? Int == 2 ? .round : item["lj"] as? Int == 3 ? .bevel : .miter)
                context.setMiterLimit(item["ml"] as? Double ?? 4); context.addPath(compound); context.strokePath(); context.restoreGState()
            default: break
            }
        }
        context.restoreGState()
    }
    static func transform(_ object: Object, frame: Double) -> CGAffineTransform {
        let pp = object["p"] as? Object ?? [:]
        let p = pp["s"] as? Bool == true
            ? [value(pp["x"] as? Object ?? [:], frame: frame)[0], value(pp["y"] as? Object ?? [:], frame: frame)[0]]
            : value(pp, frame: frame, fallback: [0, 0])
        let a = value(object["a"] as? Object ?? [:], frame: frame, fallback: [0, 0])
        let s = value(object["s"] as? Object ?? [:], frame: frame, fallback: [100, 100])
        let r = value(object["r"] as? Object ?? [:], frame: frame)[0]
        return CGAffineTransform(translationX: p[0], y: p[1]).rotated(by: r * .pi / 180)
            .scaledBy(x: s[0] / 100, y: s[1] / 100).translatedBy(x: -a[0], y: -a[1])
    }
    private static func segment(_ keys: [Object], frame: Double) -> (Object, Object, Double) {
        guard let first = keys.first, let last = keys.last else { return ([:], [:], 0) }
        if frame <= first["t"] as? Double ?? 0 { return (first, first, 0) }
        for i in 0..<max(0, keys.count - 1) {
            let a = keys[i], b = keys[i + 1], start = a["t"] as? Double ?? 0, end = b["t"] as? Double ?? 0
            if frame < end { return (a, b, a["h"] as? Int == 1 ? 0 : (frame - start) / (end - start)) }
        }
        return (last, last, 0)
    }
    private static func numbers(_ value: Any?) -> [Double]? {
        if let array = value as? [Double] { return array }
        if let number = value as? Double { return [number] }
        return nil
    }
    static func eased(_ amount: Double, key: Object, dimension: Int = 0) -> Double {
        guard amount > 0, amount < 1, let o = key["o"] as? Object, let i = key["i"] as? Object else { return amount }
        func n(_ object: Object, _ component: String) -> Double {
            let values = numbers(object[component]) ?? [0]
            return values[min(dimension, values.count - 1)]
        }
        let x1 = n(o, "x"), x2 = n(i, "x"), y1 = n(o, "y"), y2 = n(i, "y")
        var low = 0.0, high = 1.0
        for _ in 0..<40 {
            let t = (low + high) / 2
            if cubic(0, x1, x2, 1, t) < amount { low = t } else { high = t }
        }
        return cubic(0, y1, y2, 1, (low + high) / 2)
    }
    static func value(_ property: Object, frame: Double, fallback: [Double] = [0]) -> [Double] {
        guard let keys = property["k"] as? [Object] else { return numbers(property["k"]) ?? fallback }
        let (a, b, progress) = segment(keys, frame: frame)
        let start = numbers(a["s"]) ?? fallback, end = numbers(b["s"]) ?? start
        if let outgoing = a["to"] as? [Double], let incoming = a["ti"] as? [Double], start.count >= 2, end.count >= 2 {
            let p = spatial(CGPoint(x: start[0], y: start[1]), CGPoint(x: end[0], y: end[1]),
                            outgoing: CGPoint(x: outgoing[0], y: outgoing[1]), incoming: CGPoint(x: incoming[0], y: incoming[1]), amount: eased(progress, key: a))
            return [p.x, p.y] + (start.count > 2 ? [start[2] + ((end.count > 2 ? end[2] : start[2]) - start[2]) * eased(progress, key: a)] : [])
        }
        return start.enumerated().map { index, value in value + ((index < end.count ? end[index] : value) - value) * eased(progress, key: a, dimension: index) }
    }
    static func path(_ property: Object, frame: Double) -> CGPath? {
        let a: Object, b: Object, amount: Double
        if let keys = property["k"] as? [Object] {
            let (ka, kb, t) = segment(keys, frame: frame)
            a = (ka["s"] as? [Object])?.first ?? [:]; b = (kb["s"] as? [Object])?.first ?? a; amount = eased(t, key: ka)
        } else { a = property["k"] as? Object ?? [:]; b = a; amount = 0 }
        func points(_ key: String) -> [CGPoint] {
            guard let start = a[key] as? [[Double]], let end = b[key] as? [[Double]], start.count == end.count else { return [] }
            return zip(start, end).map { s, e in CGPoint(x: s[0] + (e[0] - s[0]) * amount, y: s[1] + (e[1] - s[1]) * amount) }
        }
        let vertices = points("v"), incoming = points("i"), outgoing = points("o")
        guard !vertices.isEmpty, vertices.count == incoming.count, vertices.count == outgoing.count else { return nil }
        let result = CGMutablePath(); result.move(to: vertices[0])
        let closed = a["c"] as? Bool == true
        for index in 1..<(vertices.count + (closed ? 1 : 0)) {
            let prior = index - 1, next = index % vertices.count
            result.addCurve(to: vertices[next], control1: CGPoint(x: vertices[prior].x + outgoing[prior].x, y: vertices[prior].y + outgoing[prior].y),
                            control2: CGPoint(x: vertices[next].x + incoming[next].x, y: vertices[next].y + incoming[next].y))
        }
        if closed { result.closeSubpath() }
        return result
    }
    static func cubic(_ a: Double, _ b: Double, _ c: Double, _ d: Double, _ t: Double) -> Double {
        let u = 1 - t
        return u * u * u * a + 3 * u * u * t * b + 3 * u * t * t * c + t * t * t * d
    }
    // Lottie-iOS MathKit's 20-sample distance parameterization, not cubic(t),
    // as of lottie-ios commit 1fb4d7d5b45b0e81239c0c0cab95136a10153762.
    static func spatial(_ start: CGPoint, _ end: CGPoint, outgoing: CGPoint, incoming: CGPoint, amount: Double) -> CGPoint {
        if amount == 0 { return start }; if amount == 1 { return end }
        let c1 = CGPoint(x: start.x + outgoing.x, y: start.y + outgoing.y)
        let c2 = CGPoint(x: end.x + incoming.x, y: end.y + incoming.y)
        func linear(_ a: CGPoint, _ b: CGPoint, _ t: Double) -> CGPoint { CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t) }
        func collinear(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint) -> Bool {
            abs(a.x * (b.y - c.y) + b.x * (c.y - a.y) + c.x * (a.y - b.y)) < 0.05
        }
        if collinear(start, c1, c2), collinear(c1, c2, end) { return linear(start, end, amount) }
        func point(_ t: Double) -> CGPoint { CGPoint(x: cubic(start.x, c1.x, c2.x, end.x, t), y: cubic(start.y, c1.y, c2.y, end.y, t)) }
        var samples: [(CGPoint, Double)] = [(start, 0)], t = 0.0, distance = 0.0, prior = start, closest = 0
        let step = 1.0 / 20
        while t < 1 {
            t += step; if t < amount { closest += 1 }
            let p = point(t); distance += hypot(p.x - prior.x, p.y - prior.y); samples.append((p, distance)); prior = p
        }
        let target = amount * distance
        var current = samples[min(closest, samples.count - 1)], pointAmount = Double(closest) * step
        for _ in 0..<samples.count + 3 {
            let next = samples[min(closest + 1, samples.count - 1)]
            if next.1 < target {
                current = next; closest += 1; pointAmount = Double(closest) * step
                if closest >= samples.count - 1 { return current.0 }; continue
            }
            if target < current.1 {
                closest -= 1; if closest < 0 { return current.0 }
                current = samples[closest]; pointAmount = Double(closest) * step; continue
            }
            let difference = next.1 - current.1
            if difference == 0 { return current.0 }
            return point(pointAmount + (target - current.1) / difference * step)
        }
        return current.0
    }
}
