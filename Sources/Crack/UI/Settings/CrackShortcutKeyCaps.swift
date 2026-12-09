import AppKit
import SwiftUI

/// Arc's keyboard key caps.
enum CrackShortcutKeyCapSize { case small, medium, large }

struct CrackShortcutKeyCaps: View {
    let shortcut: Shortcut?
    let conflicting: Bool
    var maxDimension: CGFloat = 64
    var size: CrackShortcutKeyCapSize = .large
    var showsWelcome = false
    var usesTabLabel = false

    private var keys: [String] {
        guard let shortcut else { return [] }
        var result: [String] = []
        if shortcut.flags.contains(.control) { result.append("⌃") }
        if shortcut.flags.contains(.option) { result.append("⌥") }
        if shortcut.flags.contains(.shift) { result.append("⇧") }
        if shortcut.flags.contains(.command) { result.append("⌘") }
        if !shortcut.key.isEmpty { result.append(displayKey(shortcut.key)) }
        return result
    }

    var body: some View {
        GeometryReader { geometry in
            let count = shortcut == nil ? 2 : keys.count
            let spacing: CGFloat = (2...3).contains(count) ? 4 : ((4...5).contains(count) ? 3 : 0)
            let limit: CGFloat = size == .small ? 27 : (size == .medium ? 45 : maxDimension)
            let dimension = min(limit, max(0, (geometry.size.width - CGFloat(max(0, count - 1)) * spacing) / CGFloat(max(1, count))))
            HStack(spacing: spacing) {
                if shortcut == nil {
                    CrackShortcutKeyCap(conflicting: false, keyCount: 2, size: size) {
                        if showsWelcome {
                            Text("⌘").font(.system(size: 32, weight: .semibold, design: .rounded))
                                .foregroundStyle(.tint)
                        }
                    }.frame(width: dimension, height: dimension)
                    // The welcome row is two caps: the smiley is the second
                    // cap's overlay, not a view beside the first cap.
                    CrackShortcutKeyCap(conflicting: false, keyCount: 2, size: size) {
                        if showsWelcome {
                            CrackShortcutSmiley().frame(width: 50, height: 50)
                        }
                    }.frame(width: dimension, height: dimension)
                }
                ForEach(Array(keys.enumerated()), id: \.offset) { _, key in
                    CrackShortcutKeyCap(conflicting: conflicting, keyCount: count, size: size) {
                        Text(key)
                            .font(.system(size: fontSize(special: isSpecialKey), weight: .semibold, design: .rounded))
                            .foregroundStyle(conflicting ? Color(nsColor: .systemRed).opacity(0.8) : .accentColor)
                            .lineLimit(1).minimumScaleFactor(0.01)
                    }
                    .frame(width: dimension, height: dimension)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .opacity(shortcut == nil && !showsWelcome ? 0.3 : 1)
        }
        .frame(height: size == .small ? 27 : (size == .medium ? 45 : maxDimension))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(shortcut?.display ?? "No shortcut")
    }

    private var isSpecialKey: Bool {
        guard let key = shortcut?.key else { return false }
        return key == Shortcut.tab || functionKeyNumber(key) != nil
    }

    private func functionKeyNumber(_ key: String) -> Int? {
        guard key.unicodeScalars.count == 1, let scalar = key.unicodeScalars.first,
              (UInt32(NSF1FunctionKey)...UInt32(NSF20FunctionKey)).contains(scalar.value) else { return nil }
        return Int(scalar.value) - NSF1FunctionKey + 1
    }

    private func displayKey(_ key: String) -> String {
        if let number = functionKeyNumber(key) { return "F\(number)" }
        if key == Shortcut.tab { return usesTabLabel ? "TAB" : "⇥" }
        if key == " " { return "⎵" }
        return CrackKeyboardCharacters.arcStorageKeyEquivalent(key).localizedUppercase
    }

    private func fontSize(special: Bool) -> CGFloat {
        if size == .small { return special ? 11 : 13 }
        if size == .medium { return 18 }
        switch keys.count {
        case 1...3: return special ? 26 : 32
        case 4: return special ? 20 : 26
        case 5: return special ? 16 : 20
        default: return 0
        }
    }
}

/// Shared layered cap; the inner face is inset asymmetrically to form the key's
/// lower edge. Its white face intentionally allows the accent base to show.
struct CrackShortcutKeyCap<Content: View>: View {
    let conflicting: Bool
    let keyCount: Int
    var size: CrackShortcutKeyCapSize = .large
    @ViewBuilder let content: () -> Content
    @Environment(\.colorScheme) private var colorScheme

    private var tint: Color { conflicting ? Color(nsColor: .systemRed) : .accentColor }
    private var innerRadius: CGFloat { size == .small ? 3 : (size == .medium ? 6 : (keyCount <= 3 ? 8 : 6)) }
    private var outerRadius: CGFloat { size == .small ? 4 : (size == .medium ? 8 : (keyCount <= 3 ? 12 : 8)) }
    private var insets: EdgeInsets {
        if size == .small { return EdgeInsets(top: 1, leading: 1, bottom: 3.5, trailing: 1) }
        if size == .medium { return EdgeInsets(top: 3, leading: 3, bottom: 6.75, trailing: 3) }
        switch keyCount {
        case 1...3: return EdgeInsets(top: 4, leading: 4, bottom: 9, trailing: 4)
        case 4: return EdgeInsets(top: 3, leading: 3, bottom: 6.75, trailing: 3)
        default: return EdgeInsets(top: 2.5, leading: 2.5, bottom: 5.5, trailing: 2.5)
        }
    }

    var body: some View {
        ZStack {
            ZStack {
                tint.opacity(0.85)
                LinearGradient(colors: [.clear, .black.opacity(0.1)], startPoint: .top, endPoint: .bottom)
                    .blendMode(.multiply)
            }
            .clipShape(RoundedRectangle(cornerRadius: outerRadius, style: .continuous))
            RoundedRectangle(cornerRadius: outerRadius, style: .continuous)
                .stroke(conflicting ? tint.opacity(0.85) : tint, lineWidth: 1.5)
            ZStack {
                Color.white.opacity(colorScheme == .dark ? 0.5 : 0.7)
                LinearGradient(colors: [.white.opacity(0.3), .white.opacity(0)], startPoint: .top, endPoint: .bottom)
                RoundedRectangle(cornerRadius: innerRadius, style: .continuous)
                    .stroke(.white.opacity(0.7), lineWidth: 1.5)
                content()
            }
            .clipShape(RoundedRectangle(cornerRadius: innerRadius, style: .continuous))
            .padding(insets)
        }
    }
}
