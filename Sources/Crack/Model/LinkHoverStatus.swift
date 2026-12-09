import AppKit

/// Arc's link-hover status outcomes.
enum LinkHoverTreatment: CaseIterable {
    case regular, littleCrack, peek
}

enum LinkHoverOutcome: UInt8, CaseIterable {
    case newBackgroundTab, newForegroundTab, newWindow, peek, splitView, littleCrack

    func explanation(for status: String) -> String {
        switch self {
        case .newBackgroundTab: return "Open \(status) in a new tab"
        case .newForegroundTab: return "Open \(status) in a new tab and focus it"
        case .newWindow: return "Open \(status) in a new window"
        case .peek: return "Open \(status) in Peek"
        case .splitView: return "Open \(status) in Split View"
        case .littleCrack: return "Open \(status) in Little Crack"
        }
    }
}

struct LinkHoverPolicy {
    var optionCommandClickLittleCrackEnabled: Bool
    var shiftClickPeekEnabled: Bool

    /// Arc uses subset checks; unrelated modifier bits do not reject a match.
    func outcome(for modifiers: NSEvent.ModifierFlags,
                 treatment: LinkHoverTreatment) -> LinkHoverOutcome? {
        let shift = modifiers.contains(.shift)
        let option = modifiers.contains(.option)
        let command = modifiers.contains(.command)
        if treatment == .littleCrack {
            if shift && command { return nil }
            if option && command { return .littleCrack }
            return shift ? .newWindow : nil
        }
        if shift && command { return .newForegroundTab }
        if option && command {
            return optionCommandClickLittleCrackEnabled ? .littleCrack : .splitView
        }
        if shift {
            return treatment == .regular && shiftClickPeekEnabled ? .peek : .newWindow
        }
        if option { return .splitView }
        return command ? .newBackgroundTab : nil
    }
}

/// The original named BaseAssets colors are appearance based and independent of
/// a Space's semantic palette. The status view supplies its effective appearance.
enum LinkHoverStatusColors {
    static let baseSecondary = NSColor(name: "CrackLinkHoverBaseSecondary") { appearance in
        let white = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return NSColor(srgbRed: white ? 1 : 0, green: white ? 1 : 0,
                       blue: white ? 1 : 0, alpha: 0.699999988079071)
    }
    static let baseTertiary = NSColor(name: "CrackLinkHoverBaseTertiary") { appearance in
        let white = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return NSColor(srgbRed: white ? 1 : 0, green: white ? 1 : 0,
                       blue: white ? 1 : 0, alpha: white ? 1 : 0.30000001192092896)
    }
}

@MainActor
struct LinkHoverStatusContent {
    let text: NSAttributedString
    let icon: NSImage?
    let preferredLineBreakMode: NSLineBreakMode?

    private enum Scheme {
        case mail, http, https, other

        init(_ status: String) {
            if status.hasPrefix("mailto:") { self = .mail }
            else if status.hasPrefix("http://") { self = .http }
            else if status.hasPrefix("https://") { self = .https }
            else { self = .other }
        }

        var prefix: String {
            switch self {
            case .mail: return "mailto:"
            case .http: return "http://"
            case .https: return "https://"
            case .other: return ""
            }
        }

        var icon: NSImage? {
            let name: String
            switch self {
            case .mail: name = "envelope.fill"
            case .http: name = "lock.slash.fill"
            case .https, .other: return nil
            }
            return NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 10, weight: .heavy))
        }
    }

    static func displayStatus(_ status: String) -> String {
        let scheme = Scheme(status)
        var displayed = String(status.dropFirst(scheme.prefix.count))
        if displayed.hasSuffix("/") { displayed.removeLast() }
        return displayed
    }

    static func make(status: String, outcome: LinkHoverOutcome?) -> LinkHoverStatusContent {
        let scheme = Scheme(status)
        let text = NSMutableAttributedString(
            string: outcome?.explanation(for: status) ?? displayStatus(status),
            attributes: [.foregroundColor: LinkHoverStatusColors.baseSecondary])
        if outcome != nil {
            let range = (text.string as NSString).range(of: status)
            if range.location != NSNotFound {
                text.addAttribute(.foregroundColor, value: LinkHoverStatusColors.baseTertiary, range: range)
            }
        }
        return LinkHoverStatusContent(text: text, icon: scheme.icon,
                                      preferredLineBreakMode: outcome == nil ? nil : .byTruncatingMiddle)
    }
}
